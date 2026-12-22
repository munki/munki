//
//  main.swift
//  launchapp
//
//  Created by Greg Neagle on 8/7/24.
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
import os

// A tool that launches the app in arguments in the context of the current user.

/// How long to wait for open to finish before giving up on it
private let OPEN_TIMEOUT_SECONDS: TimeInterval = 60

private let logger = Logger(subsystem: "com.googlecode.munki.launchapp", category: "")

/// Reports a problem in the unified log, where there's a record even when launchd runs us
/// (it throws away what we print), and on stderr for anyone running us by hand.
func reportError(_ message: String) {
    logger.error("\(message, privacy: .public)")
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func main() {
    let consoleUser = getConsoleUser().lowercased()
    let thisUser = NSUserName().lowercased()
    // Only launch the app if we're in the console user's session, so it doesn't appear in the
    // session of a user who is logged in but switched away (fast user switching).
    // The second case, nobody logged in and we're root, can't happen when launchd runs us from
    // Munki's launch agents: they're limited to Aqua (GUI) sessions, which are never root's.
    // It only applies if launchapp is run by hand, as root, with no one at the console.
    if (consoleUser == thisUser) || (consoleUser.isEmpty && thisUser == "root") {
        var arguments = CommandLine.arguments
        if arguments.count > 1 {
            arguments.removeFirst()
        } else {
            reportError("Must specify an app to launch!")
            exit(1)
        }
        // (open normally returns at once, but if it ever hangs, so would we: launchd won't start
        // another of us while this one is running, so the app would never be launched)
        let result: TimedProcessResult
        do {
            result = try runWithTimeout("/usr/bin/open", arguments: arguments, timeout: OPEN_TIMEOUT_SECONDS)
        } catch {
            reportError("Error launching app: \(error)")
            exit(1)
        }
        // pass along anything open said, as it would have if we'd left stderr alone
        if !result.errorOutput.isEmpty {
            FileHandle.standardError.write(Data(result.errorOutput.utf8))
        }
        let command = "open \(arguments.joined(separator: " "))"
        var status: Int32 = 0
        if result.timedOut {
            reportError("\(command) did not finish within \(Int(OPEN_TIMEOUT_SECONDS)) seconds, so it was stopped")
            status = 1
        } else if result.endedBySignal {
            reportError("\(command) was killed by signal \(result.status)")
            status = 1
        } else if result.status != 0 {
            let details = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            reportError("\(command) failed with status \(result.status)" + (details.isEmpty ? "" : ": \(details)"))
            status = result.status
        }
        // sleep 10 secs to make launchd happy
        usleep(10_000_000)
        exit(status)
    } else {
        // we aren't in the current GUI session
        // sleep 10 secs to make launchd happy
        usleep(10_000_000)
        exit(0)
    }
}

main()
