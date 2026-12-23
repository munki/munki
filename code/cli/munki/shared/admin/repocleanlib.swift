//
//  repocleanlib.swift
//  munki
//
//  Created by Greg Neagle on 11/18/24.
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

///  Returns sizes in human-readable units.
func humanReadable(_ sizeInBytes: Int) -> String {
    let kiloByte = pow(Double(2), 10)
    let units = [
        (" bytes", kiloByte),
        (" KB", pow(Double(2), 20)),
        (" MB", pow(Double(2), 30)),
        (" GB", pow(Double(2), 40)),
        (" TB", pow(Double(2), 50)),
        (" PB", pow(Double(2), 60)),
    ]
    // set suffix and limit to last items in units in case the
    // value is so big it falls off the edge
    var suffix = units.last!.0
    var limit = units.last!.1
    // find an appropriate suffix
    for (testSuffix, testLimit) in units {
        if Double(sizeInBytes) >= testLimit {
            continue
        } else {
            suffix = testSuffix
            limit = testLimit
            break
        }
    }
    if limit == kiloByte {
        // no decimal needed
        return "\(sizeInBytes) bytes"
    }
    let value = Double(sizeInBytes) / (limit / kiloByte)
    let roundedValue = round(value * 10) / 10.0
    return "\(roundedValue)\(suffix)"
}

/// Returns the form of an installer or uninstaller item location that matches how the repo lists the
/// item in pkgs (without "." components or doubled slashes), or nil if it can't safely be used as the
/// name of a file in pkgs: it's absolute, has a ".." component, or has a control character.
/// The locations come from pkginfo files, which are not trusted not to name files outside of pkgs.
func normalizedPkgsItemPath(_ path: String) -> String? {
    if path.hasPrefix("/") {
        return nil
    }
    if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
        return nil
    }
    let components = path.split(separator: "/", omittingEmptySubsequences: true)
    if components.contains("..") {
        return nil
    }
    let kept = components.filter { $0 != "." }
    if kept.isEmpty {
        return nil
    }
    return kept.joined(separator: "/")
}

/// A set of item paths in pkgs that ignores case. On a case-insensitive filesystem (the default on
/// macOS) a pkginfo that refers to "Apps/Foo.dmg" uses the file the repo lists as "apps/foo.dmg",
/// so the two have to count as the same item: otherwise the file would look unused and be deleted.
/// (On a case-sensitive filesystem this errs on the side of keeping files.)
struct PkgPathSet {
    private var keys = Set<String>()

    mutating func insert(_ path: String) {
        keys.insert(path.lowercased())
    }

    func contains(_ path: String) -> Bool {
        return keys.contains(path.lowercased())
    }

    mutating func formUnion(_ other: PkgPathSet) {
        keys.formUnion(other.keys)
    }
}

struct RepoCleanOptions {
    var showAll = false
    var auto = false
    /// Neither delete, nor ask about deleting, items in pkgs that no pkginfo item refers to
    var skipOrphans = false
    var keep = 2
    var repoURL: String
    var plugin = "FileRepo"
}

struct ItemWithVersion: Hashable {
    var name: String
    var version: String
}

/// Encapsulates our repo cleaning logic
class RepoCleaner {
    var repo: Repo
    var options: RepoCleanOptions
    var errors = [String]()
    var warnings = [String]()
    /// problems deleting items from the repo
    var deletionErrors = [String]()
    // how many items each listing of the repo returned
    var manifestListCount = 0
    var pkgsinfoListCount = 0
    var pkgsListCount = 0
    var manifestItems = Set<String>()
    var manifestItemsWithVersions = Set<ItemWithVersion>()
    var pkginfoDB = PlistDict()
    var referencedPkgs = PkgPathSet()
    var orphanedPkgs = [String]()
    var requiredItems = Set<ItemWithVersion>()
    var pkginfoCount = 0
    var itemsToDelete = [PlistDict]()
    var pkgsToKeep = PkgPathSet()
    /// Set for the analysis done just before deleting, which must not print the whole report again
    var quiet = false
    /// For tests: called just before the repo is analyzed again, to change it in the meantime
    var beforeReverify: (() async -> Void)?

    init(repo: Repo, options: RepoCleanOptions) {
        self.repo = repo
        self.options = options
    }

    /// Orphaned items in pkgs that look like installers
    var orphanedInstallers: [String] {
        return orphanedPkgs.filter { hasValidInstallerItemExt($0) }
    }

    /// Orphaned items in pkgs that don't look like installers: a README, a stray file, ...
    var orphanedOtherFiles: [String] {
        return orphanedPkgs.filter { !hasValidInstallerItemExt($0) }
    }

    /// Prints, unless we're being quiet
    private func say(_ items: Any..., terminator: String = "\n") {
        if !quiet {
            print(items.map { "\($0)" }.joined(separator: " "), terminator: terminator)
        }
    }

    /// Returns count the number of installer and uninstaller pkgs we will
    /// delete and human-readable sizes for the pkginfo items and
    /// pkgs that are to be deleted
    func getItemsToDeleteStats() -> (Int, String, String) {
        var count = 0
        var pkginfoTotalSize = 0
        var pkgTotalSize = 0
        for item in itemsToDelete {
            if let pkginfoSize = item["item_size"] as? Int {
                pkginfoTotalSize += pkginfoSize
            }
            if let pkgPath = item["pkg_path"] as? String,
               !pkgPath.isEmpty,
               !pkgsToKeep.contains(pkgPath)
            {
                count += 1
                if let pkgSize = item["pkg_size"] as? Int {
                    pkgTotalSize += pkgSize
                }
            }
            if let uninstallPkgPath = item["uninstallpkg_path"] as? String,
               !uninstallPkgPath.isEmpty,
               !pkgsToKeep.contains(uninstallPkgPath)
            {
                count += 1
                if let pkgSize = item["uninstallpkg_size"] as? Int {
                    pkgTotalSize += pkgSize
                }
            }
        }
        return (count, humanReadable(pkginfoTotalSize), humanReadable(pkgTotalSize))
    }

    /// Examine all manifests and populate our sets of manifestItems and
    /// manifestItemsWithVersions
    func analyzeManifests() async {
        say("Analyzing manifest files...")
        // look through all manifests for "Foo-1.0" style items
        // we need to note these so the specific referenced version is not
        // deleted
        var manifestsList = [String]()
        do {
            manifestsList = try await repo.list("manifests")
        } catch {
            errors.append("Repo error getting list of manifests: \(error.localizedDescription)")
        }
        manifestListCount = manifestsList.count
        for manifestName in manifestsList {
            var manifest = PlistDict()
            do {
                let data = try await repo.get("manifests/\(manifestName)")
                manifest = try readPlist(fromData: data) as? PlistDict ?? PlistDict()
            } catch {
                errors.append("Unexpected error for \(manifestName): \(error.localizedDescription)")
                continue
            }
            noteItems(inManifest: manifest)
        }
    }

    /// The manifest keys that list items, the same ones the client reads
    static let manifestItemKeys = [
        "managed_installs", "managed_uninstalls", "managed_updates",
        "optional_installs", "optional_uninstalls", "default_installs", "featured_items",
    ]

    /// Notes the items a manifest, or an embedded conditional item, refers to, and then those in
    /// its conditional_items, which the client handles to any depth.
    /// (included_manifests are other manifest files, which we look at anyway.)
    func noteItems(inManifest manifest: PlistDict) {
        for key in Self.manifestItemKeys {
            for item in manifest[key] as? [String] ?? [] {
                let (itemName, itemVers) = nameAndVersion(item, onlySplitOnHyphens: true)
                manifestItems.insert(itemName)
                if !itemVers.isEmpty {
                    manifestItemsWithVersions.insert(ItemWithVersion(name: itemName, version: itemVers))
                }
            }
        }
        for conditionalItem in manifest["conditional_items"] as? [PlistDict] ?? [] {
            noteItems(inManifest: conditionalItem)
        }
    }

    /// Examines all pkginfo files and populates pkginfoDB, requiredItems and pkginfoCount
    func analyzePkgsinfo() async {
        say("Analyzing pkginfo files...")
        var pkgsinfoList = [String]()
        do {
            pkgsinfoList = try await repo.list("pkgsinfo")
        } catch {
            errors.append("Repo error getting list of pkgsinfo: \(error.localizedDescription)")
        }
        pkgsinfoListCount = pkgsinfoList.count
        for pkginfoName in pkgsinfoList {
            let pkginfoIdentifier = "pkgsinfo/\(pkginfoName)"
            var pkginfo = PlistDict()
            var pkginfoSize = 0
            do {
                let data = try await repo.get(pkginfoIdentifier)
                pkginfo = try readPlist(fromData: data) as? PlistDict ?? PlistDict()
                pkginfoSize = data.count
            } catch {
                errors.append("Unexpected error for \(pkginfoName): \(error.localizedDescription)")
                continue
            }
            guard let name = pkginfo["name"] as? String,
                  let version = pkginfo["version"] as? String
            else {
                errors.append("Missing 'name' or 'version' keys in \(pkginfoName)")
                continue
            }
            var pkgPath = pkginfo["installer_item_location"] as? String ?? ""
            let pkgSize = (pkginfo["installer_item_size"] as? Int ?? 0) * 1024
            var uninstallPkgPath = pkginfo["uninstaller_item_location"] as? String ?? ""
            // (an unsafe location is an error, which keeps us from deleting anything)
            var unsafeLocation = false
            for (key, location) in [("installer_item_location", pkgPath), ("uninstaller_item_location", uninstallPkgPath)] {
                if !location.isEmpty, normalizedPkgsItemPath(location) == nil {
                    errors.append("Unsafe \(key) in \(pkginfoName): \(location.debugDescription)")
                    unsafeLocation = true
                }
            }
            if unsafeLocation {
                continue
            }
            // use the names the repo lists the items by, so they can be matched
            pkgPath = normalizedPkgsItemPath(pkgPath) ?? ""
            uninstallPkgPath = normalizedPkgsItemPath(uninstallPkgPath) ?? ""
            let uninstallPkgSize = (pkginfo["uninstaller_item_size"] as? Int ?? 0) * 1024

            if !pkgPath.isEmpty {
                referencedPkgs.insert(pkgPath)
            }
            if !uninstallPkgPath.isEmpty {
                referencedPkgs.insert(uninstallPkgPath)
            }

            // track required items; if these are in "Foo-1.0" format, we need
            // to note these so we don't delete the specific referenced version
            var dependencies = [String]()
            if let requires = pkginfo["requires"] as? [String] {
                dependencies = requires
            } else if let requires = pkginfo["requires"] as? String {
                // deal with case where admin defines a string instead of
                // an array of strings
                dependencies = [requires]
            }
            for dependency in dependencies {
                let (requiredName, requiredVers) = nameAndVersion(dependency, onlySplitOnHyphens: true)
                if !requiredVers.isEmpty {
                    requiredItems.insert(ItemWithVersion(name: requiredName, version: requiredVers))
                }
                // if this item is in a manifest, then anything it requires
                // should be treated as if it, too, is in a manifest.
                if manifestItems.contains(name) {
                    manifestItems.insert(requiredName)
                }
            }

            // now process update_for: if this is an update_for an item that is
            // in manifest_items, it should be treated as if it, too is in a
            // manifest
            var updateItems = [String]()
            if let updateFor = pkginfo["update_for"] as? [String] {
                updateItems = updateFor
            } else if let updateFor = pkginfo["update_for"] as? String {
                // deal with case where admin defines a string instead of
                // an array of strings
                updateItems = [updateFor]
            }
            for updateItem in updateItems {
                let (updateItemName, _) = nameAndVersion(updateItem, onlySplitOnHyphens: true)
                if manifestItems.contains(updateItemName) {
                    manifestItems.insert(name)
                }
            }

            var metakey = ""
            let keysToHash = [
                "name",
                "catalogs",
                "minimum_munki_version",
                "minimum_os_version",
                "maximum_os_version",
                "supported_architectures",
                "installable_condition",
            ]
            for key in keysToHash {
                if let value = pkginfo[key] as? String,
                   !value.isEmpty
                {
                    metakey += "\(key): \(value)\n"
                } else if let value = pkginfo[key] as? [String],
                          !value.isEmpty
                {
                    let joinedValue = value.sorted().joined(separator: ", ")
                    metakey += "\(key): \(joinedValue)\n"
                }
            }
            if (pkginfo["uninstall_method"] as? String ?? "") == "removepackages",
               let receipts = pkginfo["receipts"] as? [PlistDict]
            {
                let pkgIDs = receipts.map {
                    $0["packageid"] as? String ?? ""
                }.filter {
                    !$0.isEmpty
                }
                let joinedValue = pkgIDs.sorted().joined(separator: ", ")
                metakey += "receipts: \(joinedValue)\n"
            }
            metakey = String(metakey.dropLast())
            let itemData: PlistDict = [
                "name": name,
                "version": version,
                "resource_identifier": pkginfoIdentifier,
                "item_size": pkginfoSize,
                "pkg_path": pkgPath,
                "pkg_size": pkgSize,
                "uninstallpkg_path": uninstallPkgPath,
                "uninstallpkg_size": uninstallPkgSize,
            ]
            if !pkginfoDB.keys.contains(metakey) {
                pkginfoDB[metakey] = PlistDict()
            }
            if var metaDict = pkginfoDB[metakey] as? PlistDict {
                if !metaDict.keys.contains(version) {
                    metaDict[version] = [itemData]
                } else if var versionData = metaDict[version] as? [PlistDict] {
                    versionData.append(itemData)
                    metaDict[version] = versionData
                }
                pkginfoDB[metakey] = metaDict
            }
            pkginfoCount += 1
        }
    }

    /// Finds installer items that are not referred to by any pkginfo file
    func findOrphanedPkgs() async {
        say("Analyzing installer items...")
        var pkgsList = [String]()
        do {
            pkgsList = try await repo.list("pkgs")
        } catch {
            errors.append("Repo error getting list of pkgs: \(error.localizedDescription)")
        }
        pkgsListCount = pkgsList.count
        for pkg in pkgsList {
            if !referencedPkgs.contains(pkg) {
                orphanedPkgs.append(pkg)
            }
        }
    }

    /// Using the info on manifests and pkgsinfo, find items to clean up.
    /// Populates itemsToDelete: a list of pkginfo items to remove,
    /// and pkgsToKeep: pkgs (install and uninstall items) that we need
    /// to keep.
    func findCleanupItems() {
        for key in pkginfoDB.keys.sorted() {
            guard let dbItem = pkginfoDB[key] as? PlistDict else {
                continue
            }
            let printThis = options.showAll || dbItem.keys.count > options.keep
            var dbItemKeys = Array(dbItem.keys)
            guard !dbItemKeys.isEmpty,
                  let firstItemList = dbItem[dbItemKeys[0]] as? [PlistDict],
                  !firstItemList.isEmpty,
                  let itemName = firstItemList[0]["name"] as? String
            else {
                continue
            }
            if printThis {
                say(key)
                if !manifestItems.contains(itemName) {
                    say("[not in any manifests]")
                }
                say("versions:")
            }
            // sort dbItemKeys so latest is first
            dbItemKeys.sort {
                MunkiVersion($0) > MunkiVersion($1)
            }
            var index = 0
            for version in dbItemKeys {
                var lineInfo = ""
                index += 1
                let itemList = dbItem[version] as? [PlistDict] ?? []
                if itemList.isEmpty {
                    continue
                }
                let itemName = itemList[0]["name"] as? String ?? "UNKNOWN"
                let itemNameWithVersion = ItemWithVersion(name: itemName, version: version)
                if manifestItemsWithVersions.contains(itemNameWithVersion) {
                    for item in itemList {
                        if let pkgPath = item["pkg_path"] as? String,
                           !pkgPath.isEmpty
                        {
                            pkgsToKeep.insert(pkgPath)
                        }
                        if let uninstallPkgPath = item["uninstallpkg_path"] as? String,
                           !uninstallPkgPath.isEmpty
                        {
                            pkgsToKeep.insert(uninstallPkgPath)
                        }
                    }
                    lineInfo = "(REQUIRED by a manifest)"
                } else if requiredItems.contains(itemNameWithVersion) {
                    for item in itemList {
                        if let pkgPath = item["pkg_path"] as? String,
                           !pkgPath.isEmpty
                        {
                            pkgsToKeep.insert(pkgPath)
                        }
                        if let uninstallPkgPath = item["uninstallpkg_path"] as? String,
                           !uninstallPkgPath.isEmpty
                        {
                            pkgsToKeep.insert(uninstallPkgPath)
                        }
                    }
                    lineInfo = "(REQUIRED by another pkginfo item)"
                } else if index <= options.keep {
                    for item in itemList {
                        if let pkgPath = item["pkg_path"] as? String,
                           !pkgPath.isEmpty
                        {
                            pkgsToKeep.insert(pkgPath)
                        }
                        if let uninstallPkgPath = item["uninstallpkg_path"] as? String,
                           !uninstallPkgPath.isEmpty
                        {
                            pkgsToKeep.insert(uninstallPkgPath)
                        }
                    }
                } else {
                    for item in itemList {
                        itemsToDelete.append(item)
                    }
                    lineInfo = "[to be DELETED]"
                }
                if itemList.count > 1 {
                    lineInfo = "(multiple items share this version number) " + lineInfo
                } else {
                    let resourceIdentifier = itemList[0]["resource_identifier"] as? String ?? "UNKNOWN IDENTIFIER"
                    lineInfo = "(\(resourceIdentifier)) \(lineInfo)"
                }
                if printThis {
                    say("    ", version, lineInfo)
                    if itemList.count > 1 {
                        for item in itemList {
                            let resourceIdentifier = item["resource_identifier"] as? String ?? "UNKNOWN IDENTIFIER"
                            say("    ", String(repeating: " ", count: version.count), terminator: " ")
                            say("(\(resourceIdentifier))")
                        }
                    }
                }
            }
            if printThis {
                say()
            }
        }
        printOrphans()
        /* if printThis {
             print()
         } */

        say("Total pkginfo items:     \(pkginfoCount)")
        say("Item variants:           \(Array(pkginfoDB.keys).count)")
        /* for variant in Array(pkginfoDB.keys).sorted() {
             print(variant)
         } */
        say("pkginfo items to delete: \(itemsToDelete.count)")
        let (pkgCount, pkginfoSize, pkgSize) = getItemsToDeleteStats()
        say("pkgs to delete:          \(pkgCount)")
        say("pkginfo space savings:   \(pkginfoSize)")
        say("pkg space savings:       \(pkgSize)")
        if !orphanedPkgs.isEmpty {
            say("orphaned installer items: \(orphanedInstallers.count) (deleted separately, after asking)")
            say("other files not referred to: \(orphanedOtherFiles.count) (never deleted without being asked about them separately)")
        }
        if !errors.isEmpty, !quiet {
            printStderr("\nErrors encountered when processing repo:\n")
            for error in errors {
                printStderr(error)
            }
        }
    }

    /// Lists the items in pkgs that no pkginfo item refers to
    func printOrphans() {
        if !orphanedInstallers.isEmpty {
            say("The following installer items are not referred to by any pkginfo item:")
            for pkg in orphanedInstallers {
                say("\t\(pkg)")
            }
        }
        if !orphanedOtherFiles.isEmpty {
            say("The following files in pkgs are not referred to by any pkginfo item, and don't look like installer items:")
            for pkg in orphanedOtherFiles {
                say("\t\(pkg)")
            }
        }
    }

    /// Deletes pkginfo items from the repo, and the installer items only they use
    func deleteItems() async {
        // First remove the old pkginfo items. If one can't be removed, it's still in the repo and
        // still refers to its installers, so those must not be removed, even if another pkginfo
        // that is being removed also refers to them (the catalogs would be left with an item
        // whose installer is gone).
        var pkgsStillInUse = pkgsToKeep
        for item in itemsToDelete {
            var removed = false
            if let resourceIdentifier = item["resource_identifier"] as? String {
                print("Removing \(resourceIdentifier)")
                do {
                    try await repo.delete(resourceIdentifier)
                    removed = true
                } catch {
                    let message = "Error deleting \(resourceIdentifier): \(error.localizedDescription)"
                    printStderr(message)
                    deletionErrors.append(message)
                }
            }
            if !removed {
                for key in ["pkg_path", "uninstallpkg_path"] {
                    if let pkgPath = item[key] as? String, !pkgPath.isEmpty {
                        pkgsStillInUse.insert(pkgPath)
                    }
                }
            }
        }
        // then the installers they referred to
        var removedPkgs = Set<String>()
        for item in itemsToDelete {
            for key in ["pkg_path", "uninstallpkg_path"] {
                if let pkgPath = item[key] as? String,
                   !pkgPath.isEmpty,
                   !pkgsStillInUse.contains(pkgPath),
                   !removedPkgs.contains(pkgPath)
                {
                    // (analysis doesn't let unsafe locations through; this is the last line of defense
                    // against deleting something that's not in pkgs)
                    guard normalizedPkgsItemPath(pkgPath) == pkgPath else {
                        let message = "Not deleting unsafe pkg location \(pkgPath.debugDescription)"
                        printStderr(message)
                        deletionErrors.append(message)
                        continue
                    }
                    removedPkgs.insert(pkgPath)
                    let pkgToRemove = "pkgs/" + pkgPath
                    print("Removing \(pkgToRemove)")
                    do {
                        try await repo.delete(pkgToRemove)
                    } catch {
                        let message = "Error deleting \(pkgToRemove): \(error.localizedDescription)"
                        printStderr(message)
                        deletionErrors.append(message)
                    }
                }
            }
        }
    }

    /// Deletes items from pkgs that no pkginfo item refers to
    func deleteOrphans(_ paths: [String]) async {
        for pkg in paths {
            let pkgToRemove = "pkgs/" + pkg
            print("Removing \(pkgToRemove)")
            do {
                try await repo.delete(pkgToRemove)
            } catch {
                let message = "Error deleting \(pkgToRemove): \(error.localizedDescription)"
                printStderr(message)
                deletionErrors.append(message)
            }
        }
    }

    /// Rebuilds our catalogs. Returns true if that went without errors.
    @discardableResult
    func makeCatalogs() async -> Bool {
        let options = MakeCatalogOptions(
            skipPkgCheck: false,
            force: false,
            verbose: false
        )
        do {
            var catalogsmaker = try await CatalogsMaker(repo: repo, options: options)
            await catalogsmaker.makecatalogs()
            if !catalogsmaker.errors.isEmpty {
                print("\nThe following issues occurred while building catalogs:\n")
                for error in catalogsmaker.errors {
                    printStderr(error)
                }
                return false
            }
        } catch {
            printStderr("Error building catalogs: \(error.localizedDescription)")
            return false
        }
        return true
    }

    /// Looks for signs that a listing of the repo didn't show what is really there (a missing or
    /// unreadable directory is listed as empty, with no error). Acting on that would make everything
    /// that's not in the empty listing look unused.
    func checkListings() {
        if pkgsinfoListCount == 0, pkgsListCount > 0 {
            errors.append(
                "Found no pkgsinfo items, but there are \(pkgsListCount) pkgs items. " +
                    "The pkgsinfo directory may be missing or unreadable. Without it, every pkgs item looks unused."
            )
        }
        if manifestListCount == 0, pkgsinfoListCount > 0 {
            warnings.append(
                "Found no manifests. If the manifests directory is missing or unreadable, " +
                    "the item versions that manifests require would not be protected from deletion."
            )
        }
    }

    /// Returns why nothing should be deleted, or nil if it's OK to go ahead.
    /// Anything that went wrong while analyzing the repo is a reason: for example a pkginfo that
    /// couldn't be read is skipped, and then the installer it uses looks unused and would be deleted.
    func reasonNotToDelete() -> String? {
        if !errors.isEmpty {
            return "Not deleting anything, because of the errors listed above. " +
                "A pkginfo or manifest that can't be read hides the items it refers to, " +
                "so items that are still in use could be deleted. Fix the problems and run repoclean again."
        }
        if options.auto, !warnings.isEmpty {
            return "Not deleting anything in --auto mode, because of the warnings listed above. " +
                "Run repoclean without --auto to review them."
        }
        return nil
    }

    /// What the second look at the repo, just before deleting, found
    enum ReverifyResult {
        /// there's a problem, and nothing should be deleted
        case refused
        /// everything we meant to delete is now protected or gone
        case nothingLeft
        /// there is still something to delete (the lists of what to delete are updated)
        case readyToDelete
    }

    /// The two things we delete, one after the other, each after its own confirmation
    enum DeletionStage {
        /// old pkginfo items, and the installers only they use
        case pkginfoItems
        /// items in pkgs that no pkginfo item refers to
        case orphans
    }

    /// The repo can change after we analyze it (an admin edits a manifest while we wait for an answer to
    /// a confirmation prompt, a package is imported while we work), so before deleting anything the
    /// repo is analyzed again. We only delete what both analyses agree on, so anything that has become
    /// protected in the meantime is kept, and anything that has become deletable is left alone, as the
    /// person never saw it. A problem found this time means nothing is deleted.
    func reverifyBeforeDeleting(_ stage: DeletionStage) async -> ReverifyResult {
        if let beforeReverify {
            await beforeReverify()
        }
        print("Checking the repo again before deleting anything...")
        let fresh = RepoCleaner(repo: repo, options: options)
        fresh.quiet = true
        await fresh.analyzeManifests()
        await fresh.analyzePkgsinfo()
        await fresh.findOrphanedPkgs()
        fresh.checkListings()
        fresh.findCleanupItems()
        if !fresh.errors.isEmpty {
            printStderr("\nErrors encountered when checking the repo again:\n")
            for error in fresh.errors {
                printStderr(error)
            }
        }
        for warning in fresh.warnings {
            printStderr("WARNING: \(warning)")
        }
        if let reason = fresh.reasonNotToDelete() {
            printStderr("\n" + reason)
            return .refused
        }

        switch stage {
        case .pkginfoItems:
            // the items both analyses want to delete (with the up to date information about them)
            var freshItems = [String: PlistDict]()
            for item in fresh.itemsToDelete {
                if let identifier = item["resource_identifier"] as? String {
                    freshItems[identifier] = item
                }
            }
            var stillToDelete = [PlistDict]()
            var stillToDeleteIdentifiers = Set<String>()
            for item in itemsToDelete {
                if let identifier = item["resource_identifier"] as? String,
                   let freshItem = freshItems[identifier]
                {
                    stillToDelete.append(freshItem)
                    stillToDeleteIdentifiers.insert(identifier)
                }
            }
            // pkginfo items that are in the repo now and won't be deleted still need their installers
            var keep = pkgsToKeep
            keep.formUnion(fresh.pkgsToKeep)
            for item in fresh.itemsToDelete {
                if let identifier = item["resource_identifier"] as? String,
                   !stillToDeleteIdentifiers.contains(identifier)
                {
                    for key in ["pkg_path", "uninstallpkg_path"] {
                        if let pkgPath = item[key] as? String, !pkgPath.isEmpty {
                            keep.insert(pkgPath)
                        }
                    }
                }
            }
            let keptItemCount = itemsToDelete.count - stillToDelete.count
            if keptItemCount > 0 {
                print("The repo changed while we were working: \(keptItemCount) pkginfo item(s) " +
                    "are no longer to be deleted, and will be kept.")
            }
            itemsToDelete = stillToDelete
            pkgsToKeep = keep
            if itemsToDelete.isEmpty {
                print("There is nothing left to delete.")
                return .nothingLeft
            }
        case .orphans:
            let freshOrphans = Set(fresh.orphanedPkgs)
            let stillOrphaned = orphanedPkgs.filter { freshOrphans.contains($0) }
            let keptCount = orphanedPkgs.count - stillOrphaned.count
            if keptCount > 0 {
                print("The repo changed while we were working: \(keptCount) item(s) in pkgs are " +
                    "no longer orphaned or are gone, and will be kept.")
            }
            orphanedPkgs = stillOrphaned
            if orphanedPkgs.isEmpty {
                print("There is nothing left to delete.")
                return .nothingLeft
            }
        }
        return .readyToDelete
    }

    /// Asks the person a question and returns their answer. Tests replace this.
    var ask: (String) -> String = { question in
        print(question, terminator: "")
        return readLine() ?? ""
    }

    /// Asks a yes or no question, with no as the default
    private func confirm(_ question: String) -> Bool {
        return ask(question + " [y/N] ").lowercased().hasPrefix("y")
    }

    ///  Clean our repo!
    /// Old pkginfo items (and the installers only they use) are deleted first. Then, separately, and after
    /// asking separately, the items in pkgs that no pkginfo item refers to are deleted. Those are the
    /// likeliest to have just been uploaded for a pkginfo item that doesn't exist yet, and the ones that
    /// may not be installers at all, so we ask about the installers and the other files separately,
    /// and never delete other files without being asked (--auto doesn't ask).
    /// With skipOrphans, we don't delete or ask about the items in pkgs that nothing refers to.
    /// Returns true if everything went well: no problems analyzing the repo, nothing we refused to
    /// delete, and no problems deleting items or rebuilding the catalogs afterward.
    func clean() async -> Bool {
        if options.keep < 1 {
            // with 0 or less, even the newest versions of items that no manifest uses would be deleted
            printStderr("ERROR: The number of versions to keep must be at least 1. Not deleting anything.")
            return false
        }
        await analyzeManifests()
        await analyzePkgsinfo()
        await findOrphanedPkgs()
        checkListings()
        findCleanupItems()
        // (the errors found while analyzing the repo were printed by findCleanupItems)
        var succeeded = errors.isEmpty
        if itemsToDelete.isEmpty, options.skipOrphans || orphanedPkgs.isEmpty {
            if options.skipOrphans, !orphanedPkgs.isEmpty {
                print("Skipping the \(orphanedPkgs.count) item(s) in pkgs that nothing refers to (--skip-orphans).")
            }
            return succeeded
        }
        for warning in warnings {
            printStderr("WARNING: \(warning)")
        }
        if let reason = reasonNotToDelete() {
            printStderr("\n" + reason)
            return false
        }

        // first, the old pkginfo items
        if !itemsToDelete.isEmpty {
            print()
            var confirmed = true
            if options.auto {
                print("Auto mode selected, deleting pkginfo items marked as [to be DELETED]")
            } else {
                confirmed = confirm("Delete pkginfo and pkg items marked as [to be DELETED]? WARNING: This action cannot be undone.")
                    && confirm("Are you sure? This action cannot be undone.")
            }
            if confirmed {
                switch await reverifyBeforeDeleting(.pkginfoItems) {
                case .refused:
                    return false
                case .nothingLeft:
                    break
                case .readyToDelete:
                    await deleteItems()
                    if await !makeCatalogs() {
                        succeeded = false
                    }
                }
            }
        }

        // then, separately, what's in pkgs that nothing refers to
        if options.skipOrphans, !orphanedPkgs.isEmpty {
            print()
            print("Skipping the \(orphanedPkgs.count) item(s) in pkgs that nothing refers to (--skip-orphans).")
        } else if !orphanedPkgs.isEmpty {
            var toDelete = [String]()
            print()
            if !orphanedInstallers.isEmpty {
                print("These installer items are not referred to by any pkginfo item:")
                for pkg in orphanedInstallers {
                    print("\t\(pkg)")
                }
                let confirmed = options.auto
                    || confirm("Delete these \(orphanedInstallers.count) orphaned installer item(s)? WARNING: This action cannot be undone.")
                if confirmed {
                    toDelete += orphanedInstallers
                }
            }
            if !orphanedOtherFiles.isEmpty {
                print("These files in pkgs are not referred to by any pkginfo item, and don't look like installer items:")
                for pkg in orphanedOtherFiles {
                    print("\t\(pkg)")
                }
                if options.auto {
                    print("Not deleting these in auto mode; run repoclean without --auto to be asked about them.")
                } else if confirm("Delete these \(orphanedOtherFiles.count) other file(s)? WARNING: This action cannot be undone.") {
                    toDelete += orphanedOtherFiles
                }
            }
            if !toDelete.isEmpty {
                // (this is the analysis that counts: we may have waited a while for the answers)
                let asked = orphanedPkgs
                orphanedPkgs = toDelete
                switch await reverifyBeforeDeleting(.orphans) {
                case .refused:
                    orphanedPkgs = asked
                    return false
                case .nothingLeft:
                    break
                case .readyToDelete:
                    await deleteOrphans(orphanedPkgs)
                }
            }
        }
        if !deletionErrors.isEmpty {
            printStderr("\n\(deletionErrors.count) problem(s) occurred while deleting items from the repo.")
            succeeded = false
        }
        return succeeded
    }
}
