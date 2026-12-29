//
//  installinfoTests.swift
//  munkiCLItesting
//
//  Created by Nathaniel Strauss on 12/26/26.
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

struct checkForceInstallsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var overdue: Date {
        deadline(hoursAway: -1)
    }

    private var future: Date {
        deadline(hoursAway: 24)
    }

    /// force_install_after_date is stored as local time, so add the time zone offset
    private func deadline(hoursAway: Double) -> Date {
        return addTZOffsetToDate(now.addingTimeInterval(hoursAway * 3600))
    }

    private func names(_ items: [PlistDict]) -> [String] {
        return items.map { $0["name"] as? String ?? "" }
    }

    /// names of the items with unattended_install set to true
    private func unattendedNames(_ items: [PlistDict]) -> [String] {
        return names(items.filter { $0["unattended_install"] as? Bool ?? false })
    }

    @Test func allOverdueItemsAreMarked() {
        var items: [PlistDict] = [
            ["name": "A", "force_install_after_date": overdue],
            ["name": "B", "force_install_after_date": overdue, "unattended_install": false],
            ["name": "C", "force_install_after_date": overdue],
        ]
        var status = ForceInstallStatus.none
        #expect(checkForceInstalls(in: &items, status: &status, now: now))
        #expect(names(items) == ["A", "B", "C"])
        #expect(unattendedNames(items) == ["A", "B", "C"])
        #expect(status == .now)
    }

    @Test func onlyOverdueItemsWithoutRestartActionAreMarked() {
        let original: [PlistDict] = [
            ["name": "Overdue1", "force_install_after_date": overdue],
            ["name": "Future", "force_install_after_date": future],
            ["name": "Restart", "force_install_after_date": overdue, "RestartAction": "RequireRestart"],
            ["name": "Unattended", "force_install_after_date": overdue, "unattended_install": true],
            ["name": "NoDate"],
            ["name": "Logout", "force_install_after_date": overdue, "RestartAction": "RequireLogout"],
            ["name": "Overdue2", "force_install_after_date": overdue],
        ]
        var items = original
        var status = ForceInstallStatus.none
        #expect(checkForceInstalls(in: &items, status: &status, now: now))
        #expect(unattendedNames(items) == ["Overdue1", "Unattended", "Overdue2"])
        #expect(status == .restart)

        // nothing else is changed
        var expected = original
        expected[0]["unattended_install"] = true
        expected[6]["unattended_install"] = true
        #expect(items as NSArray == expected as NSArray)
    }

    @Test func nothingIsChangedWhenNoItemsNeedMarking() {
        let original: [PlistDict] = [
            ["name": "Future", "force_install_after_date": future],
            ["name": "Logout", "force_install_after_date": overdue, "RestartAction": "RequireLogout"],
            ["name": "Unattended", "force_install_after_date": overdue, "unattended_install": true],
        ]
        var items = original
        var status = ForceInstallStatus.none
        #expect(!checkForceInstalls(in: &items, status: &status, now: now))
        #expect(items as NSArray == original as NSArray)
        #expect(status == .logout)
    }

    @Test func statusFollowsTheDeadline() {
        let expectedStatuses: [(hoursAway: Double, status: ForceInstallStatus)] = [
            (4.01, .none),
            (4, .soon),
            (0.01, .soon),
            (0, .now),
            (-0.01, .now),
        ]
        for expected in expectedStatuses {
            var items: [PlistDict] = [
                ["name": "A", "force_install_after_date": deadline(hoursAway: expected.hoursAway)],
            ]
            var status = ForceInstallStatus.none
            let changed = checkForceInstalls(in: &items, status: &status, now: now)
            #expect(status == expected.status, "\(expected.hoursAway) hours away")
            #expect(changed == (expected.status == .now), "\(expected.hoursAway) hours away")
        }
    }

    @Test func statusCarriesOverFromAnEarlierList() {
        // a less urgent list doesn't lower the status
        var items: [PlistDict] = [["name": "A", "force_install_after_date": overdue]]
        var status = ForceInstallStatus.logout
        #expect(checkForceInstalls(in: &items, status: &status, now: now))
        #expect(status == .logout)

        // a more urgent list raises it
        items = [["name": "B", "force_install_after_date": overdue, "RestartAction": "RequireRestart"]]
        #expect(!checkForceInstalls(in: &items, status: &status, now: now))
        #expect(status == .restart)

        // an empty list leaves it alone
        items = []
        #expect(!checkForceInstalls(in: &items, status: &status, now: now))
        #expect(status == .restart)
    }
}
