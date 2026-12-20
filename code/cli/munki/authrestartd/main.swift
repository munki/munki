//
//  main.swift
//  authrestartd
//
//  Created by Greg Neagle on 1/4/25.
//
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
private let APPNAME = "authrestartd"
private let LOGFILENAME = "authrestartd.log"
private let MAX_REQUEST_SIZE = 16384
private let READ_TIMEOUT = 2 // seconds

class FDEUtilError: MunkiError {}

/// Class for working with fdesetup
class FDEUtil {
    var server: AuthRestartServer
    var uid: Int
    var request: PlistDict

    init(server: AuthRestartServer, uid: Int, request: PlistDict) {
        self.server = server
        self.uid = uid
        self.request = request
    }

    /// Stores a password for later use for authrestart
    func storePassword(_ password: String, username: String = "") {
        server.storedPassword = password
        if !username.isEmpty {
            server.storedUsername = username
        } else {
            server.log("No username was stored for authrestart")
        }
    }

    /// Convenience method: logs a message, then returns it so we can throw an error
    /// with the same message
    func logAndReturn(_ message: String) -> String {
        server.log(message)
        return message
    }

    /// Handle our request
    func handle() throws -> String {
        guard let task = request["task"] as? String else {
            throw FDEUtilError("Request missing task")
        }
        switch task {
        case "restart":
            return try handleRestart()
        case "delayed_authrestart":
            return try handleDelayedAuthRestart()
        case "store_password":
            return try handleStorePassword()
        case "verify_can_attempt_auth_restart":
            return try handleVerifyCanAttemptAuthRestart()
        case "verify_recovery_key_present":
            return try handleVerifyRecoveryKeyPresent()
        case "verify_user":
            return try handleVerifyUser()
        case "verify_filevault":
            return try handleVerifyFileVault()
        default:
            // the task is not one we know how to handle
            throw FDEUtilError(logAndReturn("Unknown task request: \(sanitizedForLog(task, maxLength: 40))"))
        }
    }

    /// Attempt to perform an authrestart, falling back to a regular restart
    func handleRestart() throws -> String {
        server.log("Restart request from uid \(uid)")
        guard uid == 0 else {
            throw FDEUtilError(logAndReturn("Restart request denied: request must come from root"))
        }
        server.log("Stored username for authrestart: \(server.storedUsername ?? "<none>")")
        if server.storedPassword == nil {
            server.log("No stored password!")
        }
        let password = server.storedPassword ?? ""
        let username = server.storedUsername ?? ""
        doAuthorizedOrNormalRestart(username: username, password: password)
        server.log("Triggered restart")
        return "RESTARTING"
    }

    /// Set up a delayed authrestart. Defaults to waiting indefinitely,
    /// so the next "normal" restart becomes an authrestart.
    func handleDelayedAuthRestart() throws -> String {
        server.log("Delayed restart request from uid: \(uid)")
        guard uid == 0 else {
            throw FDEUtilError(logAndReturn("Delayed auth restart request denied: request must come from root"))
        }
        server.log("Stored username for delayed authrestart: \(server.storedUsername ?? "<none>")")
        let password = server.storedPassword ?? ""
        let username = server.storedUsername ?? ""
        let delayMinutes = request["delayminutes"] as? Int ?? -1
        if performAuthRestart(username: username, password: password, delayMinutes: delayMinutes) {
            server.log("Configured delayed auth restart")
            return "DONE"
        }
        throw FDEUtilError(logAndReturn("Delayed auth restart request failed"))
    }

    /// Store a password for later fdesetup authrestart
    func handleStorePassword() throws -> String {
        // Any local user may do this, and it replaces whatever password was stored before.
        // That's deliberate: the worst a caller can do is store a wrong password, which
        // means we can't set up an authorized restart until the right one is stored again.
        // Requiring the username to match the caller's uid wouldn't prevent that,
        // because any caller can look up its own username.
        server.log("Store password request from uid: \(uid)")
        guard let password = request["password"] as? String else {
            throw FDEUtilError(logAndReturn("No password in request"))
        }
        let username = request["username"] as? String ?? ""
        server.log("Username in request: \(username)")
        // don't hold on to a password we couldn't use: this applies whether or not
        // the request includes a username
        if let reason = reasonToRefuseStoringPassword(username: username) {
            throw FDEUtilError(logAndReturn("Not storing password: \(reason)"))
        }
        storePassword(password, username: username)
        server.log("Password stored.")
        return "DONE"
    }

    /// Check if we have all the required bits to attempt an auth restart
    func handleVerifyCanAttemptAuthRestart() throws -> String {
        server.log("Verify ready for auth restart")
        var havePassword = false
        if let password = server.storedPassword,
           !password.isEmpty
        {
            havePassword = true
        }
        if canAttemptAuthRestart(havePassword: havePassword) {
            server.log("Ready for auth restart attempt")
            return "READY"
        }
        throw FDEUtilError(logAndReturn("Not ready for FileVault auth restart"))
    }

    /// Check if a plist containing a recovery key or password is present
    func handleVerifyRecoveryKeyPresent() throws -> String {
        server.log("Verify recovery key request")
        if getAuthRestartKey(quiet: true) != nil {
            server.log("Valid recovery key plist found")
            return "PRESENT"
        }
        throw FDEUtilError(logAndReturn("No valid recovery key plist"))
    }

    /// Check to see if we can perform an authrestart for this user.
    /// FileVault must be active, the hardware must support authrestart,
    /// and the user must be enabled for FileVault.
    func handleVerifyUser() throws -> String {
        guard let username = request["username"] as? String else {
            throw FDEUtilError(logAndReturn("Verify user request with no username"))
        }
        server.log("Verify FileVault user request for \(username)")
        if canAttemptAuthRestartFor(username) {
            server.log("User \(username) ok for auth restart")
            return "USER VERIFIED"
        }
        throw FDEUtilError(logAndReturn("User \(username) can't do auth restart"))
    }

    /// Check if FileVault is active
    func handleVerifyFileVault() throws -> String {
        server.log("Verify FileVault request")
        if filevaultIsActive() {
            server.log("FileVault is active.")
            return "FILEVAULT ON"
        }
        throw FDEUtilError(logAndReturn("FileVault is not active."))
    }
}

class AuthRestartRequestHandler {
    var server: AuthRestartServer
    var clientSocket: UNIXDomainSocket

    init(server: AuthRestartServer, clientSocket: UNIXDomainSocket) {
        self.server = server
        self.clientSocket = clientSocket
    }

    func handle() async {
        server.debugLog("Handling request")
        let (uid, gid) = getpeerid()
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
            // requests can contain a password, so log facts about the data and never its content
            server.logError("Request is not a plist dictionary: \(describeUnusableRequest(requestData))")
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
        let handler = FDEUtil(server: server, uid: uid, request: request)
        do {
            let result = try handler.handle()
            try? sendString("OK:\(result)\n")
        } catch {
            try? sendString("ERROR:\(error.localizedDescription)\n")
        }
    }

    /// Reads a request from the connected socket; see UNIXDomainSocket.readRequest().
    /// A request is complete when it parses as a plist.
    func readData(maxsize: Int = 1024, timeout: Int = 10) throws -> Data {
        let data = try clientSocket.readRequest(
            maxsize: maxsize,
            timeout: timeout,
            isComplete: { (try? readPlist(fromData: $0)) != nil },
            onReadError: { server.logError("Error reading from socket or connection closed: \($0)") }
        )
        server.debugLog("Received: \(data.count) bytes")
        return data
    }

    /// Sends the provided data to the connected client.
    /// - Parameter data: The data to send
    func sendData(_ data: Data) throws {
        server.debugLog("Writing \(data.count) bytes")
        do {
            let bytesWritten = try clientSocket.write(data: data)
            server.debugLog("\(bytesWritten) bytes written")
        } catch let e as UNIXDomainSocketError {
            server.logError("Error sending data")
            throw e
        }
    }

    /// Checks that the request has the fields its task needs, with the right types.
    /// Returns (true, "") if valid, or (false, reason) if not. The reason never includes
    /// any of the request's values, since it could contain a password.
    func verifyRequestSyntax(_ request: PlistDict) -> (Bool, String) {
        if let problem = authRestartRequestError(request) {
            return (false, problem)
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

class AuthRestartServerError: MunkiError {}

class AuthRestartServer: UNIXDomainSocketServer {
    var storedUsername: String?
    var storedPassword: String?

    override func handleConnection(_ clientSocket: UNIXDomainSocket) async {
        let connectionHandler = AuthRestartRequestHandler(
            server: self, clientSocket: clientSocket
        )
        await connectionHandler.handle()
        clientSocket.close()
    }

    override func run(withTimeout timeout: Int = 0) async throws {
        try listenOnSocket()
        listening = true
        var currentTimeout = timeout
        while listening {
            do {
                try await waitForConnection(withTimeout: currentTimeout)
            } catch let e as UNIXDomainSocketError {
                switch e {
                case .timeoutError:
                    if debug {
                        log("Timeout waiting for connection")
                    }
                    if let storedPassword, !storedPassword.isEmpty {
                        // once we've stored a password we need to keep running;
                        // we can't exit on idle
                        if debug {
                            log("Not exiting because we have a stored password")
                        }
                        currentTimeout = 0
                    } else {
                        // no connection for some time and we haven't stored
                        // a password, so we can exit
                        log("Exiting due to timeout")
                        stop()
                    }
                default:
                    stop()
                    logError("\(e)")
                }
            }
        }
    }

    override func log(_ message: String) {
        munkiLog(message, logFile: LOGFILENAME)
    }

    func debugLog(_ message: String) {
        if debug {
            log(message)
        }
    }

    override func logError(_ message: String) {
        munkiLog("ERROR: " + message, logFile: LOGFILENAME)
    }

    /// Rotate our log if it's too large
    func rotateServerLog() {
        rotateLog(LOGFILENAME, ifLargerThan: 1_000_000)
    }
}

func main() async -> Int32 {
    // check to see if we're root
    if NSUserName() != "root" {
        printStderr("You must run this as root!")
        // sleep to make launchd happy
        usleep(1_000_000 * 10)
        return 1
    }

    if !verifyExecutableOwnershipAndPermissions() {
        // sleep to make launchd happy
        usleep(1_000_000 * 10)
        return 1
    }

    // get socket file descriptor from launchd
    guard let socketFD = try? getSocketFd(APPNAME) else {
        munkiLog("Could not get socket descriptor from launchd", logFile: LOGFILENAME)
        // sleep to make launchd happy
        usleep(1_000_000 * 10)
        return 1
    }

    let daemon = AuthRestartServer(fd: socketFD, debug: DEBUG)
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
