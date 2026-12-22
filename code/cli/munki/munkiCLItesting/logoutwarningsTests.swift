//
//  logoutwarningsTests.swift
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

struct logoutWarningTests {
    @Test func aWarningIsDueAtItsMinute() {
        for threshold in NOTIFICATION_MINS {
            #expect(logoutWarningDue(minutesUntilLogout: threshold, sent: []) == threshold)
        }
    }

    @Test func aWarningIsStillDueOneMinuteLate() {
        for threshold in NOTIFICATION_MINS {
            #expect(logoutWarningDue(minutesUntilLogout: threshold - 1, sent: []) == threshold)
        }
    }

    @Test func noWarningIsDueBetweenWarnings() {
        #expect(logoutWarningDue(minutesUntilLogout: 200, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 100, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 50, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 20, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 7, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 3, sent: []) == nil)
    }

    @Test func aWarningIsNotGivenTwice() {
        #expect(logoutWarningDue(minutesUntilLogout: 30, sent: [30]) == nil)
        // given on time, so it isn't given again a minute later
        #expect(logoutWarningDue(minutesUntilLogout: 29, sent: [30]) == nil)
    }

    @Test func aSkippedMinuteStillGetsItsWarning() {
        // checks about 65 seconds apart: 61 minutes left, then 59
        #expect(logoutWarningDue(minutesUntilLogout: 61, sent: []) == nil)
        #expect(logoutWarningDue(minutesUntilLogout: 59, sent: []) == 60)
    }

    @Test func everyWarningIsGivenWhenChecksAreTooFarApart() {
        // simulate checks every 65 seconds from 5 hours out until the logout
        var sent = [Int]()
        var secondsLeft = 5 * 3600.0
        while secondsLeft > 0 {
            if let warning = logoutWarningDue(minutesUntilLogout: Int(secondsLeft / 60), sent: sent) {
                sent.append(warning)
            }
            secondsLeft -= 65
        }
        #expect(sent.sorted() == NOTIFICATION_MINS.sorted())
    }

    @Test func customThresholds() {
        #expect(logoutWarningDue(minutesUntilLogout: 10, sent: [], thresholds: [10, 20]) == 10)
        #expect(logoutWarningDue(minutesUntilLogout: 30, sent: [], thresholds: [10, 20]) == nil)
    }
}
