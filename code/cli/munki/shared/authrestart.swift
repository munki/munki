//
//  authrestart.swift
//  munki
//
//  Created by Greg Neagle on 1/3/25.
//  Copyright 2025-2026 The Munki Project. All rights reserved.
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

/// a Singleton struct to hold shared config values
struct Authrestart {
    static var logger = MunkiLogger(logname: "authrestartd.log")
    private init() {} // prevents assigning an instance to another variable
}

/// Check if FileVault is enabled; returns true or false accordingly.
func filevaultIsActive() -> Bool {
    Authrestart.logger.debug1("Checking if FileVault is enabled...")
    let result = runCLI("/usr/bin/fdesetup", arguments: ["isactive"])
    if result.exitcode != 0 {
        if result.output.contains("false") {
            Authrestart.logger.debug1("FileVault appears to be disabled...")
        } else {
            Authrestart.logger.warning("Error running fdsetup: \(result.output) \(result.error)")
        }
        return false
    }
    if result.output.contains("true") {
        Authrestart.logger.debug1("FileVault appears to be enabled...")
        return true
    }
    Authrestart.logger.debug1("Could not confirm FileVault is enabled...")
    return false
}

/// Checks if an Authorized Restart is supported; returns true or false accordingly.
func supportsAuthRestart() -> Bool {
    Authrestart.logger.debug1("Checking if FileVault can perform an AuthRestart...")
    let result = runCLI("/usr/bin/fdesetup", arguments: ["supportsauthrestart"])
    if result.exitcode != 0 {
        Authrestart.logger.warning("Error running fdsetup: \(result.output) \(result.error)")
        return false
    }
    if result.output.contains("true") {
        Authrestart.logger.debug1("FileVault supports AuthRestart...")
        return true
    }
    Authrestart.logger.debug1("FileVault AuthRestart is not supported...")
    return false
}

/// Returns a boolean indicating if username is in the list of FileVault authorized users
func isFilevaultUser(_ username: String) -> Bool {
    let result = runCLI("/usr/bin/fdesetup", arguments: ["list"])
    if result.exitcode != 0 {
        Authrestart.logger.warning("Error running fdsetup: \(result.output) \(result.error)")
        return false
    }
    // output is in the format
    // jsmith,911D2742-7983-436D-9FA3-3F6B7421684B
    // tstark,5B0EBEE6-0917-47B2-BFF3-78A9DE437D65
    for line in result.output.split(separator: "\n") {
        let parts = line.split(separator: ",")
        if parts.count == 2, parts[0] == username {
            Authrestart.logger.debug1("Found \(username) in FileVault authorized users...")
            return true
        }
    }
    Authrestart.logger.debug1("Did not find \(username) in FileVault authorized users...")
    return false
}

/// Returns a boolean to indicate if all the needed conditions are present
/// for us to attempt an authrestart with username's password
func canAttemptAuthRestartFor(_ username: String) -> Bool {
    let performAuthRestarts = boolPref("PerformAuthRestarts") ?? false
    return performAuthRestarts && filevaultIsActive() && supportsAuthRestart() && isFilevaultUser(username)
}

/// Returns the reason we should refuse to hold a FileVault password for a later authorized
/// restart, or nil if it's fine to keep it. We only keep a password we could actually use:
/// authorized restarts must be enabled, FileVault must be active, and the hardware must support
/// them. If a username is given, that user must also be able to unlock the volume.
/// A request that leaves the username out is not exempt from any of the other checks.
/// The checks are parameters so they can be replaced in tests; they run only as needed.
func reasonToRefuseStoringPassword(
    username: String,
    performAuthRestarts: Bool = boolPref("PerformAuthRestarts") ?? false,
    isFileVaultActive: () -> Bool = filevaultIsActive,
    supportsAuthRestart supports: () -> Bool = supportsAuthRestart,
    isFileVaultUser: (String) -> Bool = isFilevaultUser
) -> String? {
    if !performAuthRestarts {
        return "Authorized restarts are not enabled"
    }
    if !isFileVaultActive() {
        return "FileVault is not active"
    }
    if !supports() {
        return "This Mac does not support authorized restarts"
    }
    if !username.isEmpty, !isFileVaultUser(username) {
        return "User \(username) can't do FileVault auth restart"
    }
    return nil
}

/// The tasks authrestartd knows how to do
let AUTHRESTART_TASKS: Set<String> = [
    "restart",
    "delayed_authrestart",
    "store_password",
    "verify_can_attempt_auth_restart",
    "verify_recovery_key_present",
    "verify_user",
    "verify_filevault",
]

/// Longest values (in UTF-8 bytes) we'll accept for these fields of a request
let AUTHRESTART_MAX_USERNAME_LENGTH = 256
let AUTHRESTART_MAX_PASSWORD_LENGTH = 1024

/// Checks that a request to authrestartd has the fields its task needs, with the right types.
/// Returns nil if the request is fine, or a message to send back to the client.
/// The messages name fields and don't repeat values, because a request can contain a password.
/// The one exception is an unknown task name, which is shown if it looks like an identifier.
func authRestartRequestError(_ request: PlistDict) -> String? {
    guard let task = request["task"] as? String, !task.isEmpty else {
        return "Missing or empty 'task'"
    }
    guard AUTHRESTART_TASKS.contains(task) else {
        // task names are short identifiers; anything else isn't worth repeating back
        let looksLikeAnIdentifier = task.utf8.count <= 40
            && task.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0" ... "9").contains(Character($0)) || $0 == "_") }
        return looksLikeAnIdentifier ? "Unknown task: \(task)" : "Unknown task"
    }

    /// Checks a string field; returns a message if it's the wrong type, too long, or (when required) empty
    func problemWithString(_ key: String, required: Bool, maxLength: Int, allowEmpty: Bool = false) -> String? {
        guard let value = request[key] else {
            return required ? "Missing '\(key)'" : nil
        }
        guard let string = value as? String else {
            return "'\(key)' must be a string"
        }
        if string.isEmpty, required, !allowEmpty {
            return "Empty '\(key)'"
        }
        if string.utf8.count > maxLength {
            return "'\(key)' is too long"
        }
        return nil
    }

    switch task {
    case "store_password":
        // an empty password is accepted (and is useless); it has always been
        return problemWithString("password", required: true, maxLength: AUTHRESTART_MAX_PASSWORD_LENGTH, allowEmpty: true)
            ?? problemWithString("username", required: false, maxLength: AUTHRESTART_MAX_USERNAME_LENGTH)
    case "verify_user":
        return problemWithString("username", required: true, maxLength: AUTHRESTART_MAX_USERNAME_LENGTH)
    case "delayed_authrestart":
        // -1 means wait for the next restart; anything below that means nothing to fdesetup
        if let delay = request["delayminutes"] {
            guard let minutes = delay as? Int else {
                return "'delayminutes' must be an integer"
            }
            if minutes < -1 {
                return "'delayminutes' must be -1 or more"
            }
        }
        return nil
    default:
        // the other tasks don't use any fields
        return nil
    }
}

/// Returns the strings captured by group 1 of every match of `pattern` in `text`
private func capturedStrings(matching pattern: String, in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).compactMap { match in
        Range(match.range(at: 1), in: text).map { String(text[$0]) }
    }
}

/// Describes a request we couldn't use, for the log, without including anything the
/// request said. Requests can contain a FileVault password, so none of the data is logged:
/// not the bytes, not parts of them, and not the parser's error message (which can quote the
/// character it stumbled on). The description has only facts about the data:
/// its size, what format it looks like, whether it looks cut off, the parser's error code and
/// line number, and for an XML plist the names of the keys that appear and the value of "task"
/// (which can only be a short identifier). Values of other keys, like "password", are never shown.
func describeUnusableRequest(_ data: Data) -> String {
    var facts = ["\(data.count) bytes"]
    if data.isEmpty {
        return facts[0]
    }
    let text = String(data: data, encoding: .utf8)
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let isBinary = data.starts(with: Data("bplist".utf8))
    let isXML = trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<plist")
    if isBinary {
        facts.append("binary plist")
    } else if isXML {
        facts.append("XML plist")
        facts.append(trimmed.hasSuffix("</plist>") ? "ends with </plist>" : "cut off: does not end with </plist>")
    } else {
        facts.append(text == nil ? "not a plist (not valid UTF-8)" : "not a plist")
    }

    // what the parser makes of it, but only the numbers from its message
    do {
        let plist = try readPlist(fromData: data)
        if plist is PlistDict {
            facts.append("parses as a plist dictionary")
        } else {
            // describe the kind of thing it is, never what's in it
            let kind: String
            switch plist {
            case is [Any]: kind = "an array"
            case is String: kind = "a string"
            case is Data: kind = "data"
            case is Date: kind = "a date"
            case is NSNumber: kind = "a number"
            default: kind = "something else"
            }
            facts.append("parses as a plist, but it's \(kind), not a dictionary")
        }
    } catch {
        let message = "\(error)"
        var details = [String]()
        if let code = capturedStrings(matching: #"Code=(\d{1,6})"#, in: message).first {
            details.append("code \(code)")
        }
        if let line = capturedStrings(matching: #"line (\d{1,9})"#, in: message).first {
            details.append("line \(line)")
        }
        facts.append("parser error" + (details.isEmpty ? "" : " (" + details.joined(separator: ", ") + ")"))
    }

    if isXML, let text {
        // names of the keys whose tags are complete; never anything about their values
        let keys = capturedStrings(matching: #"<key>([A-Za-z0-9_.-]{1,40})</key>"#, in: text)
        if !keys.isEmpty {
            facts.append("keys seen: " + keys.prefix(20).joined(separator: ", "))
        }
        // "task" is a short identifier. Only show it if that's what it looks like
        if let task = capturedStrings(
            matching: #"<key>task</key>\s*<string>([A-Za-z0-9_]{1,40})</string>"#, in: text
        ).first {
            facts.append("task: \(task)")
        }
    }
    return facts.joined(separator: "; ")
}

/// Returns recovery key as a string. If we fail to get the proper information, returns nil.
/// If quiet is set, fail silently
func getAuthRestartKey(quiet: Bool = false) -> String? {
    // check to see if recovery key preference is set
    guard let recoveryKeyPlist = pref("RecoveryKeyFile") as? String else {
        if !quiet {
            Authrestart.logger.debug1("RecoveryKeyFile preference is not set")
        }
        return nil
    }
    if !quiet {
        Authrestart.logger.debug1("RecoveryKeyFile preference is set to \(recoveryKeyPlist)")
    }
    // try to get the recovery key from the defined location
    guard let recoveryKeyDict = try? readPlist(fromFile: recoveryKeyPlist) as? PlistDict,
          let recoveryKey = recoveryKeyDict["RecoveryKey"] as? String
    else {
        if !quiet {
            Authrestart.logger.error("Could not retrieve recovery key from \(recoveryKeyPlist).")
        }
        return nil
    }
    return recoveryKey
}

/// Returns a boolean to indicate if all the needed conditions are present for us to attempt an authrestart
func canAttemptAuthRestart(havePassword: Bool = false) -> Bool {
    let performAuthRestarts = boolPref("PerformAuthRestarts") ?? false
    return performAuthRestarts && filevaultIsActive() && supportsAuthRestart() && (havePassword || getAuthRestartKey(quiet: true) != nil)
}

/// When called this will perform an authorized restart. Before trying
/// to perform an authorized restart it checks to see if the machine supports
/// the feature. If supported it will look for the defined plist containing
/// a key called RecoveryKey. If this doesn't exist, it will use a password
/// (or recovery key) passed into the function. It will use that value to
/// perform the restart.
func performAuthRestart(
    username: String = "",
    password: String = "",
    delayMinutes: Int = 0
) -> Bool {
    Authrestart.logger.debug1("Checking if performing an Auth Restart is fully supported...")
    if !supportsAuthRestart() {
        Authrestart.logger.info("Machine doesn't support Authorized Restarts...")
        return false
    }
    Authrestart.logger.debug1("Machine supports Authorized Restarts...")
    let fvPassword = (getAuthRestartKey() ?? password)
    if fvPassword.isEmpty {
        Authrestart.logger.info("No password or recovery key provided...")
        return false
    }
    var keys = [String: String]()
    keys["Password"] = fvPassword
    if !username.isEmpty {
        keys["Username"] = username
    }
    guard let inputPlist = try? plistToString(keys) else {
        Authrestart.logger.error("Could not create auth plist for fdesetup")
        return false
    }
    if delayMinutes == 0 {
        Authrestart.logger.info("Attempting an Authorized Restart now...")
    } else {
        Authrestart.logger.info("Configuring a delayed Authorized Restart...")
    }
    let result = runCLI("/usr/bin/fdesetup", arguments: ["authrestart", "-delayminutes", String(delayMinutes), "-inputplist"], stdIn: inputPlist)
    if result.exitcode == 0 {
        // fdesetup reports success
        return true
    }
    if result.error.contains("System is being restarted") {
        return true
    }
    Authrestart.logger.error(result.error)
    return false
}

/// Do a shutdown if needed, or an authrestart if allowed/possible, else do a normal restart.
/// This is called by both authrestartd and managedsoftwareupdate
func doAuthorizedOrNormalRestart(
    username: String = "",
    password: String = "",
    shutdown: Bool = false
) {
    if shutdown {
        // we need a shutdown here instead of any type of restart
        Authrestart.logger.info("Shutting down now.")
        Authrestart.logger.debug1("Performing a regular shutdown...")
        _ = runCLI("/sbin/shutdown", arguments: ["-h", "-o", "now"])
        return
    }
    Authrestart.logger.info("Restarting now.")
    let performAuthRestarts = boolPref("PerformAuthRestarts") ?? false
    let haveRecoveryKeyFile = !(stringPref("RecoveryKeyFile") ?? "").isEmpty
    if filevaultIsActive(),
       performAuthRestarts,
       haveRecoveryKeyFile || !password.isEmpty
    {
        Authrestart.logger.debug1("Configured to perform AuthRestarts...")
        // try to perform an auth restart
        if !performAuthRestart(username: username, password: password) {
            // if we got to here then the auth restart failed
            // notify that it did then perform a normal restart
            Authrestart.logger.warning("Authorized Restart failed. Performing normal restart...")
        } else {
            // we successfully triggered an authrestart
            return
        }
    }
    // fall back to normal restart
    Authrestart.logger.info("Performing a regular restart...")
    _ = runCLI("/sbin/shutdown", arguments: ["-r", "now"])
}
