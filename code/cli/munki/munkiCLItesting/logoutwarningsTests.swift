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

struct mandatoryLogoutWarningTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func logoutTime(minutesAway: Double) -> Date {
        return now.addingTimeInterval(minutesAway * 60)
    }

    @Test func nothingIsMovedWhenTheDeadlineIsFarOff() {
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 120), now: now, sent: []) == nil)
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 61), now: now, sent: []) == nil)
    }

    @Test func nothingIsMovedWhenAllMandatoryWarningsWereSent() {
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: -5), now: now, sent: MANDATORY_NOTIFICATIONS) == nil)
    }

    @Test func aLateStartGetsTheFullHour() {
        let result = logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 20), now: now, sent: [])
        #expect(result == now.addingTimeInterval(60 * 60 + 30))
    }

    @Test func sleepingPastTheDeadlineGivesTheMissedWarnings() {
        // 60 was sent before the Mac slept; it woke after the deadline
        let result = logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: -20), now: now, sent: [60])
        #expect(result == now.addingTimeInterval(30 * 60 + 30))
    }

    @Test func sleepingThroughOneWarningGivesThatWarning() {
        // 60 and 30 were sent; the Mac slept through 10's time and woke 7 minutes out
        let result = logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 7), now: now, sent: [60, 30])
        #expect(result == now.addingTimeInterval(10 * 60 + 30))
    }

    @Test func aWarningDueNowOrAMinuteLateIsNotMissed() {
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 60.5), now: now, sent: []) == nil)
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 59.5), now: now, sent: []) == nil)
        #expect(logoutTimeGivingMandatoryWarnings(logoutTime: logoutTime(minutesAway: 58.5), now: now, sent: []) != nil)
    }

    @Test func warningsThatRunNormallyAreNeverMoved() {
        // checks 65 seconds apart, from 3 hours out
        let deadline = now.addingTimeInterval(3 * 3600)
        var clock = now
        var sent = [Int]()
        while clock < deadline {
            #expect(logoutTimeGivingMandatoryWarnings(logoutTime: deadline, now: clock, sent: sent) == nil)
            let minutes = Int(deadline.timeIntervalSince(clock) / 60)
            if let warning = logoutWarningDue(minutesUntilLogout: minutes, sent: sent) {
                sent.append(warning)
            }
            clock = clock.addingTimeInterval(65)
        }
        // (all but the 240 minute warning, as there were only 180 minutes to go at the start)
        #expect(sent.sorted() == NOTIFICATION_MINS.filter { $0 <= 180 }.sorted())
    }

    @Test func aSleepGivesTheUserTheRemainingWarnings() {
        // a deadline 2 hours out; the Mac sleeps from 70 minutes out until 3 minutes after the deadline
        var deadline = now.addingTimeInterval(2 * 3600)
        var clock = now
        var sent = [Int]()
        var woke = false
        while clock < now.addingTimeInterval(5 * 3600) {
            if !woke, deadline.timeIntervalSince(clock) < 70 * 60 {
                clock = deadline.addingTimeInterval(3 * 60)
                woke = true
            }
            if let later = logoutTimeGivingMandatoryWarnings(logoutTime: deadline, now: clock, sent: sent) {
                deadline = later
            }
            let minutes = Int(deadline.timeIntervalSince(clock) / 60)
            if let warning = logoutWarningDue(minutesUntilLogout: minutes, sent: sent) {
                sent.append(warning)
            }
            if minutes < 1 {
                break
            }
            clock = clock.addingTimeInterval(65)
        }
        // it woke after the deadline, having missed every warning from 60 minutes on
        #expect(Set(MANDATORY_NOTIFICATIONS).isSubset(of: Set(sent)))
        #expect(deadline > clock.addingTimeInterval(-120))
    }
}
