//
//  runwithtimeout.swift
//  munki
//
//  Created by Greg Neagle on 12/22/26.
//  Copyright 2026-2027 The Munki Project. All rights reserved.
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

// A small way to run a process and give up on it if it takes too long, that depends on nothing
// but Foundation. (cliutils.swift has more general tools, but they come with a lot of other code,
// which small helpers like launchapp don't want.)

/// What happened when a process was run by runWithTimeout()
struct TimedProcessResult {
    /// The process's exit status, or if it was ended by a signal, the number of the signal
    var status: Int32
    /// True if the process was ended by a signal, which is what happens when we stop it
    var endedBySignal: Bool
    /// True if it ran longer than the timeout, and we stopped it
    var timedOut: Bool
    /// What the process wrote to stderr, as much as we got of it
    var errorOutput: String
    /// The process's id, for checking that it's really gone
    var pid: Int32
}

/// Runs a process, waits up to `timeout` seconds for it to finish, and stops it if it doesn't:
/// first politely (SIGTERM), then, if it hasn't gone after `terminationGrace` seconds, with SIGKILL.
/// Its stdout is left alone; its stderr is collected as it's written, so a process that writes a lot
/// of it can't block, and what it wrote before it was stopped is still returned.
/// Throws if the process can't be started.
func runWithTimeout(
    _ executable: String,
    arguments: [String] = [],
    timeout: TimeInterval,
    terminationGrace: TimeInterval = 5
) throws -> TimedProcessResult {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments

    // read stderr as it arrives, not after the process exits
    let errorPipe = Pipe()
    task.standardError = errorPipe
    let lock = NSLock()
    var errorData = Data()
    let sawEndOfErrors = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    try task.run()

    // We wait on semaphores below, so whatever signals them should run at our own quality of service:
    // the handlers Foundation runs for pipes and process termination run at the default one, and a
    // higher priority thread waiting on those gets flagged as a priority inversion.
    let qos = Thread.current.qualityOfService
    let errorReader = Thread {
        let handle = errorPipe.fileHandleForReading
        while true {
            let data = handle.availableData
            if data.isEmpty {
                break
            } // end of file
            lock.lock()
            errorData.append(data)
            lock.unlock()
        }
        sawEndOfErrors.signal()
    }
    errorReader.qualityOfService = qos
    errorReader.start()
    let exitWatcher = Thread {
        task.waitUntilExit()
        exited.signal()
    }
    exitWatcher.qualityOfService = qos
    exitWatcher.start()

    var timedOut = false
    if exited.wait(timeout: .now() + timeout) == .timedOut {
        timedOut = true
        task.terminate()
        if exited.wait(timeout: .now() + terminationGrace) == .timedOut {
            // it ignored the polite request
            kill(task.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + terminationGrace)
        }
    }
    // Give the reader a moment to take the last of the output. If something the process started
    // still has stderr open we don't wait for it: we'd be waiting for that, not for the process.
    _ = sawEndOfErrors.wait(timeout: .now() + 2)
    lock.lock()
    let errorOutput = String(decoding: errorData, as: UTF8.self)
    lock.unlock()

    // (terminationStatus can't be asked for while the process is still running)
    let stillRunning = task.isRunning
    return TimedProcessResult(
        status: stillRunning ? -1 : task.terminationStatus,
        endedBySignal: !stillRunning && task.terminationReason == .uncaughtSignal,
        timedOut: timedOut,
        errorOutput: errorOutput,
        pid: task.processIdentifier
    )
}
