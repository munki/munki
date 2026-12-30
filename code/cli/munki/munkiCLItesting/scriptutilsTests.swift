//
//  scriptutilsTests.swift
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

private let SCRIPT_TEXT = """
#!/bin/sh
/bin/echo "Hello, world!"
"""

private let ERROR_SCRIPT_TEXT = """
#!/bin/sh
exit 1
"""

private let SLEEP_SCRIPT_TEXT = """
#!/bin/sh
sleep 5
"""

/// runs much longer than any timeout we test with, so that when many tests are running and our checks
/// on the script run late, it is still running when we get to check
private let LONG_SLEEP_SCRIPT_TEXT = """
#!/bin/sh
sleep 30
"""

private let PKGINFO: PlistDict = [
    "postinstall_script": """
    #!/bin/sh
    /bin/echo "Hello, world!"
    """,
    "version_script": """
    #!/bin/sh
    /bin/echo "1.0"
    """,
]

struct createExecutableFileTests {
    @Test func returnsTrue() throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: SCRIPT_TEXT
        )
        #expect(success)
    }
}

struct runScriptTests {
    @Test func returnsZero() async throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: SCRIPT_TEXT
        )
        try #require(success, "Expected to create a file at \(filePath)")
        let exitCode = await runScript(filePath, itemName: "Foo", scriptName: "Bar")
        #expect(exitCode == 0)
    }

    @Test func returnsNonZero() async throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: ERROR_SCRIPT_TEXT
        )
        try #require(success, "Expected to create a file at \(filePath)")
        let exitCode = await runScript(
            filePath, itemName: "Foo", scriptName: "error_script"
        )
        #expect(exitCode != 0)
    }
}

struct runScriptAndReturnResultsTests {
    @Test func returnsExpected() async throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: SCRIPT_TEXT
        )
        try #require(success, "Expected to create a file at \(filePath)")
        let results = await runScriptAndReturnResults(
            filePath, itemName: "Foo", scriptName: "Bar"
        )
        #expect(results.exitcode == 0)
        #expect(results.output == "Hello, world!")
    }

    @Test func timesOut() async throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: LONG_SLEEP_SCRIPT_TEXT
        )
        try #require(success, "Expected to create a file at \(filePath)")
        let results = await runScriptAndReturnResults(
            filePath, itemName: "Foo", scriptName: "Bar", timeout: 2
        )
        #expect(results.timedOut == true)
        #expect(results.exitcode != 0)
    }

    @Test func doesntTimeOut() async throws {
        let filePath = try #require(tempFile(), "Can't get a temp file path")
        let success = createExecutableFile(
            atPath: filePath, withStringContents: SLEEP_SCRIPT_TEXT
        )
        try #require(success, "Expected to create a file at \(filePath)")
        let results = await runScriptAndReturnResults(
            filePath, itemName: "Foo", scriptName: "Bar", timeout: 60
        )
        #expect(results.timedOut == false)
        #expect(results.exitcode == 0)
    }
}

struct runEmbeddedScriptTests {
    @Test func returnsZero() async {
        let exitCode = await runEmbeddedScript(
            name: "postinstall_script", pkginfo: PKGINFO
        )
        #expect(exitCode == 0)
    }
}

struct runEmbeddedScriptAndReturnResultsTests {
    @Test func returnsExpected() async {
        let results = await runEmbeddedScriptAndReturnResults(
            name: "version_script", pkginfo: PKGINFO
        )
        #expect(results.exitcode == 0)
        #expect(results.output == "1.0")
    }

    @Test func aScriptThatCantRunIsAnError() async {
        let results = await runEmbeddedScriptAndReturnResults(
            name: "version_script", pkginfo: ["name": "Foo", "version_script": "/bin/echo 1.0\n"], suppressError: true
        )
        #expect(results.exitcode == -1)
        #expect(results.output.isEmpty)
        #expect(results.error == "Invalid version_script for Foo: it does not start with #!, so it will not run.")
    }

    @Test func aWindowsLineEndingAfterAnInterpreterArgumentStillRuns() async {
        let results = await runEmbeddedScriptAndReturnResults(
            name: "version_script", pkginfo: ["name": "Foo", "version_script": "#!/bin/zsh -f\r\n/bin/echo 1.0\n"]
        )
        #expect(results.exitcode == 0)
        #expect(results.output == "1.0")
    }
}

struct scriptProblemTests {
    @Test func aScriptHasToStartWithAShebang() {
        for script in ["", "echo hi\n", "#/bin/sh\n", "\n#!/bin/sh\n", " #!/bin/sh\n"] {
            #expect(scriptProblem(script)?.contains("does not start with #!") == true, "\(script.debugDescription)")
        }
    }

    @Test func aWindowsLineEndingCantBePartOfTheInterpretersPath() {
        for script in ["#!/bin/sh\r\necho hi\r\n", "#! /bin/sh\r\necho hi\r\n", "#!/bin/sh\r"] {
            #expect(scriptProblem(script)?.contains("Windows line ending") == true, "\(script.debugDescription)")
        }
    }

    @Test func aWindowsLineEndingInAnArgumentIsOnlyAProblemIfStrict() {
        for script in ["#!/usr/bin/env python3\r\n", "#!/bin/sh -e\r\n", "#!/bin/bash \r\n", "#!/usr/bin/perl -w\r\nexit 0;\r\n"] {
            #expect(scriptProblem(script) == nil, "\(script.debugDescription)")
            #expect(scriptProblem(script, strict: true)?.contains("might not run") == true, "\(script.debugDescription)")
        }
    }

    @Test func otherScriptsAreFine() {
        for script in ["#!/bin/sh\nexit 0\n", "#!/opt/custom/python", "#! /bin/zsh -f\n", "#!/bin/sh\nprintf 'a\r\n'\n"] {
            #expect(scriptProblem(script, strict: true) == nil, "\(script.debugDescription)")
        }
    }
}

struct runExternalScriptTests {
    @Test(arguments: ["#!/no/such/interpreter\n", "exit 0\n"])
    func scriptThatCannotBeLaunchedThrowsWithReason(text: String) async throws {
        let path = NSTemporaryDirectory() + "external-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(createExecutableFile(atPath: path, withStringContents: text, posixPermissions: 0o700))
        do {
            let result = try await runExternalScript(path, allowInsecure: true)
            Issue.record("expected an error, got exit code \(result.exitcode)")
        } catch let ProcessError.error(description) {
            #expect(description.hasPrefix("ERROR running \(path): "))
        }
    }

    @Test func nonZeroExitCodeIsReturned() async throws {
        let path = NSTemporaryDirectory() + "external-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(createExecutableFile(atPath: path, withStringContents: ERROR_SCRIPT_TEXT, posixPermissions: 0o700))
        let result = try await runExternalScript(path, allowInsecure: true)
        #expect(result.exitcode == 1)
    }
}
