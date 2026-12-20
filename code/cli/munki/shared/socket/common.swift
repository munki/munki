//
//  socket/common.swift
//  munki
//
//  Created by Greg Neagle on 8/3/24.
//  Copyright 2024-2026 The Munki Project. All rights reserved.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//       https://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.

import Darwin
import Foundation

/// Uses POSIX poll() to wait up to `timeout` seconds for data to be available on the socket,
/// which includes a connection waiting on a listening socket and the other end closing.
/// (We don't use select(): it can't handle descriptors numbered FD_SETSIZE (1024) or higher,
/// and building its descriptor set by hand is easy to get wrong.)
func dataAvailable(socket: Int32?, timeout: Int = 10) -> Bool {
    // ensure we have a non-nil socketRef
    guard let socket else {
        return false
    }
    // a negative timeout means "forever" to poll(); it was an error with select(), so keep it one
    guard timeout >= 0 else {
        return false
    }
    var pollDescriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
    // poll() takes milliseconds in an Int32
    let milliseconds = Int32(clamping: min(timeout, Int(Int32.max) / 1000) * 1000)
    let result = poll(&pollDescriptor, 1, milliseconds)
    // POLLNVAL means the descriptor isn't open, which is not "data available".
    // POLLHUP and POLLERR count as available: the read that follows will report them.
    return result > 0 && (pollDescriptor.revents & Int16(POLLNVAL)) == 0
}

enum UNIXDomainSocketError: Error {
    case addressError
    case createError
    case bindError
    case listenError
    case socketError
    case connectError
    case readError
    case writeError
    case timeoutError
}

class UNIXDomainSocket {
    var fd: Int32 = -1

    init(fd: Int32) {
        self.fd = fd
    }

    init() throws {
        fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd == -1 {
            throw UNIXDomainSocketError.createError
        }
    }

    deinit {
        if fd >= 0 {
            close()
        }
    }

    func close() {
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_WR)
            Darwin.close(fd)
            fd = -1
        }
    }

    func read(maxsize: Int = 1024, timeout: Int = 0) throws -> Data {
        if fd < 0 {
            throw UNIXDomainSocketError.socketError
        }
        if timeout > 0 {
            if !dataAvailable(socket: fd, timeout: timeout) {
                throw UNIXDomainSocketError.timeoutError
            }
        }
        var buffer = [UInt8](repeating: 0, count: maxsize)
        let bytesRead = Darwin.read(fd, &buffer, buffer.count)
        if bytesRead <= 0 {
            throw UNIXDomainSocketError.readError
        }
        return Data(buffer[..<bytesRead])
    }

    /// Reads one request from the socket.
    ///
    /// A single read() may return only part of a request, and clients don't close their end of
    /// the connection after sending (they wait for our reply), so we can't wait for end-of-file
    /// either. Instead we keep reading until `isComplete` says what we have is a whole request,
    /// the connection fails or closes, we've read `maxsize` bytes, or `timeout` seconds have
    /// elapsed. The timeout is for the whole request, not for each read.
    ///
    /// If some data was received before a failure, a timeout or the size limit, it's returned
    /// (and `isComplete` is false for it) so the caller can respond to what it got. If nothing
    /// was received, this throws: UNIXDomainSocketError.timeoutError for a timeout, otherwise
    /// the error from the failed read.
    /// - Parameters:
    ///   - isComplete: returns true if the data received so far is a complete request
    ///   - onReadError: called with the error if a read fails after some data was received
    func readRequest(
        maxsize: Int,
        timeout: Int,
        isComplete: (Data) -> Bool,
        onReadError: (Error) -> Void = { _ in }
    ) throws -> Data {
        var data = Data()
        let deadline = Date().addingTimeInterval(Double(timeout))
        while data.count < maxsize {
            let remaining = Int(deadline.timeIntervalSinceNow.rounded(.up))
            if remaining <= 0 {
                if data.isEmpty {
                    throw UNIXDomainSocketError.timeoutError
                }
                break
            }
            do {
                try data.append(read(maxsize: maxsize - data.count, timeout: remaining))
            } catch {
                if data.isEmpty {
                    throw error
                }
                onReadError(error)
                break
            }
            if isComplete(data) {
                break
            }
        }
        return data
    }

    func readString(maxsize: Int = 1024, timeout: Int = 0) throws -> String {
        let data = try read(maxsize: maxsize, timeout: timeout)
        if let str = String(data: data, encoding: .utf8) {
            return str
        }
        throw UNIXDomainSocketError.readError
    }

    func write(data: Data) throws -> Int {
        if fd < 0 {
            throw UNIXDomainSocketError.socketError
        }
        var bytesWritten = 0
        if data.isEmpty {
            return 0
        }
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let pointer = bytes.bindMemory(to: UInt8.self)
            bytesWritten = Darwin.send(fd, pointer.baseAddress!, data.count, 0)
        }
        if bytesWritten < 0 {
            throw UNIXDomainSocketError.writeError
        }
        return bytesWritten
    }

    func write(string: String) throws -> Int {
        if let data = string.data(using: .utf8) {
            return try write(data: data)
        }
        throw UNIXDomainSocketError.writeError
    }
}
