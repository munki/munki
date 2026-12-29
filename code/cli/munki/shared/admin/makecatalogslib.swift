//
//  makecatalogslib.swift
//  munki
//
//  Created by Greg Neagle on 6/27/24.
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

enum MakeCatalogsError: Error, LocalizedError {
    /// The repo couldn't list the items of `kind` ("pkgsinfo" or "pkgs"); `cause` says why
    case ListingError(kind: String, cause: String)

    var errorDescription: String? {
        switch self {
        case let .ListingError(kind, cause):
            return "Could not list \(kind): \(cause)"
        }
    }
}

struct MakeCatalogOptions {
    var skipPkgCheck: Bool = false
    var force: Bool = false
    var verbose: Bool = false
    var checkHashes: Bool = false
}

/// Describes the type of a value read from a plist, for messages: "an array", "a string", ...
func describePlistValue(_ value: Any?) -> String {
    switch value {
    case nil: return "empty"
    case is [Any]: return "an array"
    case is [String: Any]: return "a dictionary"
    case is String: return "a string"
    case is Data: return "data"
    case is Date: return "a date"
    case let number as NSNumber:
        return CFGetTypeID(number) == CFBooleanGetTypeID() ? "a boolean" : "a number"
    default: return "an unknown type"
    }
}

/// pkginfo keys whose value is a script that gets written to a file and executed
private let pkginfoScriptKeys = [
    "installcheck_script",
    "uninstallcheck_script",
    "preinstall_script",
    "postinstall_script",
    "preuninstall_script",
    "postuninstall_script",
    "uninstall_script",
    "version_script",
    "blocking_applications_quit_script",
]

/// Struct that handles building catalogs
struct CatalogsMaker {
    var repo: Repo
    var options: MakeCatalogOptions
    var pkgsinfoList: [String]
    var pkgsList: [String]
    var catalogs: [String: [PlistDict]]
    var errors: [String]
    var warnings: [String]
    /// How many pkginfo items refer to an installer or uninstaller item that's not in the repo
    var missingItemCount = 0

    init(repo: Repo,
         options: MakeCatalogOptions = MakeCatalogOptions()) async throws
    {
        self.repo = repo
        self.options = options
        catalogs = [String: [PlistDict]]()
        errors = [String]()
        warnings = [String]()
        pkgsinfoList = [String]()
        pkgsList = [String]()
        try await getPkgsinfoList()
        try await getPkgsList()
    }

    /// Returns a list of pkginfo identifiers
    mutating func getPkgsinfoList() async throws {
        do {
            pkgsinfoList = try await repo.list("pkgsinfo")
        } catch {
            throw MakeCatalogsError.ListingError(kind: "pkgsinfo", cause: Self.describe(error))
        }
    }

    /// Returns a list of pkg identifiers
    mutating func getPkgsList() async throws {
        do {
            pkgsList = try await repo.list("pkgs")
        } catch {
            throw MakeCatalogsError.ListingError(kind: "pkgs", cause: Self.describe(error))
        }
    }

    /// Returns a description of an error from the repo
    private static func describe(_ error: Error) -> String {
        if let error = error as? MunkiError {
            return error.description
        }
        return error.localizedDescription
    }

    /// The result of hashing the icons in the repo
    struct IconHashes {
        /// The hash of each icon we could read
        var hashes = [String: String]()
        /// How many icons there are (not counting the plist of hashes)
        var iconCount = 0
        /// Whether the plist of hashes is in the repo
        var hashesPlistExists = false
    }

    /// Builds a dictionary containing hashes for all our repo icons.
    /// Returns nil, and adds to the errors, if the list of icons can't be had.
    mutating func hashIcons() async -> IconHashes? {
        if options.verbose {
            print("Getting list of icons...")
        }
        var result = IconHashes()
        do {
            var iconList = try await repo.list("icons")
            // remove plist of hashes from the list
            if let index = iconList.firstIndex(of: "_icon_hashes.plist") {
                iconList.remove(at: index)
                result.hashesPlistExists = true
            }
            result.iconCount = iconList.count
            for icon in iconList {
                if options.verbose {
                    print("Hashing \(icon)...")
                }
                do {
                    // try to use sha256hash(file:) first as it's more
                    // memory efficient
                    if let filepath = repo.pathFor("icons/" + icon) {
                        if let hash = sha256hash(file: filepath) {
                            result.hashes[icon] = hash
                        } else {
                            warnings.append("WARNING: Could not read icons/\(icon) to get its hash. Leaving it out of the icon hashes.")
                        }
                    } else {
                        let icondata = try await repo.get("icons/" + icon)
                        result.hashes[icon] = sha256hash(data: icondata)
                    }
                } catch let error as MunkiError {
                    errors.append("Error reading icons/\(icon): \(error.description)")
                } catch {
                    errors.append("Unexpected error reading icons/\(icon): \(error)")
                }
            }
        } catch {
            errors.append("Could not get the list of icons, so the icon hashes were not updated: \(error)")
            return nil
        }
        return result
    }

    /// Returns a case-insensitive match for installer_item from pkgsList, if any
    func caseInsensitivePkgsListContains(_ installer_item: String) -> String? {
        for repo_pkg in pkgsList {
            if installer_item.lowercased() == repo_pkg.lowercased() {
                return repo_pkg
            }
        }
        return nil
    }

    /// Returns true if referenced installer items are present, false otherwise. Updates list of errors.
    mutating func verify(_ identifier: String, _ pkginfo: PlistDict) async -> Bool {
        if let downloadOnLowData = pkginfo["download_on_low_data"] as? String,
           !["auto", "always", "never"].contains(downloadOnLowData)
        {
            warnings.append(
                "WARNING: \(identifier) has an invalid download_on_low_data value: \(downloadOnLowData). Valid values are auto, always, never."
            )
        }
        if let installer_type = pkginfo["installer_type"] as? String {
            if ["nopkg", "apple_update_metadata"].contains(installer_type) {
                // no associated installer item (pkg) for these types
                return true
            }
        }
        if !((pkginfo["PackageCompleteURL"] as? String ?? "").isEmpty) {
            // installer item may be on a different server
            return true
        }
        if !((pkginfo["PackageURL"] as? String ?? "").isEmpty) {
            // installer item may be on a different server
            return true
        }

        // Build path to installer item
        let installeritemlocation = pkginfo["installer_item_location"] as? String ?? ""
        if installeritemlocation.isEmpty {
            warnings.append(
                "WARNING: empty or invalid installer_item_location in \(identifier)"
            )
            return false
        }

        // Check if the installer item actually exists
        // (installerItemInRepo is its name in the repo, which can differ in case from the pkginfo's)
        var installerItemInRepo = installeritemlocation
        if !(pkgsList.contains(installeritemlocation)) {
            // didn't find it in the pkgsList; let's look case-insensitive
            if let match = caseInsensitivePkgsListContains(installeritemlocation) {
                warnings.append(
                    "WARNING: \(identifier) refers to installer item: \(installeritemlocation). The pathname of the item in the repo has different case: \(match). This may cause issues depending on the case-sensitivity of the underlying filesystem."
                )
                installerItemInRepo = match
            } else {
                warnings.append(
                    "WARNING: \(identifier) refers to missing installer item: \(installeritemlocation)"
                )
                missingItemCount += 1
                return false
            }
        }
        // If the --check-hashes argument is present, double-check the hashes match
        if options.checkHashes {
            if let expectedHash = pkginfo["installer_item_hash"] as? String {
                if options.verbose {
                    print("Verifying hash match for \(installerItemInRepo)...")
                }
                do {
                    // Get the actual installer hash
                    let actualHash: String
                    if let filepath = repo.pathFor("pkgs/" + installerItemInRepo) {
                        guard let fileHash = sha256hash(file: filepath) else {
                            warnings.append("WARNING: error reading \(installerItemInRepo) to verify hash for \(identifier)")
                            return false
                        }
                        actualHash = fileHash
                    } else {
                        let pkgData = try await repo.get("pkgs/" + installerItemInRepo)
                        actualHash = sha256hash(data: pkgData)
                    }

                    if actualHash != expectedHash {
                        warnings.append("WARNING: \(identifier) installer_item_hash (\(expectedHash)) does not match actual file hash (\(actualHash))")
                        return false
                    }
                } catch let error as MunkiError {
                    warnings.append("WARNING: error reading \(installerItemInRepo) to verify hash for \(identifier): \(error.description)")
                    return false
                } catch {
                    warnings.append("WARNING: Unexpected error reading \(installerItemInRepo) to verify hash for \(identifier): \(error)")
                    return false
                }
            }
        }

        // uninstaller checking
        if let uninstalleritemlocation = pkginfo["uninstaller_item_location"] as? String {
            if uninstalleritemlocation.isEmpty {
                warnings.append(
                    "WARNING: empty or invalid uninstaller_item_location in \(identifier)"
                )
                return false
            }
            // Check if the uninstaller item actually exists
            if !(pkgsList.contains(uninstalleritemlocation)) {
                // didn't find it in the pkgsList; let's look case-insensitive
                if let match = caseInsensitivePkgsListContains(uninstalleritemlocation) {
                    warnings.append(
                        "WARNING: \(identifier) refers to uninstaller item: \(uninstalleritemlocation). The pathname of the item in the repo has different case: \(match). This may cause issues depending on the case-sensitivity of the underlying filesystem."
                    )
                } else {
                    warnings.append(
                        "WARNING: \(identifier) refers to missing uninstaller item: \(uninstalleritemlocation)"
                    )
                    missingItemCount += 1
                    return false
                }
            }
        }
        // if we get here we passed all the checks
        return true
    }

    /// Processes pkginfo files and updates catalogs and errors instance variables
    mutating func processPkgsinfo() async {
        catalogs["all"] = [PlistDict]()
        // Walk through the pkginfo files
        for pkginfoName in pkgsinfoList {
            // Try to read the pkginfo file
            let pkginfoIdentifier = "pkgsinfo/" + pkginfoName
            let plist: Any?
            do {
                let data = try await repo.get(pkginfoIdentifier)
                plist = try readPlist(fromData: data)
            } catch {
                errors.append("Unexpected error reading \(pkginfoIdentifier): \(error)")
                continue
            }
            guard var pkginfo = plist as? PlistDict else {
                errors.append(
                    "ERROR: \(pkginfoIdentifier) is \(describePlistValue(plist)), not a dictionary. Skipping it."
                )
                continue
            }
            guard let name = pkginfo["name"] else {
                errors.append("ERROR: \(pkginfoIdentifier) is missing the name key. Skipping it.")
                continue
            }
            guard let nameString = name as? String else {
                errors.append(
                    "ERROR: \(pkginfoIdentifier) has a name that is \(describePlistValue(name)), not a string. Skipping it."
                )
                continue
            }
            if nameString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("ERROR: \(pkginfoIdentifier) has an empty name. Skipping it.")
                continue
            }
            // don't copy admin notes to catalogs
            if pkginfo.keys.contains("notes") {
                pkginfo["notes"] = nil
            }
            // strip out any keys that start with "_"
            for key in pkginfo.keys {
                if key.hasPrefix("_") {
                    pkginfo[key] = nil
                }
            }
            // checked even with --skip-pkg-check, which is about installer items
            for warning in deploymentWarnings(pkginfo["deployment"]) {
                warnings.append("WARNING: \(pkginfoIdentifier) \(warning)")
            }
            // sanity checking
            for key in pkginfoScriptKeys {
                if let script = pkginfo[key] as? String, let problem = scriptProblem(script, strict: true) {
                    warnings.append("WARNING: \(pkginfoIdentifier) has an invalid \(key): \(problem)")
                }
            }
            if !options.skipPkgCheck {
                let verified = await verify(pkginfoIdentifier, pkginfo)
                if !verified, !options.force {
                    // Skip this pkginfo unless we're running with force flag
                    continue
                }
            }
            // work out which catalogs the pkginfo goes in; names that can't be
            // the name of a catalog's file are not used
            var catalogNames = [String]()
            if let catalog_list = pkginfo["catalogs"] as? [String] {
                var illegalNames = [String]()
                for name in catalog_list {
                    if isAllCatalogName(name) {
                        // every item is in "all" already
                        continue
                    }
                    if !isValidCatalogName(name) {
                        if !illegalNames.contains(name) {
                            illegalNames.append(name)
                            warnings.append(
                                "WARNING: \(pkginfoIdentifier) has an illegal catalog name: \(name.debugDescription). Ignoring it."
                            )
                        }
                    } else if !catalogNames.contains(name) {
                        // (listing a catalog twice would add the item twice)
                        catalogNames.append(name)
                    }
                }
                if !illegalNames.isEmpty, catalogNames.isEmpty, !catalog_list.contains(where: isAllCatalogName) {
                    warnings.append(
                        "WARNING: \(pkginfoIdentifier) has no legal catalog names, so it is not in any catalog."
                    )
                    continue
                }
                if catalog_list.isEmpty {
                    warnings.append("WARNING: \(pkginfoIdentifier) has an empty catalogs array!")
                }
            } else if let catalogsValue = pkginfo["catalogs"] {
                // there's a catalogs key, but it's not an array of strings: that's the same as
                // having no legal catalog names
                warnings.append(
                    "WARNING: \(pkginfoIdentifier) has catalogs that are \(describePlistValue(catalogsValue)), " +
                        "not an array of strings, so it is not in any catalog."
                )
                continue
            } else {
                warnings.append("WARNING: \(pkginfoIdentifier) has no catalogs array!")
            }
            // append the pkginfo to the relevant catalogs
            catalogs["all"]?.append(pkginfo)
            for catalog in catalogNames {
                if !catalogs.keys.contains(catalog) {
                    catalogs[catalog] = [PlistDict]()
                }
                catalogs[catalog]?.append(pkginfo)
                if options.verbose {
                    print("Adding \(pkginfoIdentifier) to \(catalog)...")
                }
            }
        }
        // look for catalog names that differ only in case
        var duplicateCatalogs = [String]()
        for name in catalogs.keys {
            let filtered_lowercase_names = catalogs.keys.filter { $0 != name }.map { $0.lowercased() }
            if filtered_lowercase_names.contains(name.lowercased()) {
                duplicateCatalogs.append(name)
            }
        }
        if !duplicateCatalogs.isEmpty {
            warnings.append(
                "WARNING: There are catalogs with names that differ only by case. " +
                    "This may cause issues depending on the case-sensitivity of the " +
                    "underlying filesystem: \(duplicateCatalogs)"
            )
        }
    }

    /// Returns true if both identifiers are the same file in the repo (which is how two names
    /// that differ only in case are on a case-insensitive filesystem)
    private func isSameRepoFile(_ identifier1: String, _ identifier2: String) -> Bool {
        guard let path1 = repo.pathFor(identifier1), let path2 = repo.pathFor(identifier2) else {
            return false
        }
        var stat1 = stat(), stat2 = stat()
        guard stat(path1, &stat1) == 0, stat(path2, &stat2) == 0 else {
            return false
        }
        return stat1.st_dev == stat2.st_dev && stat1.st_ino == stat2.st_ino
    }

    /// Clear out old catalogs.
    /// This is done after the new catalogs are written, so that if writing them fails
    /// the old ones are still there for clients to use.
    mutating func cleanupCatalogs() async {
        do {
            let catalogList = try await repo.list("catalogs")
            for catalogName in catalogList {
                if catalogs.keys.contains(catalogName) {
                    continue
                }
                let catalogIdentifier = "catalogs/" + catalogName
                // On a case-insensitive filesystem a catalog that differs only by case from
                // one we just wrote _is_ that catalog, and deleting it would delete the new one.
                let sameNameAnyCase = catalogs.keys.filter { $0.lowercased() == catalogName.lowercased() }
                if sameNameAnyCase.contains(where: { isSameRepoFile("catalogs/" + $0, catalogIdentifier) }) {
                    continue
                }
                if !sameNameAnyCase.isEmpty, repo.pathFor(catalogIdentifier) == nil {
                    // we can't tell whether it's the same item as the new catalog, so leave it
                    warnings.append("WARNING: Not deleting \(catalogIdentifier), as it might be the same as a catalog just created whose name differs only by case.")
                    continue
                }
                do {
                    try await repo.delete(catalogIdentifier)
                } catch {
                    errors.append("Could not delete catalog \(catalogName): \(error)")
                }
            }
        } catch {
            errors.append("Could not get list of current catalogs to clean up: \(error)")
        }
    }

    /// Assembles all pkginfo files into catalogs.
    /// User calling this needs to be able to write to the repo/catalogs directory.
    /// Returns a list of any errors it encountered
    mutating func makecatalogs() async {
        // If we can't see any pkgsinfo items (the directory is missing or unreadable, or the
        // repo is on a share that isn't mounted) but there are catalogs, building would
        // replace them with an empty one and delete the rest. Stop, unless told not to.
        if pkgsinfoList.isEmpty, !options.force {
            let existingCatalogs = await (try? repo.list("catalogs")) ?? []
            if !existingCatalogs.isEmpty {
                errors.append(
                    "ERROR: Found no pkgsinfo items, but there are existing catalogs. " +
                        "The pkgsinfo directory may be missing or unreadable. No catalogs were changed. " +
                        "Use --force if the repo really has no pkgsinfo items."
                )
                return
            }
        }

        // process pkgsinfo items
        await processPkgsinfo()

        // Likewise, if we can't see any pkgs items, then every pkginfo that refers to an
        // installer item is skipped, and the catalogs are emptied.
        if pkgsList.isEmpty, missingItemCount > 0, !options.skipPkgCheck, !options.force {
            errors.append(
                "ERROR: Found no pkgs items, but \(missingItemCount) pkgsinfo items refer to installer items. " +
                    "The pkgs directory may be missing, unreadable or on a share that isn't mounted. " +
                    "No catalogs were changed. Use --skip-pkg-check if the pkgs are not in this repo, " +
                    "or --force to build the catalogs anyway."
            )
            return
        }

        // write the new catalogs
        var allCatalogsWritten = true
        for key in catalogs.keys {
            // always write the "all" catalog; all others only if they are not empty
            if !(catalogs[key]?.isEmpty ?? true) || key == "all" {
                let catalogIdentifier = "catalogs/" + key
                do {
                    if let value = catalogs[key] {
                        let data = try plistToData(value)
                        try await repo.put(catalogIdentifier, content: data)
                        if options.verbose {
                            print("Created \(catalogIdentifier)...")
                        }
                    }
                } catch let PlistError.writeError(description) {
                    errors.append("Could not serialize catalog \(key): \(description)")
                    allCatalogsWritten = false
                } catch let error as MunkiError {
                    errors.append("Failed to create catalog \(key): \(error.description)")
                    allCatalogsWritten = false
                } catch {
                    errors.append("Unexpected error creating catalog \(key): \(error)")
                    allCatalogsWritten = false
                }
            }
        }

        // clean up old catalogs no longer needed, but only if the new ones are all written
        if allCatalogsWritten {
            await cleanupCatalogs()
        }

        // make icon hashes
        guard let icons = await hashIcons() else {
            // couldn't list the icons; leave any existing icon hashes alone
            return
        }
        let iconHashesIdentifier = "icons/_icon_hashes.plist"
        if icons.iconCount == 0 {
            // no icons, so any icon hashes left from when there were are out of date
            if icons.hashesPlistExists {
                do {
                    try await repo.delete(iconHashesIdentifier)
                    if options.verbose {
                        print("Deleted \(iconHashesIdentifier), as there are no icons...")
                    }
                } catch {
                    errors.append("Could not delete out-of-date \(iconHashesIdentifier): \(error)")
                }
            }
            return
        }
        // create icon_hashes resource
        // (even if no icon could be hashed: the old hashes are for icons that aren't what's there now)
        do {
            let iconHashesData = try plistToData(icons.hashes)
            try await repo.put(iconHashesIdentifier, content: iconHashesData)
            if options.verbose {
                print("Created \(iconHashesIdentifier)...")
            }
        } catch let PlistError.writeError(description) {
            errors.append("Could not serialize icon hashes: \(description)")
        } catch let error as MunkiError {
            errors.append("Failed to create \(iconHashesIdentifier): \(error.description)")
        } catch {
            errors.append("Unexpected error creating \(iconHashesIdentifier): \(error)")
        }
        return
    }
}
