//
//  socketTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/19/26.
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

import Foundation
import Testing

/// Two connected sockets: we read from `server`, and a background thread plays the client.
/// Tests should call closeClient() when they're done, which also stops the writer thread.
private final class SocketPair {
    let server: UNIXDomainSocket
    private var clientFD: Int32
    private let lock = NSLock()

    /// Which descriptor number the server end of the connection should have
    enum ServerDescriptor {
        case any
        /// a number whose bit 31 is set (31, 63, 95 ...), which broke the old select()-based code
        case bit31Set
        /// a number of at least this value (1024 and up can't be used with select())
        case atLeast(Int32)
    }

    init(serverDescriptor: ServerDescriptor = .any) throws {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw UNIXDomainSocketError.createError
        }
        var serverFD = fds[0]
        switch serverDescriptor {
        case .any:
            break
        case .bit31Set:
            // other tests have descriptors open too, so try several targets
            var found: Int32?
            for attempt in 0 ..< 64 {
                let moved = fcntl(fds[0], F_DUPFD, Int32(31 + 32 * attempt))
                if moved >= 0, moved % 32 == 31 {
                    found = moved
                    break
                }
                if moved >= 0 {
                    Darwin.close(moved)
                }
            }
            guard let found else { throw UNIXDomainSocketError.createError }
            Darwin.close(fds[0])
            serverFD = found
        case let .atLeast(minimum):
            // the limit on open files can be lower than we need
            var limit = rlimit()
            getrlimit(RLIMIT_NOFILE, &limit)
            if limit.rlim_cur < rlim_t(minimum) + 64 {
                limit.rlim_cur = min(rlim_t(minimum) + 64, limit.rlim_max)
                setrlimit(RLIMIT_NOFILE, &limit)
            }
            let moved = fcntl(fds[0], F_DUPFD, minimum)
            guard moved >= minimum else { throw UNIXDomainSocketError.createError }
            Darwin.close(fds[0])
            serverFD = moved
        }
        server = UNIXDomainSocket(fd: serverFD)
        clientFD = fds[1]
        // writing to a closed connection should be an error, not a fatal signal
        var on: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        closeClient()
    }

    func closeClient() {
        lock.lock()
        if clientFD >= 0 {
            Darwin.close(clientFD)
            clientFD = -1
        }
        lock.unlock()
    }

    /// Writes one chunk; returns false if the client side has been closed
    private func write(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard clientFD >= 0 else { return false }
        _ = chunk.withUnsafeBytes { Darwin.write(clientFD, $0.baseAddress, chunk.count) }
        return true
    }

    /// Writes each chunk in turn, pausing `delay` seconds after each, then optionally closes.
    /// Uses its own thread, so it starts promptly even when the test process is busy.
    func send(_ chunks: [Data], delay: Double = 0, thenClose: Bool = false) {
        let thread = Thread { [self] in
            for chunk in chunks {
                if !write(chunk) {
                    return
                }
                if delay > 0 {
                    Thread.sleep(forTimeInterval: delay)
                }
            }
            if thenClose {
                closeClient()
            }
        }
        thread.start()
    }
}

/// "complete" means it parses as a plist, as in the daemons
private func parsesAsPlist(_ data: Data) -> Bool {
    return (try? readPlist(fromData: data)) != nil
}

/// splits data into pieces of at most `size` bytes
private func pieces(of data: Data, size: Int) -> [Data] {
    return stride(from: 0, to: data.count, by: size).map { data.subdata(in: $0 ..< min($0 + size, data.count)) }
}

struct readRequestTests {
    let request: Data = {
        let plist: PlistDict = ["task": "store_password", "username": "jsmith", "password": "correct horse battery staple"]
        return try! plistToData(plist)
    }()

    @Test func requestSentInOneWriteIsReturned() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send([request])
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 5, isComplete: parsesAsPlist)
        #expect(data == request)
    }

    /// The bug: a single read() would return only the first part
    @Test func requestSentInTwoPartsIsReturnedWhole() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let half = request.count / 2
        pair.send([request.prefix(half), request.suffix(from: half)], delay: 0.2)
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 5, isComplete: parsesAsPlist)
        #expect(data == request)
        #expect(parsesAsPlist(data))
    }

    @Test func requestSentInManySmallPiecesIsReturnedWhole() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send(pieces(of: request, size: 25), delay: 0.01)
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 10, isComplete: parsesAsPlist)
        #expect(data == request)
    }

    @Test func returnsAsSoonAsTheRequestIsCompleteWithoutWaitingForTheTimeout() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send([request])
        // the client keeps the connection open, as real clients do while they wait for a reply
        let start = Date()
        _ = try pair.server.readRequest(maxsize: 16384, timeout: 30, isComplete: parsesAsPlist)
        #expect(Date().timeIntervalSince(start) < 15)
    }

    @Test func throwsATimeoutWhenNothingIsSent() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        #expect(throws: UNIXDomainSocketError.timeoutError) {
            _ = try pair.server.readRequest(maxsize: 16384, timeout: 1, isComplete: parsesAsPlist)
        }
    }

    @Test func throwsWhenTheClientClosesWithoutSendingAnything() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.closeClient()
        #expect(throws: UNIXDomainSocketError.readError) {
            _ = try pair.server.readRequest(maxsize: 16384, timeout: 5, isComplete: parsesAsPlist)
        }
    }

    @Test func returnsWhatArrivedWhenTheClientClosesPartwayThrough() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let partial = request.prefix(request.count / 2)
        pair.send([partial], thenClose: true)
        var reportedError: Error?
        let data = try pair.server.readRequest(
            maxsize: 16384, timeout: 5, isComplete: parsesAsPlist, onReadError: { reportedError = $0 }
        )
        #expect(data == partial)
        #expect(!parsesAsPlist(data))
        #expect(reportedError != nil)
    }

    @Test func returnsWhatArrivedWhenTheClientGoesQuietPartwayThrough() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let partial = request.prefix(request.count / 2)
        pair.send([partial])
        let start = Date()
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 2, isComplete: parsesAsPlist)
        #expect(data == partial)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func theTimeoutCoversTheWholeRequestNotEachRead() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        // a byte every 0.5 seconds would never hit a per-read timeout of 2 seconds
        pair.send(pieces(of: request, size: 1), delay: 0.5)
        let start = Date()
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 2, isComplete: parsesAsPlist)
        #expect(Date().timeIntervalSince(start) < 10)
        #expect(data.count < request.count)
        #expect(!data.isEmpty)
    }

    @Test func stopsAtTheSizeLimit() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let junk = Data(repeating: 0x41, count: 5000)
        pair.send([junk])
        let data = try pair.server.readRequest(maxsize: 1000, timeout: 5, isComplete: parsesAsPlist)
        #expect(data.count == 1000)
    }

    @Test func aRequestExactlyAtTheSizeLimitIsAccepted() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send([request])
        let data = try pair.server.readRequest(maxsize: request.count, timeout: 5, isComplete: parsesAsPlist)
        #expect(data == request)
        #expect(parsesAsPlist(data))
    }

    @Test func completenessIsJudgedOnEverythingReceivedSoFar() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        // "complete" here means the data ends with a newline
        pair.send([Data("first ".utf8), Data("second\n".utf8)], delay: 0.2)
        let data = try pair.server.readRequest(
            maxsize: 100, timeout: 5, isComplete: { $0.last == UInt8(ascii: "\n") }
        )
        #expect(String(decoding: data, as: UTF8.self) == "first second\n")
    }

    @Test func worksOnAClosedSocket() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.server.close()
        #expect(throws: UNIXDomainSocketError.socketError) {
            _ = try pair.server.readRequest(maxsize: 100, timeout: 1, isComplete: parsesAsPlist)
        }
    }
}

struct dataAvailableTests {
    @Test func reportsDataThatIsWaiting() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send([Data("x".utf8)])
        #expect(dataAvailable(socket: pair.server.fd, timeout: 10))
    }

    @Test func reportsNothingWaitingRightAwayWithAZeroTimeout() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let start = Date()
        #expect(!dataAvailable(socket: pair.server.fd, timeout: 0))
        #expect(Date().timeIntervalSince(start) < 1)
    }

    @Test func waitsForTheTimeoutWhenNothingArrives() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        let start = Date()
        #expect(!dataAvailable(socket: pair.server.fd, timeout: 1))
        #expect(Date().timeIntervalSince(start) >= 0.9)
    }

    @Test func returnsAsSoonAsDataArrivesLater() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        // an empty first write, then a pause, then the data
        pair.send([Data(), Data("x".utf8)], delay: 0.3)
        let start = Date()
        #expect(dataAvailable(socket: pair.server.fd, timeout: 20))
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed >= 0.25)
        #expect(elapsed < 15)
    }

    @Test func reportsTheOtherEndClosingAsAvailable() throws {
        // the read that follows reports the end of file; select() did the same
        let pair = try SocketPair()
        pair.closeClient()
        #expect(dataAvailable(socket: pair.server.fd, timeout: 5))
    }

    @Test func aNilSocketHasNoData() {
        #expect(!dataAvailable(socket: nil, timeout: 1))
    }

    @Test func aNegativeTimeoutIsNotForever() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        #expect(!dataAvailable(socket: pair.server.fd, timeout: -1))
    }

    @Test func aDescriptorThatIsNotOpenHasNoData() {
        #expect(!dataAvailable(socket: 4000, timeout: 1))
    }

    @Test func aHugeTimeoutDoesNotOverflow() throws {
        let pair = try SocketPair()
        defer { pair.closeClient() }
        pair.send([Data("x".utf8)])
        #expect(dataAvailable(socket: pair.server.fd, timeout: Int.max))
    }

    /// These crashed the whole process: "Not enough bits to represent the passed value"
    @Test func worksForADescriptorWhoseBit31IsSet() throws {
        let pair = try SocketPair(serverDescriptor: .bit31Set)
        defer { pair.closeClient() }
        #expect(pair.server.fd % 32 == 31)
        pair.send([Data("x".utf8)])
        #expect(dataAvailable(socket: pair.server.fd, timeout: 10))
    }

    @Test func worksForADescriptorNumberedFD_SETSIZEOrHigher() throws {
        let pair = try SocketPair(serverDescriptor: .atLeast(1100))
        defer { pair.closeClient() }
        #expect(pair.server.fd >= 1024)
        // select() couldn't see data on descriptors this high, and reported there was none
        pair.send([Data("x".utf8)])
        #expect(dataAvailable(socket: pair.server.fd, timeout: 10))
    }

    @Test func readRequestWorksOnADescriptorWhoseBit31IsSet() throws {
        let pair = try SocketPair(serverDescriptor: .bit31Set)
        defer { pair.closeClient() }
        let request = try plistToData(["task": "restart"] as PlistDict)
        let half = request.count / 2
        pair.send([request.prefix(half), request.suffix(from: half)], delay: 0.1)
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 10, isComplete: parsesAsPlist)
        #expect(data == request)
    }

    @Test func readRequestWorksOnADescriptorNumberedFD_SETSIZEOrHigher() throws {
        let pair = try SocketPair(serverDescriptor: .atLeast(1100))
        defer { pair.closeClient() }
        let request = try plistToData(["task": "restart"] as PlistDict)
        pair.send([request])
        let data = try pair.server.readRequest(maxsize: 16384, timeout: 10, isComplete: parsesAsPlist)
        #expect(data == request)
    }
}
