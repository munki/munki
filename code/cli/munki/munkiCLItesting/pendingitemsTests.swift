//
//  pendingitemsTests.swift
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

struct itemsPendingAfterStopTests {
    let items: [PlistDict] = ["A", "B", "C", "D"].map { ["name": $0] }

    /// Names of the items left pending when stopped at `index` with `skipped` items already skipped
    func pendingNames(stoppedAt index: Int, skipped: [Int] = []) -> [String] {
        let pending = itemsPendingAfterStop(
            items, stoppedAt: index, skippedItems: skipped.map { items[$0] }
        )
        return pending.map { $0["name"] as? String ?? "" }
    }

    @Test func stoppedBeforeFirstItemKeepsEverything() {
        #expect(pendingNames(stoppedAt: 0) == ["A", "B", "C", "D"])
    }

    @Test func stoppedMidwayKeepsItemsNotReached() {
        // A and B finished successfully
        #expect(pendingNames(stoppedAt: 2) == ["C", "D"])
    }

    @Test func stoppedMidwayKeepsSkippedItemsInOriginalOrder() {
        // A was skipped (or failed), B finished successfully
        #expect(pendingNames(stoppedAt: 2, skipped: [0]) == ["A", "C", "D"])
    }

    @Test func stoppedAtLastItemKeepsLastItem() {
        #expect(pendingNames(stoppedAt: 3) == ["D"])
        #expect(pendingNames(stoppedAt: 3, skipped: [1]) == ["B", "D"])
    }

    @Test func stoppedAfterSkippingEveryEarlierItemHasNoDuplicates() {
        #expect(pendingNames(stoppedAt: 3, skipped: [0, 1, 2]) == ["A", "B", "C", "D"])
    }
}
