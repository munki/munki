//
//  localinstalleritem.swift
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

/// A copy of an installer item from a repo that we can read from the filesystem.
/// If the repo is on the filesystem, this is the repo's own file, which is not ours to delete.
/// If we had to download the item, this is a (possibly very large) temporary file that we
/// should delete when we're finished with it, rather than leave it until we exit.
struct LocalInstallerItem {
    /// Where the item is on the filesystem
    let path: String
    /// True if `path` is a temporary copy we downloaded; false if it's the repo's own file
    let isDownload: Bool

    /// Deletes the item if it's a copy we downloaded. A file that belongs to the repo is never
    /// touched, and neither is anything outside our temporary directory, even if we're told it's a download.
    func removeIfDownloaded() {
        guard isDownload,
              let tempDirectory = TempDir.shared.path,
              pathResolvesInside(path, directory: tempDirectory)
        else {
            return
        }
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Returns a local copy of the installer item described by pkginfo, downloading it from the repo
/// if the repo doesn't have it on the filesystem. Returns nil, after printing why, if we can't.
/// Call removeIfDownloaded() on the result when you're done with it.
func getLocalInstallerItem(repo: Repo, pkginfo: PlistDict) async -> LocalInstallerItem? {
    let itemName = pkginfo["name"] as? String ?? "UNKNOWN"
    guard let installerItem = pkginfo["installer_item_location"] as? String else {
        printStderr("Could not get installer item location for \(itemName).")
        return nil
    }
    let installerItemRef = "pkgs/\(installerItem)"
    // first attempt to ask the repo plugin for the filesystem path to the item
    if let repoPath = repo.pathFor(installerItemRef) {
        return LocalInstallerItem(path: repoPath, isDownload: false)
    }
    // need to download the item from the repo because
    // we don't have direct filesystem access to it
    guard let downloadPath = tempFile() else {
        printStderr("Could not get temp file to download \(installerItem).")
        return nil
    }
    do {
        try await repo.get(installerItemRef, toFile: downloadPath)
        return LocalInstallerItem(path: downloadPath, isDownload: true)
    } catch {
        // don't leave part of a download behind
        try? FileManager.default.removeItem(atPath: downloadPath)
        printStderr("Could not download \(installerItem) from repo: \(error.localizedDescription)")
        return nil
    }
}
