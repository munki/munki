//
//  munkiimport.swift
//  munki
//
//  Created by Greg Neagle on 7/12/24.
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

@main
struct MunkiImport: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "munkiimport",
        abstract: "Imports an item into a Munki repo"
    )

    @OptionGroup(title: "MunkiImport Options")
    var munkiImportOptions: MunkiImportOptions

    @OptionGroup(title: "Pkginfo Override Options")
    var overrideOptions: OverrideOptions

    @OptionGroup(title: "Script Options")
    var scriptOptions: ScriptOptions

    @OptionGroup(title: "Drag-n-drop Disk Image Options")
    var dmgOptions: DragNDropOptions

    @OptionGroup(title: "Installer Package Options")
    var packageOptions: ApplePackageOptions

    @OptionGroup(title: "Forced/Unattended Options")
    var unattendedOptions: UnattendedInstallOptions

    @OptionGroup(title: "Deployment Options")
    var deploymentOptions: DeploymentOptions

    @OptionGroup(title: "Generating 'installs' Items")
    var installsOptions: GeneratingInstallsOptions

    @OptionGroup(title: "Installer Types")
    var installerTypeOptions: InstallerTypeOptions

    @OptionGroup(title: "Additional Options")
    var additionalOptions: AdditionalPkginfoOptions

    @OptionGroup(visibility: .private)
    var hiddenOptions: HiddenPkginfoOptions

    @Argument(help: ArgumentHelp(
        "Path to installer item (package or disk image).",
        valueName: "installer-item"
    ))
    var installerItem = ""

    mutating func validate() throws {
        if munkiImportOptions.version {
            return
        }

        if munkiImportOptions.configure {
            return
        }

        // validate repoURL
        if munkiImportOptions.repoURL == nil {
            munkiImportOptions.repoURL = adminPref("repo_url") as? String? ?? nil
        }
        if munkiImportOptions.repoURL == nil ||
            munkiImportOptions.repoURL == ""
        {
            throw ValidationError("No repo URL found. Please run this tool with the --configure option, or use the --repo-url option.")
        }

        // validate installerItem
        if installerItem.isEmpty {
            throw ValidationError("Missing expected argument '<installer-item>'")
        }
        if installerItem.last == "/" {
            installerItem.removeLast()
        }
        if !hasValidInstallerItemExt(installerItem),
           !isApplication(installerItem)
        {
            throw ValidationError("Installer item '\(installerItem)' does not appear to be of a supported type.")
        }
        if hasValidDiskImageExt(installerItem),
           pathIsDirectory(installerItem)
        {
            // a directory named with .dmg or .iso extension. Let"s bail
            throw ValidationError("Installer item '\(installerItem)' does not appear to be of a supported type.")
        }
        if !FileManager.default.fileExists(atPath: installerItem) {
            throw ValidationError("Installer item '\(installerItem)' does not exist!")
        }
    }

    mutating func run() async throws {
        if munkiImportOptions.version {
            print(getVersion())
            return
        }

        // install handlers for SIGINT and SIGTERM
        let sigintSrc = installSignalHandler(SIGINT, cleanUpFunction: cleanupReadline)
        sigintSrc.activate()
        let sigtermSrc = installSignalHandler(SIGTERM, cleanUpFunction: cleanupReadline)
        sigtermSrc.activate()

        // No matter how we exit this function,
        // clean up our temp dir which might contain dmgs we built
        defer {
            TempDir.shared.cleanUp()
        }

        if munkiImportOptions.configure {
            let promptList = [
                ("repo_url", "Repo URL (example: afp://munki.example.com/repo)"),
                ("pkginfo_extension", "pkginfo extension (Example: .plist)"),
                ("editor", "pkginfo editor (examples: /usr/bin/vi or TextMate.app; leave empty to not open an editor after import)"),
                ("default_catalog", "Default catalog to use (example: testing)"),
                ("plugin", "Repo access plugin (defaults to FileRepo)"),
            ]
            configure(promptList: promptList)
            return
        }

        var pkginfoOptions = PkginfoOptions(
            override: overrideOptions,
            script: scriptOptions,
            dmg: dmgOptions,
            pkg: packageOptions,
            force: unattendedOptions,
            deployment: deploymentOptions,
            installs: installsOptions,
            type: installerTypeOptions,
            other: additionalOptions,
            hidden: hiddenOptions
        )

        if pathIsDirectory(installerItem) {
            let dmgPath = makeDmg(installerItem)
            if !dmgPath.isEmpty {
                installerItem = dmgPath
            } else {
                printStderr("Could not convert \(installerItem) to a disk image.")
                throw ExitCode(-1)
            }
        }

        if let uninstallerItem = pkginfoOptions.pkg.uninstalleritem,
           pathIsDirectory(uninstallerItem)
        {
            let dmgPath = makeDmg(uninstallerItem)
            if !dmgPath.isEmpty {
                pkginfoOptions.pkg.uninstalleritem = dmgPath
            } else {
                printStderr("Could not convert \(uninstallerItem) to a disk image.")
                throw ExitCode(-1)
            }
        }

        guard let repoURL = munkiImportOptions.repoURL,
              let plugin = munkiImportOptions.plugin
        else {
            // won't happen because we validated it earlier
            throw ExitCode(1)
        }

        // make a pkginfo
        print("Analyzing installer item...")
        var pkginfo: PlistDict
        do {
            pkginfo = try makepkginfo(installerItem, options: pkginfoOptions)
        } catch let error as MunkiError {
            printStderr("ERROR: \(error.description)")
            throw ExitCode(-1)
        } catch {
            printStderr("Unexpected error: \(type(of: error))")
            printStderr(error)
            throw ExitCode(-1)
        }

        // connect to the repo
        var repo: Repo
        do {
            repo = try repoConnect(url: repoURL, plugin: plugin)
        } catch let error as MunkiError {
            printStderr("Repo connection error: \(error.description)")
            throw ExitCode(-1)
        }

        if !munkiImportOptions.nointeractive {
            // try to find existing pkginfo items that match this one
            if let matchingPkgInfo = await findMatchingPkginfo(repo, pkginfo) {
                var exactMatch = false
                if let matchingItemHash = matchingPkgInfo["installer_item_hash"] as? String,
                   let ourItemHash = pkginfo["installer_item_hash"] as? String,
                   matchingItemHash == ourItemHash
                {
                    exactMatch = true
                    print("***This item is identical to an existing item in the repo***:")
                } else {
                    print("This item is similar to an existing item in the repo:")
                }
                let fields = [
                    ("Item name", "name"),
                    ("Display name", "display_name"),
                    ("Description", "description"),
                    ("Version", "version"),
                    ("Installer item path", "installer_item_location"),
                ]
                for (name, key) in fields {
                    if let value = matchingPkgInfo[key] as? String {
                        print("\(leftPad(name, 21)): \(value)")
                    }
                }
                print()
                if exactMatch {
                    print("Import this item anyway? [y/N] ", terminator: "")
                    // anything other than yes (including end of input) means no
                    guard let answer = readLine(),
                          answer.lowercased().hasPrefix("y")
                    else {
                        return
                    }
                }
                print("Use existing item as a template? [y/N] ", terminator: "")
                if let answer = readLine(),
                   answer.lowercased().hasPrefix("y")
                {
                    // copy some info from the matchingPkgInfo
                    if let matchingDisplayName = matchingPkgInfo["display_name"] as? String {
                        pkginfo["display_name"] = matchingDisplayName
                    } else if pkginfo["display_name"] == nil {
                        pkginfo["display_name"] = matchingPkgInfo["name"]
                    }
                    if pkginfo["description"] == nil {
                        pkginfo["description"] = matchingPkgInfo["description"]
                    }
                    // if a subdirectory hasn't been specified, use the same one as the
                    // matching pkginfo
                    if munkiImportOptions.subdirectory == nil,
                       let matchingInstallLocation = matchingPkgInfo["installer_item_location"] as? String
                    {
                        munkiImportOptions.subdirectory = (matchingInstallLocation as NSString).deletingLastPathComponent
                    }
                    for (key, kind) in [
                        ("name", "String"),
                        ("blocking_applications", "StringArray"),
                        ("unattended_install", "Bool"),
                        ("unattended_uninstall", "Bool"),
                        ("requires", "StringArray"),
                        ("update_for", "StringArray"),
                        ("category", "String"),
                        ("developer", "String"),
                        ("icon_name", "String"),
                        ("unused_software_removal_info", "Dict"),
                        ("localized_strings", "Dict"),
                        ("featured", "Bool"),
                    ] {
                        if let matchingKeyValue = matchingPkgInfo[key] {
                            switch kind {
                            // TODO: add more cases in the future
                            case "Bool":
                                let value = String(matchingKeyValue as? Bool ?? false).capitalized
                                print("Copying \(key): \(value)")
                            default:
                                print("Copying \(key): \(matchingKeyValue)")
                            }
                            pkginfo[key] = matchingKeyValue
                        }
                    }
                }
            }
            // now let user do some basic editing
            let editfields = [
                ("Item name", "name", "String"),
                ("Display name", "display_name", "String"),
                ("Description", "description", "String"),
                ("Version", "version", "String"),
                ("Category", "category", "String"),
                ("Developer", "developer", "String"),
                ("Unattended install", "unattended_install", "Bool"),
                ("Unattended uninstall", "unattended_uninstall", "Bool"),
            ]
            for (name, key, kind) in editfields {
                let prompt = leftPad(name, 20) + ": "
                var defaultValue = ""
                if kind == "Bool" {
                    defaultValue = String(pkginfo[key] as? Bool ?? false).capitalized
                } else {
                    defaultValue = pkginfo[key] as? String ?? ""
                }
                if let newValue = getInput(prompt: prompt, defaultText: defaultValue) {
                    if kind == "Bool" {
                        let value = newValue.trimmingCharacters(in: .whitespaces).lowercased()
                        pkginfo[key] = value.hasPrefix("t") || value.hasPrefix("y")
                    } else {
                        pkginfo[key] = newValue
                    }
                }
            }
            // special handling for catalogs
            let prompt = leftPad("Catalogs", 20) + ": "
            let catalogs = pkginfo["catalogs"] as? [String] ?? ["testing"]
            let defaultValue = catalogs.joined(separator: ",")
            if let newValue = getInput(prompt: prompt, defaultText: defaultValue) {
                pkginfo["catalogs"] = newValue.components(separatedBy: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
            }
            // warn if no 'is installed' criteria
            warnIfNoValidInstallsCriteria(pkginfo)

            // Confirm import post-edit
            print("\nImport this item? [y/N] ", terminator: "")
            // anything other than yes (including end of input) means no
            guard let answer = readLine(),
                  answer.lowercased().hasPrefix("y")
            else {
                return
            }
            // adjust subdir if needed
            if munkiImportOptions.subdirectory == nil,
               let filerepo = repo as? FileRepo
            {
                let repoPkgsDir = (filerepo.root as NSString).appendingPathComponent("pkgs") + "/"
                let installerItemAbsPath = getAbsolutePath(installerItem)
                if installerItemAbsPath.hasPrefix(repoPkgsDir) {
                    // super special case:
                    // We're using a file repo and the item being "imported"
                    // is actually already in the repo -- we're just creating
                    // a pkginfo item and copying it to the repo.
                    // In this case, we want to use the same subdirectory for
                    // the pkginfo that corresponds to the one the pkg is
                    // already in.
                    // We aren't handling the case of alternate implementations
                    // of FileRepo-like repos.
                    let installerItemDirPath = (installerItemAbsPath as NSString).deletingLastPathComponent
                    // (if the item is directly in the pkgs directory, the dir path is
                    // shorter than repoPkgsDir and this gives an empty subdirectory)
                    munkiImportOptions.subdirectory = String(installerItemDirPath.dropFirst(repoPkgsDir.count))
                }
            }
            guard let selectedSubdirectory = await promptForSubdirectory(repo, munkiImportOptions.subdirectory) else {
                // input ended before we got an answer; don't import without one
                print()
                printStderr("No subdirectory selected. Nothing was imported.")
                throw ExitCode(1)
            }
            munkiImportOptions.subdirectory = selectedSubdirectory
        }
        // make sure we have usable values before we start uploading anything
        if let reason = invalidPkginfoNameOrVersionReason(pkginfo) {
            printStderr("ERROR: \(reason). Nothing was imported.")
            throw ExitCode(1)
        }
        if let subdirectory = munkiImportOptions.subdirectory,
           let reason = invalidSubdirectoryReason(subdirectory)
        {
            printStderr("ERROR: \(reason). Nothing was imported.")
            throw ExitCode(1)
        }
        // if we have an icon, upload it
        if let iconPath = munkiImportOptions.iconPath,
           let name = pkginfo["name"] as? String
        {
            do {
                _ = try await convertAndInstallIcon(repo, name: name, iconPath: iconPath)
            } catch let error as MunkiError {
                printStderr("Error importing \(iconPath): \(error.description)")
            }
        } else if !munkiImportOptions.extractIcon,
                  !munkiImportOptions.nointeractive,
                  await !iconIsInRepo(repo, pkginfo: pkginfo)
        {
            print("No existing product icon found.")
            print("Attempt to create a product icon? [y/N] ", terminator: "")
            if let answer = readLine(),
               answer.lowercased().hasPrefix("y")
            {
                munkiImportOptions.extractIcon = true
            }
        }
        if munkiImportOptions.extractIcon {
            print("Attempting to extract and upload icon...")
            do {
                let importedPaths = try await extractAndCopyIcon(repo, installerItem: installerItem, pkginfo: pkginfo)
                if !importedPaths.isEmpty {
                    print("Imported " + importedPaths.joined(separator: ", "))
                } else {
                    print("No icons found for import.")
                }
            } catch let error as MunkiError {
                printStderr("Error importing icons: \(error.description)")
            } catch {
                printStderr("Error importing icons: \(error)")
            }
        }
        // copy the installerItem to the repo
        var uploadedPkgPath = ""
        let subdir = munkiImportOptions.subdirectory ?? ""
        do {
            let installerItemName = (installerItem as NSString).lastPathComponent
            print("Copying \(installerItemName) to repo...")
            let version = pkginfo["version"] as? String ?? "UNKNOWN"
            uploadedPkgPath = try await copyInstallerItemToRepo(repo, itempath: installerItem, version: version, subdirectory: subdir)
            print("Copied \(installerItemName) to \(uploadedPkgPath).")
        } catch let error as MunkiError {
            printStderr("Error importing \(installerItem): \(error.description)")
            throw ExitCode(-1)
        } catch {
            printStderr("Error importing \(installerItem): \(error)")
            throw ExitCode(-1)
        }
        // adjust the pkginfo installer_item_location with actual location/identifier
        pkginfo["installer_item_location"] = (uploadedPkgPath as NSString).pathComponents[1...].joined(separator: "/")
        // If there's an uninstaller_item, upload that
        if let uninstallerItem = pkginfoOptions.pkg.uninstalleritem {
            do {
                let uninstallerItemName = (uninstallerItem as NSString).lastPathComponent
                print("Copying \(uninstallerItemName) to repo...")
                let version = pkginfo["version"] as? String ?? "UNKNOWN"
                uploadedPkgPath = try await copyInstallerItemToRepo(repo, itempath: uninstallerItem, version: version, subdirectory: subdir)
                print("Copied \(uninstallerItemName) to \(uploadedPkgPath).")
            } catch let error as MunkiError {
                printStderr("Error importing \(uninstallerItem): \(error.description)")
                throw ExitCode(-1)
            } catch {
                printStderr("Error importing \(uninstallerItem): \(error)")
                throw ExitCode(-1)
            }
            // adjust the pkginfo uninstaller_item_location with actual location/identifier
            pkginfo["uninstaller_item_location"] = (uploadedPkgPath as NSString).pathComponents[1...].joined(separator: "/")
        }
        // One last chance to edit the pkginfo
        if !munkiImportOptions.nointeractive {
            pkginfo = editPkgInfoInExternalEditor(pkginfo)
            // the edits might have broken something we depend on to name files in the repo
            while let reason = invalidPkginfoNameOrVersionReason(pkginfo) {
                printStderr("ERROR: \(reason).")
                print("Edit pkginfo again? [y/N]: ", terminator: "")
                guard let answer = readLine(),
                      answer.lowercased().hasPrefix("y")
                else {
                    printStderr("The pkginfo was not saved. Note: the installer item has already been copied to the repo.")
                    throw ExitCode(1)
                }
                pkginfo = editPkgInfoInExternalEditor(pkginfo, askFirst: false)
            }
        }
        // Now upload pkginfo
        var pkginfoPath = ""
        do {
            pkginfoPath = try await copyPkgInfoToRepo(repo, pkginfo: pkginfo, subdirectory: subdir)
            print("Saved pkginfo to \(pkginfoPath).")

            // rebuild catalogs if --rebuild-catalogs was specified
            if munkiImportOptions.rebuildCatalogs {
                print("Rebuilding catalogs...")
                try await performCatalogRebuild(repo: repo)
            } else if !munkiImportOptions.nointeractive {
                // rebuild catalogs if interative mode and users responds y/yes
                print("Rebuild catalogs? [y/N] ", terminator: "")
                if let answer = readLine(),
                   answer.lowercased().hasPrefix("y")
                {
                    try await performCatalogRebuild(repo: repo)
                }
            }
        }
    }
}

private func performCatalogRebuild(repo: Repo) async throws {
    let makecatalogOptions = MakeCatalogOptions()
    var catalogsmaker = try await CatalogsMaker(repo: repo, options: makecatalogOptions)
    await catalogsmaker.makecatalogs()
    if !catalogsmaker.errors.isEmpty {
        for error in catalogsmaker.errors {
            printStderr(error)
        }
    }
}
