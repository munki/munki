//
//  runwithtimeoutTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/22/26.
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

/// true if a process with this id exists (a process that has exited and been collected doesn't)
private func processExists(_ pid: Int32) -> Bool {
    return kill(pid, 0) == 0
}

/// Runs a shell script and returns the result and how long it took
private func runScript(
    _ script: String, timeout: TimeInterval, terminationGrace: TimeInterval = 5
) throws -> (result: TimedProcessResult, seconds: TimeInterval) {
    let start = Date()
    let result = try runWithTimeout("/bin/sh", arguments: ["-c", script], timeout: timeout, terminationGrace: terminationGrace)
    return (result, Date().timeIntervalSince(start))
}

struct runWithTimeoutTests {
    // MARK: processes that finish

    @Test func aProcessThatSucceedsHasStatusZero() throws {
        let (result, _) = try runScript("exit 0", timeout: 30)
        #expect(result.status == 0)
        #expect(!result.timedOut)
        #expect(!result.endedBySignal)
        #expect(result.errorOutput.isEmpty)
    }

    @Test func theExitStatusIsReturned() throws {
        let (result, _) = try runScript("exit 7", timeout: 30)
        #expect(result.status == 7)
        #expect(!result.timedOut)
    }

    @Test func whatTheProcessWritesToStderrIsReturned() throws {
        let (result, _) = try runScript("echo oops >&2; exit 3", timeout: 30)
        #expect(result.errorOutput == "oops\n")
        #expect(result.status == 3)
    }

    @Test func stdoutIsNotCaptured() throws {
        let (result, _) = try runScript("echo to-stdout; echo to-stderr >&2", timeout: 30)
        #expect(result.errorOutput == "to-stderr\n")
    }

    @Test func aLotOfStderrDoesNotBlockTheProcess() throws {
        // far more than a pipe holds, so a process whose stderr isn't being read would hang
        let (result, seconds) = try runScript("head -c 300000 /dev/zero | tr '\\0' x >&2", timeout: 30)
        #expect(result.errorOutput.utf8.count == 300_000)
        #expect(!result.timedOut)
        #expect(seconds < 20)
    }

    @Test func argumentsArePassedWithoutTheShellInterpretingThem() throws {
        let result = try runWithTimeout(
            "/bin/sh", arguments: ["-c", "printf %s \"$1\" >&2", "sh", "two words; $HOME *"], timeout: 30
        )
        #expect(result.errorOutput == "two words; $HOME *")
    }

    @Test func aProcessThatFinishesWithinTheTimeoutIsNotTimedOut() throws {
        let (result, seconds) = try runScript("sleep 0.5; exit 0", timeout: 20)
        #expect(!result.timedOut)
        #expect(result.status == 0)
        #expect(seconds < 10)
    }

    // MARK: processes that don't

    @Test func aProcessThatRunsTooLongIsStopped() throws {
        let (result, seconds) = try runScript("exec sleep 60", timeout: 1)
        #expect(result.timedOut)
        #expect(result.endedBySignal)
        #expect(seconds < 20)
        #expect(!processExists(result.pid))
    }

    /// The first thing we do is ask it to stop (SIGTERM), so it can finish what it's doing.
    /// This one does, and says so with its own exit status, which a SIGKILL would not have allowed.
    @Test func aProcessIsAskedToStopBeforeItIsKilled() throws {
        let (result, seconds) = try runScript("trap 'exit 42' TERM; while :; do sleep 1; done", timeout: 1)
        #expect(result.timedOut)
        #expect(result.status == 42)
        #expect(!result.endedBySignal)
        #expect(seconds < 10)
    }

    @Test func aProcessThatIgnoresTheRequestToStopIsKilled() throws {
        // SIGTERM is ignored, so only SIGKILL ends this
        let (result, seconds) = try runScript(
            "trap '' TERM; while :; do sleep 1; done", timeout: 1, terminationGrace: 1
        )
        #expect(result.timedOut)
        #expect(result.endedBySignal)
        #expect(result.status == SIGKILL)
        #expect(seconds < 20)
        #expect(!processExists(result.pid))
    }

    @Test func whatAStoppedProcessWroteBeforeItWasStoppedIsStillReturned() throws {
        let (result, _) = try runScript("echo before the hang >&2; exec sleep 60", timeout: 1)
        #expect(result.timedOut)
        #expect(result.errorOutput == "before the hang\n")
    }

    @Test func aProcessThatEndsItselfWithASignalIsNotATimeout() throws {
        let (result, _) = try runScript("kill -TERM $$", timeout: 30)
        #expect(result.endedBySignal)
        #expect(result.status == SIGTERM)
        #expect(!result.timedOut)
    }

    // MARK: other problems

    @Test func aProgramThatDoesNotExistThrows() {
        #expect(throws: (any Error).self) {
            _ = try runWithTimeout("/nonexistent/program", timeout: 5)
        }
    }

    /// `open` and many programs start other processes, which can keep the stderr pipe open
    /// after the one we ran has finished. We must not wait for them.
    @Test func aProcessLeftRunningThatHoldsStderrOpenDoesNotKeepUsWaiting() throws {
        let (result, seconds) = try runScript("(sleep 8) & echo started >&2; exit 0", timeout: 30)
        #expect(result.status == 0)
        #expect(!result.timedOut)
        #expect(result.errorOutput == "started\n")
        // we waited a couple of seconds for the end of the output, but not the eight for the sleep
        #expect(seconds < 6)
    }

    @Test func theProcessIdIsReported() throws {
        let (result, _) = try runScript("exit 0", timeout: 30)
        #expect(result.pid > 0)
        #expect(result.pid != getpid())
    }
}
