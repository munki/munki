//
//  scriptutils.swift
//  munki
//
//  Created by Greg Neagle on 8/5/24.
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

private let display = DisplayAndLog.main

/// Writes string data to path.
/// Returns success or failure as a boolean.
func createExecutableFile(
    atPath path: String,
    withStringContents stringContents: String,
    posixPermissions: Int = 0o700
) -> Bool {
    let data = stringContents.data(using: .utf8)
    return FileManager.default.createFile(
        atPath: path,
        contents: data,
        attributes: [FileAttributeKey.posixPermissions: posixPermissions]
    )
}

/// Runs a script, processes its output
class ScriptRunner: AsyncProcessRunner {
    private var remainingOutput = ""
    private var remainingError = ""

    func linesAndRemainderOf(_ str: String) -> ([String], String) {
        var lines = str.trailingNewlineTrimmed.split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        ).map(String.init)
        var remainder = ""
        if lines.count > 0, !str.hasSuffix("\n") {
            // last line of string did not end with a newline; might be a partial
            remainder = lines.last ?? ""
            lines.removeLast()
        }
        return (lines, remainder)
    }

    override func processOutput(_ str: String) {
        super.processOutput(str)
        let (lines, remainder) = linesAndRemainderOf(remainingOutput + str)
        remainingOutput = remainder
        for line in lines {
            display.info(line)
        }
    }

    override func processError(_ str: String) {
        super.processError(str)
        let (lines, remainder) = linesAndRemainderOf(remainingError + str)
        remainingError = remainder
        for line in lines {
            display.info(line)
        }
    }
}

/// Logs that a script is about to run and, if needed, sets an indeterminate progress bar.
/// Call `endScript()` when done.
private func beginScript(itemName: String, scriptName: String, suppressError: Bool) {
    if suppressError {
        display.detail("Running \(scriptName) for \(itemName)")
    } else {
        display.minorStatus("Running \(scriptName) for \(itemName)")
    }
    if DisplayOptions.munkistatusoutput {
        // set indeterminate progress bar
        munkiStatusPercent(-1)
    }
}

/// Clears the indeterminate progress bar set by `beginScript`
private func endScript() {
    if DisplayOptions.munkistatusoutput {
        // clear indeterminate progress bar
        munkiStatusPercent(0)
    }
}

/// Displays a labeled block of script output as errors
private func displayScriptOutput(_ label: String, _ text: String) {
    if text.isEmpty {
        display.error("<no \(label) output>")
        return
    }
    display.error("\(label):")
    display.error(String(repeating: "-", count: 78))
    for line in text.components(separatedBy: .newlines) {
        display.error("    " + line)
    }
    display.error(String(repeating: "-", count: 78))
}

/// Runs a script, Returns return code.
func runScript(_ path: String, itemName: String, scriptName: String, suppressError: Bool = false) async -> Int {
    beginScript(itemName: itemName, scriptName: scriptName, suppressError: suppressError)
    defer { endScript() }

    let proc = ScriptRunner(path)
    await proc.run()
    let result = proc.results

    if result.exitcode != 0, !suppressError {
        display.error("Running \(scriptName) for \(itemName) failed with exitcode \(result.exitcode)")
        displayScriptOutput("stderr", result.error)
        displayScriptOutput("stdout", result.output)
    } else if !suppressError {
        munkiLog("Running \(scriptName) for \(itemName) was successful.")
    }

    return result.exitcode
}

/// Runs a script, Returns CLIResults.
func runScriptAndReturnResults(_ path: String, itemName: String, scriptName: String, suppressError: Bool = false, timeout: Int = 60) async -> CLIResults {
    beginScript(itemName: itemName, scriptName: scriptName, suppressError: suppressError)
    defer { endScript() }

    do {
        return try await runCliAsync(path, timeout: timeout)
    } catch {
        // runCliAsync(timeout:) only ever throws ProcessError.timeout
        return CLIResults(exitcode: -1, error: "\(scriptName) timed out after \(timeout) seconds", timedOut: true)
    }
}

private struct EmbeddedScriptError: Error {
    let message: String
    /// true if the script was present but failed validation
    var isInvalidScript = false
}

/// Extracts the script named `name` from the pkginfo, validates it, and writes it to a
/// temp file. Returns the item name and script path. Throws an EmbeddedScriptError if the
/// script could not be prepared (in which case it never ran).
private func prepareEmbeddedScript(
    name: String, pkginfo: PlistDict
) throws -> (itemName: String, path: String) {
    let itemName = pkginfo["name"] as? String ?? "<unknown>"
    guard let scriptText = pkginfo[name] as? String else {
        throw EmbeddedScriptError(message: "Missing script \(name) for \(itemName)")
    }
    if let problem = scriptProblem(scriptText) {
        throw EmbeddedScriptError(
            message: "Invalid \(name) for \(itemName): \(problem)", isInvalidScript: true
        )
    }
    guard let tempdir = TempDir.shared.makeTempDir() else {
        throw EmbeddedScriptError(message: "Could not create a temporary directory for \(name)")
    }
    let scriptPath = (tempdir as NSString).appendingPathComponent(name)
    guard createExecutableFile(atPath: scriptPath, withStringContents: scriptText) else {
        throw EmbeddedScriptError(message: "Failed to create executable file for \(name)")
    }
    return (itemName, scriptPath)
}

/// Runs a script embedded in the pkginfo.
/// Returns the result code.
func runEmbeddedScript(name: String, pkginfo: PlistDict, suppressError: Bool = false) async -> Int {
    do {
        let script = try prepareEmbeddedScript(name: name, pkginfo: pkginfo)
        return await runScript(script.path, itemName: script.itemName, scriptName: name, suppressError: suppressError)
    } catch let error as EmbeddedScriptError {
        // suppressError is for errors from the script itself; this one means it never ran
        display.error(error.message)
    } catch {}
    return -1
}

/// Runs a script embedded in the pkginfo.
/// Returns CLIResults
func runEmbeddedScriptAndReturnResults(name: String, pkginfo: PlistDict, suppressError: Bool = false, timeout: Int = 60) async -> CLIResults {
    do {
        let script = try prepareEmbeddedScript(name: name, pkginfo: pkginfo)
        return await runScriptAndReturnResults(script.path, itemName: script.itemName, scriptName: name, suppressError: suppressError, timeout: timeout)
    } catch let error as EmbeddedScriptError {
        // callers get the message in the results; only a script that failed validation
        // is also displayed, since that means the pkginfo itself is bad
        if error.isInvalidScript {
            display.error(error.message)
        }
        return CLIResults(exitcode: -1, error: error.message)
    } catch {
        return CLIResults(exitcode: -1, error: "Unexpected error preparing \(name)")
    }
}

enum ExternalScriptError: Error {
    case general
    case notFound
    case statusError(detail: String)
    case insecurePermissions(detail: String)
}

/// Check the permissions on a given file path; fail if owner or group
/// does not match the munki process (default: root/admin) or the group is not
/// 'wheel', or if other users are able to write to the file. This prevents
/// escalated execution of arbitrary code.
func verifyFileOnlyWritableByMunkiAndRoot(_ path: String) throws {
    let filemanager = FileManager.default
    let thisProcessOwner = NSUserName()
    var attributes: NSDictionary
    do {
        attributes = try filemanager.attributesOfItem(atPath: path) as NSDictionary
    } catch {
        throw ExternalScriptError.statusError(
            detail: "\(path): could not get filesystem attributes"
        )
    }
    let owner = attributes.fileOwnerAccountName()
    let group = attributes.fileGroupOwnerAccountName()
    let mode = attributes.filePosixPermissions()
    if !["root", thisProcessOwner].contains(owner) {
        throw ExternalScriptError.insecurePermissions(
            detail: "\(path) owner is not root or owner of munki process!"
        )
    }
    if !["admin", "wheel"].contains(group) {
        throw ExternalScriptError.insecurePermissions(
            detail: "\(path) group is not in wheel or admin!"
        )
    }
    if UInt16(mode) & S_IWOTH != 0 {
        throw ExternalScriptError.insecurePermissions(
            detail: "\(path) is world writable!"
        )
    }
}

/// Verifies path is executable
func verifyExecutable(_ path: String) throws {
    if !FileManager.default.isExecutableFile(atPath: path) {
        throw ExternalScriptError.statusError(
            detail: "\(path) is not executable"
        )
    }
}

/// Run a script (e.g. preflight/postflight) and return a result.
func runExternalScript(_ scriptPath: String, arguments: [String] = [], allowInsecure: Bool = false, timeout: Int = 60) async throws -> CLIResults {
    if !pathExists(scriptPath) {
        throw ExternalScriptError.notFound
    }
    do {
        if !allowInsecure {
            try verifyFileOnlyWritableByMunkiAndRoot(scriptPath)
        }
        try verifyExecutable(scriptPath)
    } catch let ExternalScriptError.insecurePermissions(detail) {
        throw ProcessError.error(description: "Skipping execution: \(detail)")
    } catch let ExternalScriptError.statusError(detail) {
        throw ProcessError.error(description: "Skipping execution: \(detail)")
    }

    let result = try await runCliAsync(scriptPath, arguments: arguments, timeout: timeout)
    if !result.failureDetail.isEmpty {
        // the script could not be launched
        throw ProcessError.error(description: result.failureDetail)
    }
    return result
}
