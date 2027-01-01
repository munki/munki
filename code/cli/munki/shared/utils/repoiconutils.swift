//
//  repoiconutils.swift
//  munki
//
//  Created by Greg Neagle on 12/21/26.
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

/// The extensions the Munki client recognizes as image file names (updatecheck/download.py).
/// Any other extension, including none, gets ".png" added.
let ICON_KNOWN_EXTENSIONS: Set<String> = [
    ".bmp", ".gif", ".icns", ".jpg", ".jpeg", ".png", ".psd", ".tga", ".tif", ".tiff", ".yuv",
]

/// The extension of the last component of `path`, including the dot, as Python's
/// os.path.splitext() sees it: dots at the start of a file name don't start an extension,
/// so ".png" and ".hidden" have none. Returns "" if there isn't one.
func pathExtensionLikePython(_ path: String) -> String {
    let fileName = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
    let afterLeadingDots = fileName.drop(while: { $0 == "." })
    guard let dot = afterLeadingDots.lastIndex(of: ".") else {
        return ""
    }
    return String(afterLeadingDots[dot...])
}

/// Returns the name of the icon in the repo's "icons" that Munki clients look for to show
/// this item, following the client's own rule: the item's `icon_name`, or its `name` if there's
/// no icon_name or it's empty, plus ".png" unless that already ends in a known image extension.
/// (So "Node.js" is "Node.js.png", but "Foo.icns" is left alone. Extensions are case sensitive,
/// as they are in the client: "Foo.PNG" becomes "Foo.PNG.png".)
func clientIconName(for item: PlistDict) -> String {
    let itemName = item.getString(for: "name", fallback: "UNKNOWN")
    var iconName = item.getString(for: "icon_name", fallback: itemName)
    if !ICON_KNOWN_EXTENSIONS.contains(pathExtensionLikePython(iconName)) {
        iconName += ".png"
    }
    return iconName
}

/// Builds a list of items to check; only the latest version of an item is retained.
/// If `items` is given, include only items with those names.
///
/// Throws if the repo's catalog can't be read or isn't a list of items. Carrying on with an empty
/// list would look like success, when nothing was checked at all.
func findItemsToCheck(_ repo: Repo, items: [String] = []) async throws -> [PlistDict] {
    let catalogItems: [PlistDict]
    do {
        let allCatalogData = try await repo.get("catalogs/all")
        guard let catalog = try readPlist(fromData: allCatalogData) as? [PlistDict] else {
            throw MunkiError("catalogs/all is not a list of items")
        }
        catalogItems = catalog
    } catch {
        throw MunkiError("Could not get the catalog data from the repo: \(error.localizedDescription)")
    }
    var itemDB = [String: PlistDict]()
    for catalogItem in catalogItems {
        let itemName = catalogItem["name"] as? String ?? "UNKNOWN"
        let itemVersion = catalogItem["version"] as? String ?? "UNKNOWN"
        if !items.isEmpty, !items.contains(itemName) {
            continue
        }
        if !itemDB.keys.contains(itemName) {
            itemDB[itemName] = catalogItem
        } else {
            let dbVersion = itemDB[itemName]?["version"] as? String ?? ""
            if MunkiVersion(itemVersion) > MunkiVersion(dbVersion) {
                itemDB[itemName] = catalogItem
            }
        }
    }
    // (sorted by name: a dictionary's order changes from run to run, and we want the same
    // output, in the same order, every time)
    return itemDB.keys.sorted().compactMap { itemDB[$0] }
}
