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

    // A request with no username used to skip every check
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
