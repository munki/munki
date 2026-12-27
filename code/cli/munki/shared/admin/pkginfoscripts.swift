//
//  pkginfoscripts.swift
//  munki
//
//  Created by Nathaniel Strauss on 12/26/26.
//  Copyright 2026 The Munki Project. All rights reserved.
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

/// Returns a description of why `script` can't be run, or nil if nothing is wrong with how it starts.
/// It has to start with a #! line, and a Windows line ending there would become part of the
/// interpreter's path. Which interpreter it is doesn't matter: it might only exist on the clients.
func scriptProblem(_ script: String) -> String? {
    if !script.hasPrefix("#!") {
        return "it does not start with #!, so it will not run."
    }
    if script.utf8.prefix(while: { $0 != UInt8(ascii: "\n") }).contains(UInt8(ascii: "\r")) {
        return "its #! line has a Windows line ending, so it will not run."
    }
    return nil
}
