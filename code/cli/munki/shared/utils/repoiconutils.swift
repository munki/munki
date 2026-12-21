//
//  repoiconutils.swift
//  munki
//
//  Created by Greg Neagle on 12/21/26.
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

/// Returns the icons that are already in the repo and must not be replaced: the entries of
/// the repo's "icons" list. A repo with no icons yet gives an empty list, not an error.
///
/// If `force` is true, every icon is replaced, so nothing is kept and the repo isn't asked.
///
/// If we can't get the list, this throws. Carrying on as if there were no icons would replace
/// icons we should have kept, including ones an admin made by hand.
func existingIconsToKeep(repo: Repo, force: Bool) async throws -> Set<String> {
    if force {
        return []
    }
    do {
        return try await Set(repo.list("icons"))
    } catch {
        throw MunkiError(
            "Could not get the list of existing icons from the repo: \(error.localizedDescription). "
                + "Stopping so no existing icons are replaced. (Use --force to create icons regardless.)"
        )
    }
}
