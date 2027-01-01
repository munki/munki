//
//  MUmanifestFileOperations.swift
//  manifestutil
//
//  Created by Greg Neagle on 4/14/25.
//  Copyright 2024-2027 The Munki Project. All rights reserved.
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

import ArgumentParser
import Foundation

/// Returns true if `name` is usable as a manifest name. Manifest names can include
/// subdirectories ("site/lab"), but can't be absolute or contain empty, "." or ".." components,
/// since those could refer to files outside the manifests directory.
/// Prints an error and returns false if the name is not valid.
func isValidManifestName(_ name: String) -> Bool {
    let components = name.split(separator: "/", omittingEmptySubsequences: false)
    if name.hasPrefix("/") || components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
        printStderr("Invalid manifest name: '\(name)'")
        return false
    }
    return true
}

/// Saves a manifest
func saveManifest(repo: Repo,
                  manifest: PlistDict,
                  name: String,
                  overwrite: Bool = false) async -> Bool
{
    if !isValidManifestName(name) {
        return false
    }
    if !overwrite {
        let existingManifestNames = await getManifestNames(repo: repo) ?? []
        if existingManifestNames.contains(name) {
            printStderr("Manifest '\(name)' already exists")
            return false
        }
    }
    do {
        let data = try plistToData(manifest)
        try await repo.put("manifests/\(name)", content: data)
        return true
    } catch {
        printStderr("Saving \(name) failed: \(error.localizedDescription)")
        return false
    }
}

/// Copies or renames a manifest.
/// (To rename we make a copy under the new name, then delete the original)
func copyOrRenameManifest(repo: Repo, sourceName: String, destinationName: String, overwrite: Bool = false, deleteSource: Bool = false) async -> Bool {
    if !isValidManifestName(sourceName) || !isValidManifestName(destinationName) {
        return false
    }
    if !overwrite {
        let existingManifestNames = await getManifestNames(repo: repo) ?? []
        if existingManifestNames.contains(destinationName) {
            printStderr("Manifest '\(destinationName)' already exists")
            return false
        }
    }
    // On a case-insensitive file system, "test" and "TEST" are the same file, so
    // writing the destination and then deleting the source would delete the manifest.
    let caseOnlyRename = deleteSource
        && sourceName != destinationName
        && sourceName.lowercased() == destinationName.lowercased()
    var tempName: String?
    do {
        let data = try await repo.get("manifests/\(sourceName)")
        if caseOnlyRename {
            // go through a temporary name so that this works regardless of
            // whether the file system is case-sensitive
            let name = "\(destinationName).renaming-\(UUID().uuidString)"
            tempName = name
            try await repo.put("manifests/\(name)", content: data)
            try await repo.delete("manifests/\(sourceName)")
            try await repo.put("manifests/\(destinationName)", content: data)
            try await repo.delete("manifests/\(name)")
            tempName = nil
            return true
        }
        try await repo.put("manifests/\(destinationName)", content: data)
        if deleteSource {
            try await repo.delete("manifests/\(sourceName)")
        }
        return true
    } catch {
        if let tempName {
            printStderr("A copy of the manifest may remain as '\(tempName)'")
        }
        printStderr("Renaming \(sourceName) to \(destinationName) failed: \(error.localizedDescription)")
        return false
    }
}

/// Creates a new, empty manifest
func newManifest(repo: Repo, name: String) async -> Bool {
    let manifest = [
        "catalogs": [String](),
        "included_manifests": [String](),
        "managed_installs": [String](),
        "managed_uninstalls": [String](),
    ]
    return await saveManifest(repo: repo, manifest: manifest, name: name)
}

/// Deletes a manifest
func deleteManifest(repo: Repo, name: String) async -> Bool {
    if !isValidManifestName(name) {
        return false
    }
    let existingManifestNames = await getManifestNames(repo: repo) ?? []
    if !existingManifestNames.contains(name) {
        printStderr("No such manifest: \(name)")
        return false
    }
    do {
        try await repo.delete("manifests/\(name)")
        return true
    } catch {
        printStderr("Deleting \(name) failed: \(error.localizedDescription)")
        return false
    }
}

/// Create a new empty manifest
extension ManifestUtil {
    struct NewManifest: AsyncParsableCommand {
        static var configuration = CommandConfiguration(
            abstract: "Creates a new empty manifest"
        )

        @Argument(help: ArgumentHelp(
            "Name for the newly-created manifest",
            valueName: "manifest-name"
        ))
        var manifestName: String

        func run() async throws {
            let repo = try sharedRepo()
            if await !newManifest(repo: repo, name: manifestName) {
                throw ExitCode.failure
            }
        }
    }
}

/// Copy a manifest
extension ManifestUtil {
    struct CopyManifest: AsyncParsableCommand {
        static var configuration = CommandConfiguration(
            abstract: "Copies a manifest"
        )

        @Argument(help: ArgumentHelp(
            "Name of the source manifest",
            valueName: "source-name"
        ))
        var sourceName: String

        @Argument(help: ArgumentHelp(
            "Name of the destination manifest",
            valueName: "destination-name"
        ))
        var destinationName: String

        func run() async throws {
            let repo = try sharedRepo()
            if await !copyOrRenameManifest(
                repo: repo,
                sourceName: sourceName,
                destinationName: destinationName
            ) {
                throw ExitCode.failure
            }
        }
    }
}

/// Rename a manifest
extension ManifestUtil {
    struct RenameManifest: AsyncParsableCommand {
        static var configuration = CommandConfiguration(
            abstract: "Renames a manifest"
        )

        @Argument(help: ArgumentHelp(
            "Name of the source manifest",
            valueName: "source-name"
        ))
        var sourceName: String

        @Argument(help: ArgumentHelp(
            "Name of the destination manifest",
            valueName: "destination-name"
        ))
        var destinationName: String

        func run() async throws {
            let repo = try sharedRepo()
            if await !copyOrRenameManifest(
                repo: repo,
                sourceName: sourceName,
                destinationName: destinationName,
                deleteSource: true
            ) {
                throw ExitCode.failure
            }
        }
    }
}

/// Delete a manifest
extension ManifestUtil {
    struct DeleteManifest: AsyncParsableCommand {
        static var configuration = CommandConfiguration(
            abstract: "Deletes a manifest"
        )

        @Argument(help: ArgumentHelp(
            "Name of the manifest to be deleted",
            valueName: "manifest-name"
        ))
        var manifestName: String

        func run() async throws {
            let repo = try sharedRepo()
            if await !deleteManifest(repo: repo, name: manifestName) {
                throw ExitCode.failure
            }
        }
    }
}
