//
//  logoutwarnings.swift
//  munki
//
//  Created by Greg Neagle on 12/22/26.
//  Copyright 2024-2026 The Munki Project. All rights reserved.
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

/// How many minutes before a forced logout we warn the user
let NOTIFICATION_MINS = [240, 180, 120, 90, 60, 45, 30, 15, 10, 5]

/// Returns the warning (one of `thresholds`) to give now, or nil if there's none to give.
///
/// `minutesUntilLogout` is whole minutes, rounded down. The caller checks once a minute, but a
/// pass takes a little longer than that (it waits while it starts Managed Software Center), so
/// now and then a minute is skipped. A warning is therefore also due one minute late.
/// A warning already in `sent` is never given again.
func logoutWarningDue(
    minutesUntilLogout: Int,
    sent: [Int],
    thresholds: [Int] = NOTIFICATION_MINS
) -> Int? {
    return thresholds.sorted(by: >).first {
        !sent.contains($0) && (minutesUntilLogout == $0 || minutesUntilLogout == $0 - 1)
    }
}
