//
//  catalognames.swift
//  munki
//
//  Created by Greg Neagle on 12/23/26.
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

/// The catalog every pkginfo item is always in
let ALL_CATALOG_NAME = "all"

/// Returns true if `name` is the name of the "all" catalog, which any case of makes the same
/// file on a case-insensitive filesystem
func isAllCatalogName(_ name: String) -> Bool {
    return name.lowercased() == ALL_CATALOG_NAME
}

/// Returns true if `name` can be the name of a catalog. A catalog is a file in the catalogs
/// directory of the repo, so the name must not be empty or only whitespace, contain a "/"
/// or a control character, or start with "." (which would hide it from the repo's listings,
/// and which includes "." and "..").
func isValidCatalogName(_ name: String) -> Bool {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.hasPrefix(".") {
        return false
    }
    return !name.unicodeScalars.contains { $0 == "/" || $0.value < 0x20 || $0.value == 0x7F }
}
