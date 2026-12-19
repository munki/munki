//
//  main.swift
//  appusaged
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

import Foundation

private let DEBUG = false
private let APPNAME = "appusaged"
private let MAX_REQUEST_SIZE = 16384
private let READ_TIMEOUT = 2 // seconds
private let MAX_LOGGED_LENGTH = 1000 // max characters of client-supplied text per log entry

class AppUsageHandlerError: MunkiError {}

/// Makes untrusted text safe to write to our log: control characters (including
/// newlines, which could be used to forge log entries) are escaped, and long
/// strings are truncated.
private func sanitizedForLog(_ text: String, maxLength: Int = MAX_LOGGED_LENGTH) -> String {
    var result = ""
    var count = 0
    for scalar in text.unicodeScalars {
        if count >= maxLength {
            let remaining = text.unicodeScalars.count - count
            result += "...(\(remaining) more characters)"
            break
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse:
            result += "\\u{" + String(scalar.value, radix: 16) + "}"
        default:
            result.unicodeScalars.append(scalar)
        }
        count += 1
    }
    return result
}

/// Class for working with appusage
class AppUsageHandler {
    var server: AppUsageServer
    var uid: Int
    var request: PlistDict

    init(server: AppUsageServer, uid: Int, request: PlistDict) {
        self.server = server
        self.uid = uid
        self.request = request
    }

    /// Reformats the string representation of a request dict for logging
    func requestDescription() -> String {
        var description = String(describing: request)
        description = description.replacingOccurrences(of: "\n    ", with: " ")
        description = description.replacingOccurrences(of: "\n", with: " ")
        return sanitizedForLog(description)
    }

    /// Handle a usage request
    func handle() throws {
        guard let event = request["event"] as? String else {
            server.logError("No 'event' in request")
            throw AppUsageHandlerError("No 'event' in request")
        }
        if ["install", "remove"].contains(event) {
            // record App install/removal request
            server.log("App install/removal request from uid \(uid)")
            server.log(requestDescription())
            guard let installRequest = request as? [String: String] else {
                server.logError("Install/removal request contains non-string values")
                throw AppUsageHandlerError("Malformed install/removal request")
            }
            try ApplicationUsageRecorder().logInstallRequest(installRequest)
        } else {
            // record app usage event
            server.log("App usage event from uid \(uid)")
            server.log(requestDescription())
            guard let appData = request["app_dict"] as? [String: String] else {
                server.logError("Missing or malformed 'app_dict' in usage event")
                throw AppUsageHandlerError("Missing or malformed 'app_dict'")
            }
            try ApplicationUsageRecorder().logApplicationUsage(event: event, appData: appData)
        }
    }
}

class AppUsageServerRequestHandler {
    var server: AppUsageServer
    var clientSocket: UNIXDomainSocket

    init(server: AppUsageServer, clientSocket: UNIXDomainSocket) {
        self.server = server
        self.clientSocket = clientSocket
    }

    func handle() async {
        server.debugLog("Handling appusage request")
        let (uid, gid) = getpeerid()
        // since any user can submit usage events, just log the info
        server.debugLog("Got request from uid \(uid), gid \(gid)")
        // read data
        let requestData: Data
        do {
            requestData = try readData(maxsize: MAX_REQUEST_SIZE, timeout: READ_TIMEOUT)
        } catch {
            server.logError("Could not read request from uid \(uid): \(error)")
            if let socketError = error as? UNIXDomainSocketError, socketError == .timeoutError {
                try? sendString("ERROR:Timed out waiting for request\n")
            } else {
                try? sendString("ERROR:Could not read request\n")
            }
            return
        }

        // try to parse it
        guard let request = try? readPlist(fromData: requestData) as? PlistDict else {
            server.logError("Request is not a plist")
            server.logError(sanitizedForLog(String(decoding: requestData, as: UTF8.self)))
            try? sendString("ERROR:Malformed request: not a plist\n")
            return
        }
        server.debugLog("Parsed request plist")
        // verify the plist is in expected format
        let (valid, error) = verifyRequestSyntax(request)
        if !valid {
            server.logError("Plist syntax error: \(error)")
            try? sendString("ERROR:\(error)\n")
            return
        }
        server.debugLog("Dispatching worker to process request for user \(uid)")
        let handler = AppUsageHandler(server: server, uid: uid, request: request)
        do {
            try handler.handle()
            try? sendString("OK:\n")
        } catch {
            try? sendString("ERROR:\(error.localizedDescription)\n")
        }
    }

    /// Reads a request from the connected socket.
    ///
    /// A single read() may return only part of the request, and clients don't close
    /// their end of the connection after sending (they wait for our reply), so we
    /// keep reading until the data parses as a plist, the connection fails, we've
    /// read `maxsize` bytes, or `timeout` seconds have elapsed overall.
    /// If some data was received before a failure or timeout, it's returned so the
    /// caller can report a more accurate error; if nothing was received, throws.
    func readData(maxsize: Int = 1024, timeout: Int = 10) throws -> Data {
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
                try data.append(clientSocket.read(maxsize: maxsize - data.count, timeout: remaining))
            } catch {
                server.logError("Error reading from socket or connection closed: \(error)")
                if data.isEmpty {
                    throw error
                }
                break
            }
            server.debugLog("Received: \(data.count) bytes so far")
            if (try? readPlist(fromData: data)) != nil {
                break
            }
        }
        return data
    }

    /// Sends the provided data to the connected client.
    /// - Parameter data: The data to send
    func sendData(_ data: Data) throws {
        server.debugLog("Writing \(data.count) bytes")
        do {
            let bytesWritten = try clientSocket.write(data: data)
            server.debugLog("\(bytesWritten) bytes written")
        } catch let e {
            server.logError("Error sending data")
            throw e
        }
    }

    /// Checks that a request has the keys and value types the recorder needs.
    /// Returns (true, "") if valid, or (false, reason) if not.
    func verifyRequestSyntax(_ request: PlistDict) -> (Bool, String) {
        guard let event = request["event"] as? String, !event.isEmpty else {
            return (false, "Missing or empty 'event'")
        }
        if ["install", "remove"].contains(event) {
            // install/removal requests are a flat dict of strings
            guard let installRequest = request as? [String: String] else {
                return (false, "Install/removal request contains non-string values")
            }
            guard let name = installRequest["name"], !name.isEmpty else {
                return (false, "Missing or empty 'name'")
            }
        } else {
            // usage events carry an app_dict of strings; bundle_id is required
            guard let appData = request["app_dict"] as? [String: String] else {
                return (false, "Missing or malformed 'app_dict'")
            }
            guard let bundleID = appData["bundle_id"], !bundleID.isEmpty else {
                return (false, "Missing or empty 'bundle_id' in 'app_dict'")
            }
        }
        return (true, "")
    }

    /// returns uid and gid of peer (client)
    func getpeerid() -> (Int, Int) {
        var credStruct = xucred()
        var credStructSize = socklen_t(MemoryLayout<xucred>.stride)
        let success = getsockopt(clientSocket.fd, 0, LOCAL_PEERCRED, &credStruct, &credStructSize)
        if success != 0 {
            return (-1, -1)
        }
        if credStruct.cr_version != XUCRED_VERSION {
            return (-2, -2)
        }
        let uid = Int(credStruct.cr_uid)
        let gids = credStruct.cr_groups
        return (uid, Int(gids.0))
    }

    func sendString(_ string: String) throws {
        if let data = string.data(using: .utf8) {
            try sendData(data)
        }
    }
}

class AppUsageServer: UNIXDomainSocketServer {
    var logger = MunkiLogger(logname: APPUSAGED_LOGFILENAME)

    /// Handle an incoming appusage event
    override func handleConnection(_ clientSocket: UNIXDomainSocket) async {
        let connectionHandler = AppUsageServerRequestHandler(
            server: self, clientSocket: clientSocket
        )
        await connectionHandler.handle()
        clientSocket.close()
    }

    override func log(_ message: String) {
        logger.notice(message)
    }

    func debugLog(_ message: String) {
        logger.debug(message)
    }

    override func logError(_ message: String) {
        logger.error("ERROR: " + message)
    }

    /// Rotate our log if it's too large
    func rotateServerLog() {
        let logPath = logNamed(APPUSAGED_LOGFILENAME)
        let MAX_LOGFILE_SIZE = 1_000_000
        if pathIsRegularFile(logPath),
           let attributes = try? FileManager.default.attributesOfItem(atPath: logPath)
        {
            let filesize = (attributes as NSDictionary).fileSize()
            if filesize > MAX_LOGFILE_SIZE {
                rotateLog(logPath)
            }
        }
    }
}

func main() async -> Int32 {
    // check to see if we're root
    if NSUserName() != "root" {
        printStderr("You must run this as root!")
        // sleep to make launchd happy
        sleep(10)
        return -1
    }

    if !verifyExecutableOwnershipAndPermissions() {
        // sleep to make launchd happy
        sleep(10)
        return -1
    }

    // get socket file descriptor from launchd
    guard let socketFD = try? getSocketFd(APPNAME) else {
        munkiLog("Could not get socket descriptor from launchd", logFile: APPUSAGED_LOGFILENAME)
        // sleep to make launchd happy
        sleep(10)
        return 1
    }

    let daemon = AppUsageServer(fd: socketFD, debug: DEBUG)
    daemon.rotateServerLog()
    do {
        try await daemon.run(withTimeout: 10)
    } catch {
        daemon.logError("\(APPNAME) failed: \(error)")
        return 1
    }
    return 0
}

// run it!
await exit(main())
