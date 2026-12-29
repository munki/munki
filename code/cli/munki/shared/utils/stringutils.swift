//
//  stringutils.swift
//  munki
//
//  Created by Greg Neagle on 12/18/25.
//  Copyright 2025-2026 The Munki Project. All rights reserved.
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

extension StringProtocol {
    @inline(__always)
    var trailingNewlineTrimmed: Self.SubSequence {
        let view = self[...]

        if view.last?.isNewline == true {
            return view.dropLast()
        } else {
            return view
        }
    }
}

/// Returns a description of why `script` can't be run, or nil if nothing is wrong with how it starts.
/// It has to start with a #! line. A Windows line ending there becomes part of the interpreter's path,
/// which always fails, or part of its last argument, which only some interpreters accept. The second is
/// only a problem if `strict` is true. We don't check if the interpreter exists.
func scriptProblem(_ script: String, strict: Bool = false) -> String? {
    if !script.hasPrefix("#!") {
        return "it does not start with #!, so it will not run."
    }
    let shebangLine = script.utf8.dropFirst(2).prefix(while: { $0 != UInt8(ascii: "\n") })
    let interpreter = shebangLine
        .drop(while: { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") })
        .prefix(while: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") })
    if interpreter.contains(UInt8(ascii: "\r")) {
        return "its #! line has a Windows line ending, so it will not run."
    }
    if strict, shebangLine.contains(UInt8(ascii: "\r")) {
        return "its #! line has a Windows line ending, so it might not run."
    }
    return nil
}
