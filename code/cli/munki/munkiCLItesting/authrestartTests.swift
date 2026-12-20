//
//  authrestartTests.swift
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

/// Records which of the (fake) checks were run
private final class CheckLog {
    var calls = [String]()
}

struct reasonToRefuseStoringPasswordTests {
    /// Runs the function with all checks passing except the ones overridden
    private func reason(
        username: String,
        enabled: Bool = true,
        fileVaultActive: Bool = true,
        supported: Bool = true,
        isFileVaultUser: Bool = true,
        log: CheckLog = CheckLog()
    ) -> String? {
        return reasonToRefuseStoringPassword(
            username: username,
            performAuthRestarts: enabled,
            isFileVaultActive: { log.calls.append("active"); return fileVaultActive },
            supportsAuthRestart: { log.calls.append("supported"); return supported },
            isFileVaultUser: { _ in log.calls.append("user"); return isFileVaultUser }
        )
    }

    @Test func storingIsAllowedWhenEverythingChecksOut() {
        #expect(reason(username: "jsmith") == nil)
    }

    @Test func storingIsRefusedWhenAuthRestartsAreNotEnabled() {
        #expect(reason(username: "jsmith", enabled: false) != nil)
    }

    @Test func storingIsRefusedWhenFileVaultIsNotActive() {
        #expect(reason(username: "jsmith", fileVaultActive: false) != nil)
    }

    @Test func storingIsRefusedWhenTheHardwareDoesNotSupportAuthRestart() {
        #expect(reason(username: "jsmith", supported: false) != nil)
    }

    @Test func storingIsRefusedForAUserWhoCannotUnlockTheVolume() {
        let message = reason(username: "jsmith", isFileVaultUser: false)
        #expect(message?.contains("jsmith") == true)
    }

    /// A request with no username used to skip every check
    @Test func leavingOutTheUsernameDoesNotSkipTheEnabledCheck() {
        #expect(reason(username: "", enabled: false) != nil)
    }

    @Test func leavingOutTheUsernameDoesNotSkipTheFileVaultCheck() {
        #expect(reason(username: "", fileVaultActive: false) != nil)
    }

    @Test func leavingOutTheUsernameDoesNotSkipTheHardwareCheck() {
        #expect(reason(username: "", supported: false) != nil)
    }

    @Test func storingWithoutAUsernameIsAllowedWhenTheOtherChecksPass() {
        let log = CheckLog()
        #expect(reason(username: "", log: log) == nil)
        // there's no user to look up
        #expect(!log.calls.contains("user"))
    }

    @Test func nothingIsCheckedOnceAuthRestartsAreKnownToBeDisabled() {
        let log = CheckLog()
        #expect(reason(username: "jsmith", enabled: false, log: log) != nil)
        #expect(log.calls.isEmpty)
    }

    @Test func theUserIsOnlyLookedUpAfterTheMachineChecksPass() {
        let log = CheckLog()
        #expect(reason(username: "jsmith", fileVaultActive: false, log: log) != nil)
        #expect(log.calls == ["active"])
    }

    @Test func refusalsSayWhy() {
        #expect(reason(username: "x", enabled: false)?.isEmpty == false)
        #expect(reason(username: "x", fileVaultActive: false)?.contains("FileVault") == true)
        #expect(reason(username: "x", supported: false)?.contains("support") == true)
    }
}

struct describeUnusableRequestTests {
    /// A distinctive password. None of its 4-character pieces appear in ordinary plist text.
    let secret = "Zq7vKm9RwXt4Hc2"

    func request(secret: String? = nil, binary: Bool = false) throws -> Data {
        let dict: PlistDict = ["task": "store_password", "username": "jsmith", "password": secret ?? self.secret]
        return try PropertyListSerialization.data(
            fromPropertyList: dict, format: binary ? .binary : .xml, options: 0
        )
    }

    /// true if the description shows any 4-character piece of the secret, or the username
    func leaks(_ description: String, secret: String? = nil) -> Bool {
        let secret = secret ?? self.secret
        let pieces = (0 ... (secret.count - 4)).map { start -> String in
            let from = secret.index(secret.startIndex, offsetBy: start)
            return String(secret[from ..< secret.index(from, offsetBy: 4)])
        }
        return pieces.contains { description.contains($0) } || description.contains("jsmith")
    }

    // MARK: nothing from the request is ever logged

    @Test func noTruncationOfAnXMLRequestRevealsThePassword() throws {
        let data = try request()
        for length in 0 ... data.count {
            let description = describeUnusableRequest(data.prefix(length))
            #expect(!leaks(description), "leaked at \(length) bytes: \(description)")
        }
    }

    @Test func noTruncationOfABinaryRequestRevealsThePassword() throws {
        let data = try request(binary: true)
        for length in 0 ... data.count {
            let description = describeUnusableRequest(data.prefix(length))
            #expect(!leaks(description), "leaked at \(length) bytes: \(description)")
        }
    }

    @Test func aCompleteRequestDoesNotRevealThePasswordEither() throws {
        #expect(try !leaks(describeUnusableRequest(request())))
        #expect(try !leaks(describeUnusableRequest(request(binary: true))))
    }

    @Test func aPlistThatIsNotADictionaryDoesNotRevealThePassword() throws {
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PropertyListSerialization.data(
                fromPropertyList: ["task", "store_password", secret], format: format, options: 0
            )
            let description = describeUnusableRequest(data)
            #expect(!leaks(description))
            #expect(description.contains("not a dictionary"))
        }
    }

    @Test func nonPlistTextContainingThePasswordDoesNotRevealIt() {
        let json = Data(#"{"task": "store_password", "password": "\#(secret)"}"#.utf8)
        let description = describeUnusableRequest(json)
        #expect(!leaks(description))
        #expect(description.contains("not a plist"))
    }

    @Test func passwordsContainingXMLAndKeyTagsDoNotSmuggleTextIntoTheKeyList() throws {
        let tricky = "Zq7v</key><key>LEAKEDKEY</key><string>Km9RwXt4"
        let description = try describeUnusableRequest(request(secret: tricky).prefix(300))
        #expect(!description.contains("LEAKEDKEY"))
        #expect(!leaks(description, secret: "Zq7vKm9RwXt4"))
    }

    @Test func aTaskValueThatIsNotASimpleIdentifierIsNotShown() throws {
        let dict: PlistDict = ["task": "store password; \(secret)"]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        let description = describeUnusableRequest(data)
        #expect(!description.contains("task:"))
        #expect(!leaks(description))
    }

    @Test func theParsersErrorMessageIsNotCopiedIntoTheDescription() {
        // Foundation's message for this names the character it didn't expect
        let description = describeUnusableRequest(Data("<?xml version=\"1.0\"?><plist><dict>Q#Zq7v".utf8))
        #expect(!description.contains("Q#Zq7v"))
        #expect(!description.contains("Unexpected"))
        #expect(!description.contains("NSDebugDescription"))
        #expect(description.contains("parser error"))
    }

    // MARK: it still tells you what you need to know

    @Test func emptyDataIsJustASize() {
        #expect(describeUnusableRequest(Data()) == "0 bytes")
    }

    @Test func sayHowManyBytes() throws {
        let data = try request()
        #expect(describeUnusableRequest(data).hasPrefix("\(data.count) bytes;"))
    }

    @Test func aCutOffXMLRequestIsRecognizedAsCutOff() throws {
        let data = try request()
        let description = describeUnusableRequest(data.prefix(data.count / 2))
        #expect(description.contains("XML plist"))
        #expect(description.contains("cut off"))
        #expect(description.contains("parser error"))
    }

    @Test func aWholeXMLRequestIsRecognizedAsEndingProperly() throws {
        let description = try describeUnusableRequest(request())
        #expect(description.contains("ends with </plist>"))
        #expect(!description.contains("cut off"))
    }

    @Test func keysAndTaskAreShownOnceTheyHaveArrived() throws {
        let data = try request()
        let text = String(decoding: data, as: UTF8.self)
        // cut just after the task value; keys are sorted, so password comes first
        let end = try text.range(of: "</string>", range: #require(text.range(of: "store_password")?.upperBound) ..< text.endIndex)!.upperBound
        let description = describeUnusableRequest(Data(text[..<end].utf8))
        #expect(description.contains("keys seen: password, task"))
        #expect(description.contains("task: store_password"))
        #expect(!leaks(description))
    }

    @Test func aRequestCutOffInsideThePasswordShowsThePasswordKeyButNotTheTask() throws {
        let data = try request()
        let text = String(decoding: data, as: UTF8.self)
        let start = try #require(text.range(of: secret)?.lowerBound)
        let cut = text.index(start, offsetBy: 5)
        let description = describeUnusableRequest(Data(text[..<cut].utf8))
        #expect(description.contains("keys seen: password"))
        #expect(!description.contains("task:"))
        #expect(!leaks(description))
    }

    @Test func aBinaryPlistIsRecognized() throws {
        let description = try describeUnusableRequest(request(binary: true).prefix(20))
        #expect(description.contains("binary plist"))
        #expect(!description.contains("keys seen"))
    }

    @Test func dataThatIsNotUTF8IsRecognized() {
        let description = describeUnusableRequest(Data([0xFF, 0xFE, 0xFD, 0x80, 0x81]))
        #expect(description.contains("not valid UTF-8"))
    }

    @Test func aPlistThatIsNotADictionaryIsRecognized() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: [1, 2, 3], format: .xml, options: 0)
        let description = describeUnusableRequest(data)
        #expect(description.contains("it's an array, not a dictionary"))
        #expect(!description.contains("Optional"))
    }

    @Test func otherKindsOfPlistAreNamed() throws {
        let string = try PropertyListSerialization.data(fromPropertyList: "hello", format: .xml, options: 0)
        #expect(describeUnusableRequest(string).contains("it's a string, not a dictionary"))
        let number = try PropertyListSerialization.data(fromPropertyList: 42, format: .xml, options: 0)
        #expect(describeUnusableRequest(number).contains("it's a number, not a dictionary"))
    }

    @Test func aValidDictionaryIsDescribedAsOne() throws {
        #expect(try describeUnusableRequest(request()).contains("parses as a plist dictionary"))
    }

    @Test func onlyTheFirstTwentyKeysAreListed() throws {
        var dict = PlistDict()
        for index in 0 ..< 30 {
            dict["key\(String(format: "%02d", index))"] = "v"
        }
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        let description = describeUnusableRequest(data)
        #expect(description.contains("key19"))
        #expect(!description.contains("key20"))
    }
}

struct authRestartRequestErrorTests {
    // MARK: valid requests

    @Test func tasksThatNeedNoFieldsAreValidAlone() {
        for task in ["restart", "verify_can_attempt_auth_restart", "verify_recovery_key_present", "verify_filevault"] {
            #expect(authRestartRequestError(["task": task]) == nil, "task \(task)")
        }
    }

    @Test func everyKnownTaskIsListed() {
        #expect(AUTHRESTART_TASKS.count == 7)
        #expect(AUTHRESTART_TASKS.contains("store_password"))
        #expect(AUTHRESTART_TASKS.contains("delayed_authrestart"))
    }

    @Test func extraFieldsAreIgnored() {
        #expect(authRestartRequestError(["task": "restart", "whatever": 5]) == nil)
    }

    // MARK: task

    @Test func aMissingTaskIsAnError() {
        #expect(authRestartRequestError([:]) != nil)
    }

    @Test func anEmptyTaskIsAnError() {
        #expect(authRestartRequestError(["task": ""]) != nil)
    }

    @Test func aTaskThatIsNotAStringIsAnError() {
        #expect(authRestartRequestError(["task": 5]) != nil)
        #expect(authRestartRequestError(["task": ["restart"]]) != nil)
    }

    @Test func anUnknownTaskIsAnErrorThatNamesIt() {
        #expect(authRestartRequestError(["task": "format_disk"]) == "Unknown task: format_disk")
    }

    @Test func anUnknownTaskThatDoesNotLookLikeAnIdentifierIsNotRepeated() {
        let tasks = [
            String(repeating: "x", count: 500),
            "has spaces",
            "line\nbreak",
            "FORGED\nLOG LINE",
            "punctuation!",
            "ünïcode",
        ]
        for task in tasks {
            #expect(authRestartRequestError(["task": task]) == "Unknown task", "task \(task.debugDescription)")
        }
    }

    // MARK: store_password

    @Test func storePasswordNeedsAPassword() {
        #expect(authRestartRequestError(["task": "store_password"]) == "Missing 'password'")
    }

    @Test func storePasswordWithAPasswordAndNoUsernameIsValid() {
        #expect(authRestartRequestError(["task": "store_password", "password": "secret"]) == nil)
    }

    @Test func storePasswordWithAPasswordAndUsernameIsValid() {
        #expect(authRestartRequestError(["task": "store_password", "password": "secret", "username": "jsmith"]) == nil)
    }

    @Test func storePasswordAcceptsAnEmptyPasswordAsItAlwaysHas() {
        #expect(authRestartRequestError(["task": "store_password", "password": ""]) == nil)
    }

    @Test func storePasswordRejectsAPasswordThatIsNotAString() {
        #expect(authRestartRequestError(["task": "store_password", "password": 12345]) == "'password' must be a string")
    }

    /// a username of the wrong type used to be treated as no username at all
    @Test func storePasswordRejectsAUsernameThatIsNotAString() {
        let request: PlistDict = ["task": "store_password", "password": "secret", "username": 42]
        #expect(authRestartRequestError(request) == "'username' must be a string")
    }

    @Test func storePasswordRejectsAnOverlongUsername() {
        let request: PlistDict = [
            "task": "store_password", "password": "secret",
            "username": String(repeating: "u", count: AUTHRESTART_MAX_USERNAME_LENGTH + 1),
        ]
        #expect(authRestartRequestError(request) == "'username' is too long")
    }

    @Test func storePasswordRejectsAnOverlongPassword() {
        let request: PlistDict = [
            "task": "store_password",
            "password": String(repeating: "p", count: AUTHRESTART_MAX_PASSWORD_LENGTH + 1),
        ]
        #expect(authRestartRequestError(request) == "'password' is too long")
    }

    @Test func fieldsExactlyAtTheLimitAreAccepted() {
        let request: PlistDict = [
            "task": "store_password",
            "password": String(repeating: "p", count: AUTHRESTART_MAX_PASSWORD_LENGTH),
            "username": String(repeating: "u", count: AUTHRESTART_MAX_USERNAME_LENGTH),
        ]
        #expect(authRestartRequestError(request) == nil)
    }

    @Test func limitsCountBytesNotCharacters() {
        // 300 emoji is 300 characters but 1200 bytes
        let request: PlistDict = ["task": "store_password", "password": String(repeating: "😀", count: 300)]
        #expect(authRestartRequestError(request) == "'password' is too long")
    }

    @Test func errorMessagesNeverRepeatThePassword() {
        let secret = "Zq7vKm9RwXt4Hc2"
        let requests: [PlistDict] = [
            ["task": "store_password", "password": secret, "username": 42],
            ["task": "store_password", "password": secret + String(repeating: "x", count: 2000)],
            ["task": "store_password", "password": secret, "username": String(repeating: "u", count: 300)],
            ["task": "has a password: \(secret)"],
        ]
        for request in requests {
            let message = authRestartRequestError(request) ?? ""
            #expect(!message.isEmpty)
            #expect(!message.contains("Zq7v"))
            #expect(!message.contains("Hc2"))
        }
    }

    // MARK: verify_user

    @Test func verifyUserNeedsAUsername() {
        #expect(authRestartRequestError(["task": "verify_user"]) == "Missing 'username'")
    }

    @Test func verifyUserRejectsAnEmptyUsername() {
        #expect(authRestartRequestError(["task": "verify_user", "username": ""]) == "Empty 'username'")
    }

    @Test func verifyUserRejectsAUsernameThatIsNotAString() {
        #expect(authRestartRequestError(["task": "verify_user", "username": 5]) == "'username' must be a string")
    }

    @Test func verifyUserWithAUsernameIsValid() {
        #expect(authRestartRequestError(["task": "verify_user", "username": "jsmith"]) == nil)
    }

    // MARK: delayed_authrestart

    @Test func delayedAuthRestartWithNoDelayIsValid() {
        #expect(authRestartRequestError(["task": "delayed_authrestart"]) == nil)
    }

    @Test func delayedAuthRestartAcceptsMinusOneAndPositiveDelays() {
        #expect(authRestartRequestError(["task": "delayed_authrestart", "delayminutes": -1]) == nil)
        #expect(authRestartRequestError(["task": "delayed_authrestart", "delayminutes": 30]) == nil)
    }

    /// a delay of the wrong type used to turn into -1, which means wait indefinitely
    @Test func delayedAuthRestartRejectsADelayThatIsNotAnInteger() {
        #expect(authRestartRequestError(["task": "delayed_authrestart", "delayminutes": "30"]) == "'delayminutes' must be an integer")
    }

    @Test func delayedAuthRestartRejectsADelayBelowMinusOne() {
        #expect(authRestartRequestError(["task": "delayed_authrestart", "delayminutes": -2]) == "'delayminutes' must be -1 or more")
    }

    @Test func otherTasksDoNotCareAboutDelayminutes() {
        #expect(authRestartRequestError(["task": "restart", "delayminutes": "soon"]) == nil)
    }
}
