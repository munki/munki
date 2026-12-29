//
//  cliutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/24/25.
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

import Testing

struct runCLITests {
    /// Basic tests for runCLI functionality
    @Test func outputIsExpected() {
        let expectedOutput = "Hello, world"
        let results = runCLI("/bin/echo", arguments: [expectedOutput])
        #expect(results.exitcode == 0)
        #expect(results.output == expectedOutput)
    }

    @Test func returnsErrorForNonExistentTool() {
        let results = runCLI("/bin/_does_not_exist")
        #expect(results.exitcode != 0)
    }

    @Test func returnsErrorWhenExpected() {
        let results = runCLI("/usr/bin/false")
        #expect(results.exitcode == 1)
    }
}

struct runCliAsyncTests {
    /// Basic tests for runCliAsync functionality
    @Test func outputIsExpected() async {
        let expectedOutput = "Hello, world"
        let results = await runCliAsync("/bin/echo", arguments: [expectedOutput])
        #expect(results.exitcode == 0)
        #expect(results.output == expectedOutput)
    }

    @Test func returnsErrorForNonExistentTool() async {
        let results = await runCliAsync("/bin/_does_not_exist")
        #expect(results.exitcode != 0)
    }

    @Test func returnsErrorWhenExpected() async {
        let results = await runCliAsync("/usr/bin/false")
        #expect(results.exitcode == 1)
    }

    @Test func throwsExceptionForTimeout() async throws {
        // (the process runs much longer than the timeout. When many tests are running, our checks on
        // the process can be seconds late, and a process that was about to end anyway would be
        // seen to finish, not to time out)
        await #expect(throws: ProcessError.self) {
            _ = try await runCliAsync("/bin/sleep", arguments: ["30"], timeout: 1)
        }
    }

    @Test func doesNotThrowExceptionForTimeout() async throws {
        _ = try await runCliAsync("/bin/sleep", arguments: ["1"], timeout: 2)
    }
}

struct checkOutputTests {
    /// Basic tests for checkOutput functionality
    @Test func outputIsExpected() throws {
        let expectedOutput = "Hello, world"
        let toolOutput = try checkOutput("/bin/echo", arguments: [expectedOutput])
        #expect(toolOutput == expectedOutput)
    }

    @Test func throwsExceptionForNonExistentTool() throws {
        #expect(throws: ProcessError.self) {
            try checkOutput("/bin/_does_not_exist")
        }
    }

    @Test func throwsExceptionForToolError() throws {
        #expect(throws: ProcessError.self) {
            try checkOutput("/usr/bin/false")
        }
    }
}

/// These check that we never return before everything the process wrote has been read.
/// A process that has exited can still have output waiting in its pipes.
struct outputCompletenessTests {
    /// writes 600,000 bytes to stdout and 400,000 to stderr, then exits immediately
    let bigOutputScript = "head -c 600000 /dev/zero | tr '\\0' 'o'; head -c 400000 /dev/zero | tr '\\0' 'e' >&2"
    /// exits right away, but leaves a background process holding stdout and stderr open for 20 seconds
    /// (much longer than we're willing to wait for them to close, even if our checks run late
    /// because many tests are running)
    let lingeringChildScript = "echo first; (sleep 20; echo late) & echo second"

    /// exits right away, but a background process writes more output 0.4 seconds later,
    /// which is within the time we're willing to wait for the pipes to close
    let lateWriterScript = "echo first; (sleep 0.4; echo late) & echo second"

    @Test func runCLIWaitsForOutputWrittenAfterTheProcessExits() {
        let results = runCLI("/bin/sh", arguments: ["-c", lateWriterScript])
        #expect(results.output.contains("first"))
        #expect(results.output.contains("second"))
        #expect(results.output.contains("late"))
        #expect(results.outputComplete)
    }

    @Test func runCliAsyncWaitsForOutputWrittenAfterTheProcessExits() async {
        let results = await runCliAsync("/bin/sh", arguments: ["-c", lateWriterScript])
        #expect(results.output.contains("late"))
        #expect(results.outputComplete)
    }

    @Test func runCliAsyncWithTimeoutWaitsForOutputWrittenAfterTheProcessExits() async throws {
        let results = try await runCliAsync("/bin/sh", arguments: ["-c", lateWriterScript], timeout: 30)
        #expect(results.output.contains("late"))
        #expect(results.outputComplete)
    }

    @Test func resultsAreCompleteByDefault() {
        #expect(CLIResults().outputComplete)
    }

    @Test func runCLIKeepsAllOfLargeOutputOnBothStreams() {
        for _ in 0 ..< 40 {
            let results = runCLI("/bin/sh", arguments: ["-c", bigOutputScript])
            #expect(results.output.utf8.count == 600_000)
            #expect(results.error.utf8.count == 400_000)
            #expect(results.outputComplete)
            #expect(results.exitcode == 0)
        }
    }

    @Test func runCliAsyncKeepsAllOfLargeOutputOnBothStreams() async {
        for _ in 0 ..< 40 {
            let results = await runCliAsync("/bin/sh", arguments: ["-c", bigOutputScript])
            #expect(results.output.utf8.count == 600_000)
            #expect(results.error.utf8.count == 400_000)
            #expect(results.outputComplete)
            #expect(results.exitcode == 0)
        }
    }

    @Test func runCliAsyncWithTimeoutKeepsAllOfLargeOutputOnBothStreams() async throws {
        for _ in 0 ..< 40 {
            let results = try await runCliAsync("/bin/sh", arguments: ["-c", bigOutputScript], timeout: 30)
            #expect(results.output.utf8.count == 600_000)
            #expect(results.error.utf8.count == 400_000)
            #expect(results.outputComplete)
        }
    }

    @Test func runCLIFlagsOutputAsIncompleteWhenABackgroundProcessKeepsThePipesOpen() {
        let results = runCLI("/bin/sh", arguments: ["-c", lingeringChildScript])
        #expect(results.exitcode == 0)
        #expect(results.output.contains("first"))
        #expect(results.output.contains("second"))
        #expect(!results.output.contains("late"))
        #expect(!results.outputComplete)
    }

    @Test func runCliAsyncFlagsOutputAsIncompleteWhenABackgroundProcessKeepsThePipesOpen() async {
        let results = await runCliAsync("/bin/sh", arguments: ["-c", lingeringChildScript])
        #expect(results.exitcode == 0)
        #expect(results.output.contains("first"))
        #expect(!results.output.contains("late"))
        #expect(!results.outputComplete)
    }

    @Test func runCliAsyncWithTimeoutFlagsOutputAsIncompleteWhenABackgroundProcessKeepsThePipesOpen() async throws {
        let results = try await runCliAsync("/bin/sh", arguments: ["-c", lingeringChildScript], timeout: 30)
        #expect(results.exitcode == 0)
        #expect(!results.outputComplete)
    }

    @Test func ordinaryCommandsAreFlaggedComplete() async {
        #expect(runCLI("/bin/echo", arguments: ["hello"]).outputComplete)
        #expect(await runCliAsync("/bin/echo", arguments: ["hello"]).outputComplete)
    }
}
