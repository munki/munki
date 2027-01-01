//
//  consoleuser.swift
//  munki
//
//  Created by Greg Neagle on 12/22/26.
//  Copyright 2026-2027 The Munki Project. All rights reserved.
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
import SystemConfiguration

// This is in a file of its own, and not with the other OS utilities, so small tools like
// launchapp and installhelper can use it without also compiling everything osutils.swift needs.

/// Returns console user (the current GUI user).
/// This is an empty string if there isn't one, and "loginwindow" while the login window is showing.
func getConsoleUser() -> String {
    return SCDynamicStoreCopyConsoleUser(nil, nil, nil) as? String ?? ""
}
