//
//  pkginfolib.swift
//  functions used by makepkginfo to create pkginfo files
//  munki
//
//  Created by Greg Neagle on 7/2/24.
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

// This implementation drops support for:
//   - pkginfo creation for configuration profiles
//   - pkginfo creation for Apple Update Metadata
//   - special handling of Adobe installers

import Foundation

/// Helps us record  information about the environment in which the pkginfo was
/// created so we have a bit of an audit trail. Returns a dictionary.
func pkginfoMetadata() -> PlistDict {
    var metadata = PlistDict()
    metadata["created_by"] = NSUserName()
    metadata["creation_date"] = Date()
    metadata["munki_version"] = getVersion()
    metadata["os_version"] = getOSVersion(onlyMajorMinor: false)
    return metadata
}

/// Gets package metadata for the package at pkgpath.
/// Returns pkginfo
func createPkgInfoFromPkg(_ pkgpath: String,
                          options: PkginfoOptions) throws -> PlistDict
{
    var info = PlistDict()

    if hasValidPackageExt(pkgpath) {
        info = try getPackageMetaData(pkgpath)
        if options.pkg.installerChoices {
            if let installerChoices = getChoiceChangesXML(pkgpath) {
                info["installer_choices_xml"] = installerChoices
            }
        }
        if !pathIsDirectory(pkgpath) {
            // generate and add installer_item_size
            if let attributes = try? FileManager.default.attributesOfItem(atPath: pkgpath) {
                let filesize = (attributes as NSDictionary).fileSize()
                info["installer_item_size"] = Int(filesize / 1024)
            }
            if let hash = sha256hash(file: pkgpath) {
                info["installer_item_hash"] = hash
            } else {
                printStderr("WARNING: Could not read \(pkgpath) to get its hash.")
            }
        }
    }
    return info
}

/// Creates an item for a pkginfo "installs" array
/// Determines if the item is an application, bundle, Info.plist, or a file or
/// directory and gets additional metadata for later comparison.
func createInstallsItem(_ itempath: String) -> PlistDict {
    var info = PlistDict()
    if let plist = getBundleInfo(itempath) {
        if isApplication(itempath) {
            info["type"] = "application"
        } else {
            info["type"] = "bundle"
        }
        for key in ["CFBundleName", "CFBundleIdentifier",
                    "CFBundleShortVersionString", "CFBundleVersion"]
        {
            if let value = plist[key] as? String {
                info[key] = value
            }
        }
        if let minOSVers = plist["LSMinimumSystemVersion"] as? String {
            info["minosversion"] = minOSVers
        } else if let minOSVersByArch = plist["LSMinimumSystemVersionByArchitecture"] as? [String: String] {
            // get the highest/latest of all the minimum os versions
            let minOSVersions = minOSVersByArch.values
            let versions = minOSVersions.map { MunkiVersion($0) }
            if let maxVersion = versions.max() {
                info["minosversion"] = maxVersion.value
            }
        } else if let minSysVers = plist["SystemVersionCheck:MinimumSystemVersion"] as? String {
            info["minosversion"] = minSysVers
        }
    } else if let plist = try? readPlist(fromFile: itempath) as? PlistDict {
        // we must be a plist
        info["type"] = "plist"
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            if let value = plist[key] as? String {
                info[key] = value
            }
        }
    }
    // help the admin by switching to CFBundleVersion if CFBundleShortVersionString
    // value seems invalid
    if let shortVersionString = info["CFBundleShortVersionString"] as? String {
        let shortVersionStringFirst = String(shortVersionString.first ?? "X")
        if !"0123456789".contains(shortVersionStringFirst) {
            if info["CFBundleVersion"] != nil {
                info["version_comparison_key"] = "CFBundleVersion"
            }
        } else {
            info["version_comparison_key"] = "CFBundleShortVersionString"
        }
    } else if info["CFBundleVersion"] != nil {
        info["version_comparison_key"] = "CFBundleVersion"
    }

    if !info.keys.contains("CFBundleShortVersionString"), !info.keys.contains("CFBundleVersion") {
        // no version keys, so must be either a plist without version info
        // or just a simple file or directory
        info["type"] = "file"
        if pathIsRegularFile(itempath) || pathIsSymlink(itempath) {
            if let checksum = md5hash(file: itempath) {
                info["md5checksum"] = checksum
            } else if !pathIsDirectory(itempath, followSymlinks: true) {
                // (leaving the key out; an empty checksum would never match, and the item would
                // always look different from what's installed)
                printStderr("WARNING: Could not read \(itempath) to get its checksum. The 'installs' item will only check that it exists.")
            }
        }
    }
    if !info.isEmpty {
        info["path"] = itempath
    }
    return info
}

/// Makes an "installs" item for each of the paths given with --file that exists.
/// Returns the items, and the paths that don't exist (which are left out).
func createInstallsItems(forFiles files: [String]) -> (items: [PlistDict], missing: [String]) {
    var items = [PlistDict]()
    var missing = [String]()
    for var file in files {
        if file != "/", file.hasSuffix("/") {
            file.removeLast()
        }
        if FileManager.default.fileExists(atPath: file) {
            items.append(createInstallsItem(file))
        } else {
            missing.append(file)
        }
    }
    return (items, missing)
}

/// The warning for a path given with --file that doesn't exist
func missingInstallsItemWarning(_ path: String) -> String {
    return "WARNING: \(path) was given with --file, but it doesn't exist, so it is not in the 'installs' array."
}

/// Returns names of applications found directly inside a directory
func applicationsInDirectory(_ dirpath: String) -> [String] {
    guard let contents = try? FileManager.default.contentsOfDirectory(atPath: dirpath) else {
        return []
    }
    return contents.filter {
        isApplication((dirpath as NSString).appendingPathComponent($0))
    }.sorted()
}

/// Looks for a non-application folder at the root of mountpoint that contains at least one app.
/// Returns the folder name and the sorted list of app names inside it, or nil if not found.
func findFolderWithApps(at mountpoint: String) -> (folderName: String, appNames: [String])? {
    guard let filelist = try? FileManager.default.contentsOfDirectory(atPath: mountpoint) else {
        return nil
    }
    for item in filelist.sorted() {
        let itempath = (mountpoint as NSString).appendingPathComponent(item)
        guard pathIsDirectory(itempath), !isApplication(itempath) else { continue }
        let apps = applicationsInDirectory(itempath)
        if !apps.isEmpty {
            return (item, apps)
        }
    }
    return nil
}

/// Builds pkginfo for a drag-n-drop folder containing one or more applications.
/// The folder is copied to destinationpath (default /Applications) and each app
/// inside it becomes an entry in the installs array.
func createPkgInfoForFolderWithApps(
    _ mountpoint: String,
    folderName: String,
    appNames: [String],
    options: PkginfoOptions
) -> PlistDict {
    var info = PlistDict()
    let destinationpath = options.dmg.destinationpath ?? "/Applications"

    var destFolderName = folderName
    var itemsToCopyItem = PlistDict()
    itemsToCopyItem["source_item"] = folderName
    itemsToCopyItem["destination_path"] = destinationpath
    if let destitemname = options.dmg.destitemname {
        destFolderName = destitemname
        itemsToCopyItem["destination_item"] = destitemname
    }
    if let user = options.dmg.user {
        itemsToCopyItem["user"] = user
    }
    if let group = options.dmg.group {
        itemsToCopyItem["group"] = group
    }
    if let mode = options.dmg.mode {
        itemsToCopyItem["mode"] = mode
    }

    let folderInstallPath = (destinationpath as NSString).appendingPathComponent(destFolderName)
    let folderpath = (mountpoint as NSString).appendingPathComponent(folderName)

    var installsItems = [PlistDict]()
    var highestVersion = MunkiVersion("0.0.0.0.0")
    var highestMinOSVersion: MunkiVersion? = nil

    for appName in appNames {
        let apppath = (folderpath as NSString).appendingPathComponent(appName)
        var installsItem = createInstallsItem(apppath)
        if installsItem.isEmpty {
            continue
        }
        installsItem["path"] = (folderInstallPath as NSString).appendingPathComponent(appName)
        installsItems.append(installsItem)

        let comparisonKey = installsItem["version_comparison_key"] as? String ?? "CFBundleShortVersionString"
        let appVersion = MunkiVersion(installsItem[comparisonKey] as? String ?? "0.0.0.0.0")
        if appVersion > highestVersion {
            highestVersion = appVersion
        }
        if let minOSStr = installsItem["minosversion"] as? String {
            let appMinOS = MunkiVersion(minOSStr)
            if highestMinOSVersion == nil || appMinOS > highestMinOSVersion! {
                highestMinOSVersion = appMinOS
            }
        }
    }

    guard !installsItems.isEmpty else { return info }

    info["name"] = (destFolderName as NSString).deletingPathExtension
    info["version"] = highestVersion.value
    if let highestMinOSVersion {
        info["minimum_os_version"] = highestMinOSVersion.value
    }
    info["installs"] = installsItems
    info["installer_type"] = "copy_from_dmg"
    info["items_to_copy"] = [itemsToCopyItem]
    info["uninstallable"] = true
    info["uninstall_method"] = "remove_copied_items"
    return info
}

/// Processes a drag-n-drop dmg to build pkginfo
func createPkgInfoForDragNDrop(_ mountpoint: String, options: PkginfoOptions) throws -> PlistDict {
    var info = PlistDict()
    var dragNDropItem = ""
    var installsitem = PlistDict()
    if let item = options.dmg.item {
        // (the command line options are checked for this too; this is for anything else that makes options)
        guard isPathInsideDiskImage(item) else {
            throw MunkiError("\(item) is not an item inside the disk image: it can't contain '..'")
        }
        dragNDropItem = item
    } else {
        // no item specified; look for an application at root of mounted dmg
        let filemanager = FileManager.default
        if let filelist = try? filemanager.contentsOfDirectory(atPath: mountpoint) {
            for item in filelist {
                let itempath = (mountpoint as NSString).appendingPathComponent(item)
                if isApplication(itempath) {
                    dragNDropItem = item
                    break
                }
            }
        }
    }

    // If no app found at root and no item explicitly specified, check for a
    // folder containing apps (e.g. folder named "Nuke 17.0v2/" with several .app bundles)
    if dragNDropItem.isEmpty, options.dmg.item == nil {
        if let (folderName, appNames) = findFolderWithApps(at: mountpoint) {
            return createPkgInfoForFolderWithApps(
                mountpoint, folderName: folderName, appNames: appNames, options: options
            )
        }
    }

    // If --item pointed at a folder (not an app), treat it as a folder-with-apps
    if !dragNDropItem.isEmpty {
        var mountpointPattern = mountpoint
        if !mountpointPattern.hasSuffix("/") {
            mountpointPattern += "/"
        }
        var resolvedItem = dragNDropItem
        if resolvedItem.hasPrefix(mountpointPattern) {
            // remove mountpoint sequence to make relative path
            resolvedItem = String(resolvedItem.dropFirst(mountpointPattern.count))
        }
        dragNDropItem = resolvedItem
        // with no name to copy it as, the item would replace the destination folder
        guard !["", "/", "."].contains((resolvedItem as NSString).lastPathComponent) else {
            throw MunkiError("\(options.dmg.item ?? resolvedItem) is not the name of an item on the disk image.")
        }
        let itempath = (mountpoint as NSString).appendingPathComponent(resolvedItem)
        guard pathExists(itempath) else {
            throw MunkiError("\(resolvedItem) not found on disk image.")
        }
        if pathIsDirectory(itempath), !isApplication(itempath) {
            let appNames = applicationsInDirectory(itempath)
            if !appNames.isEmpty {
                return createPkgInfoForFolderWithApps(
                    mountpoint, folderName: resolvedItem, appNames: appNames, options: options
                )
            }
        }
    }

    guard !dragNDropItem.isEmpty else {
        throw MunkiError("No application found on disk image.")
    }

    // continue as copy_from_dmg item
    let itempath = (mountpoint as NSString).appendingPathComponent(dragNDropItem)
    installsitem = createInstallsItem(itempath)

    if !installsitem.isEmpty {
        var itemsToCopyItem = PlistDict()
        var destItem = dragNDropItem
        if let destitemname = options.dmg.destitemname {
            destItem = destitemname
            itemsToCopyItem["destination_item"] = destItem
        }

        let destItemFilename = (destItem as NSString).lastPathComponent
        if let destinationpath = options.dmg.destinationpath {
            installsitem["path"] = (destinationpath as NSString).appendingPathComponent(destItemFilename)
        } else {
            installsitem["path"] = ("/Applications" as NSString).appendingPathComponent(destItemFilename)
        }
        if let name = installsitem["CFBundleName"] as? String {
            info["name"] = name
        } else {
            info["name"] = (dragNDropItem as NSString).deletingPathExtension
        }
        let comparisonKey = installsitem["version_comparison_key"] as? String ?? "CFBundleShortVersionString"
        let version = installsitem[comparisonKey] as? String ?? "0.0.0.0.0"
        if let minOSVers = installsitem["minosversion"] as? String {
            info["minimum_os_version"] = minOSVers
        }
        info["version"] = version
        info["installs"] = [installsitem]
        info["installer_type"] = "copy_from_dmg"
        // build items_to_copy array
        itemsToCopyItem["source_item"] = dragNDropItem
        if let destinationpath = options.dmg.destinationpath {
            itemsToCopyItem["destination_path"] = destinationpath
        } else {
            itemsToCopyItem["destination_path"] = "/Applications"
        }
        if let user = options.dmg.user {
            itemsToCopyItem["user"] = user
        }
        if let group = options.dmg.group {
            itemsToCopyItem["group"] = group
        }
        if let mode = options.dmg.mode {
            itemsToCopyItem["mode"] = mode
        }
        info["items_to_copy"] = [itemsToCopyItem]
        info["uninstallable"] = true
        info["uninstall_method"] = "remove_copied_items"

        // Should we add extra info for a stage_os_installer item?
        if pathIsInstallMacOSApp(itempath),
           options.type.installerType == nil || options.type.installerType == .stage_os_installer
        {
            let additionalInfo = try makeStageOSInstallerPkgInfo(itempath)
            // merge the additionalPkgInfo, giving it priority
            info.merge(additionalInfo) { _, second in second }
        }
    }

    return info
}

/// Mounts a disk image if it's not already mounted
/// Builds pkginfo for the first installer item found at the root level,
/// or a specific one if specified by options.pkgname or options.item
/// Unmounts the disk image if it wasn't already mounted
func createPkgInfoFromDmg(_ dmgpath: String,
                          options: PkginfoOptions) throws -> PlistDict
{
    var info = PlistDict()
    // Use the mount point of the image if it's already mounted (and leave it mounted). We only
    // eject what we mount, so we need to know that from the one look we take at what's mounted.
    // (A listing of what's mounted can leave an image out now and then if other disk image operations
    // are going on at that moment, so before deciding it isn't mounted we look again.)
    var existingMountpoint = mountPointForDiskImage(dmgpath)
    // getting this info sometimes fails when several disk image operations are happening at the
    // same time, so if we get nothing, try again after a short wait
    if existingMountpoint == nil {
        usleep(250_000)
        existingMountpoint = mountPointForDiskImage(dmgpath)
    }
    let wasAlreadyMounted = existingMountpoint != nil
    var mountpoint = ""
    if let existingMountpoint {
        mountpoint = existingMountpoint
    } else {
        do {
            mountpoint = try mountdmg(dmgpath)
        } catch let error as MunkiError {
            throw MunkiError("Could not mount \(dmgpath): \(error.description)")
        }
    }
    guard !mountpoint.isEmpty else {
        throw MunkiError("No mountpoint for \(dmgpath)")
    }
    // eject the dmg when we're done, even if we're leaving because of an error
    defer {
        if !wasAlreadyMounted {
            do {
                try unmountdmg(mountpoint)
            } catch {
                printStderr(error.localizedDescription)
            }
        }
    }
    if let pkgname = options.pkg.pkgname {
        // a package was specified
        let pkgpath = (mountpoint as NSString).appendingPathComponent(pkgname)
        if !hasValidPackageExt(pkgname) {
            throw MunkiError("\(pkgname) is not a package: its name must end in .pkg or .mpkg")
        }
        if !FileManager.default.fileExists(atPath: pkgpath) {
            throw MunkiError("There is no package named \(pkgname) on \(dmgpath)")
        }
        info = try createPkgInfoFromPkg(pkgpath, options: options)
        if info.isEmpty {
            throw MunkiError("\(pkgname) on \(dmgpath) doesn't appear to be a valid installer item.")
        }
        info["package_path"] = pkgname
    } else if options.dmg.item == nil {
        // look for first package at the root of the mounted dmg
        if let filelist = try? FileManager.default.contentsOfDirectory(atPath: mountpoint) {
            for item in filelist {
                if hasValidPackageExt(item) {
                    let pkgpath = (mountpoint as NSString).appendingPathComponent(item)
                    info = try createPkgInfoFromPkg(pkgpath, options: options)
                    break
                }
            }
        }
    }
    if info.isEmpty {
        // maybe this is a drag-n-drop disk image
        do {
            info = try createPkgInfoForDragNDrop(mountpoint, options: options)
        } catch {
            // say why, as that's the most useful thing we know
            let reason = (error as? MunkiError)?.description ?? error.localizedDescription
            throw MunkiError("Could not find a supported installer item in \(dmgpath): \(reason)")
        }
    }
    if !info.isEmpty {
        // generate and add installer_item_size
        if let attributes = try? FileManager.default.attributesOfItem(atPath: dmgpath) {
            let filesize = (attributes as NSDictionary).fileSize()
            info["installer_item_size"] = Int(filesize / 1024)
        }
        if let hash = sha256hash(file: dmgpath) {
            info["installer_item_hash"] = hash
        } else {
            printStderr("WARNING: Could not read \(dmgpath) to get its hash.")
        }
    }
    return info
}

/// Attempt to read a file with the same name as the input string and return its text,
/// otherwise return the input string
func readFileOrString(_ fileNameOrString: String) throws -> String {
    let expandedPath = (fileNameOrString as NSString).expandingTildeInPath
    if !pathExists(expandedPath) {
        return fileNameOrString
    }
    return try fileContents(fileNameOrString)
}

/// Returns the part of `path` below `directory`, or nil if `path` isn't inside it (or is it).
/// Whole path components are compared, so "/repo/pkgs-old/x" is not inside "/repo/pkgs".
func pathRelative(_ path: String, toDirectory directory: String) -> String? {
    let pathComponents = path.split(separator: "/", omittingEmptySubsequences: true)
    let directoryComponents = directory.split(separator: "/", omittingEmptySubsequences: true)
    guard pathComponents.count > directoryComponents.count,
          Array(pathComponents.prefix(directoryComponents.count)) == directoryComponents
    else {
        return nil
    }
    return pathComponents.dropFirst(directoryComponents.count).joined(separator: "/")
}

/// Returns the part of `path` below the closest directory named "pkgs" that contains it, or nil
/// if there isn't one. (The closest, so a repo whose own path has a "pkgs" in it works.)
func pathBelowNearestPkgsDirectory(_ path: String) -> String? {
    let components = path.split(separator: "/", omittingEmptySubsequences: true)
    guard components.count > 1 else { return nil }
    // the last component is the item itself; look at the directories above it, closest first
    for index in stride(from: components.count - 2, through: 0, by: -1) where components[index] == "pkgs" {
        return components.dropFirst(index + 1).joined(separator: "/")
    }
    return nil
}

/// Returns the location to record in a pkginfo for an installer or uninstaller item: the path of the
/// item below the repo's pkgs directory, or just its name if it isn't in one.
/// The pkgs directory is the one in the repo given by `repoURL` if that's a file URL; and otherwise
/// (a repo on a share mounted under /Volumes, a repo that isn't configured, ...) the closest directory
/// above the item that is named "pkgs". Symlinks in the item's directories are resolved to compare
/// the paths, but not the item itself, since a symlink in pkgs is where the repo has it.
func repoPkgPath(_ path: String, repoURL: String? = adminPref("repo_url") as? String) -> String {
    let standardized = ((path as NSString).isAbsolutePath
        ? path
        : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(path) as String)
    let absPath = (standardized as NSString).standardizingPath
    let resolvedParent = ((absPath as NSString).deletingLastPathComponent as NSString).resolvingSymlinksInPath
    let resolvedPath = (resolvedParent as NSString).appendingPathComponent((absPath as NSString).lastPathComponent)
    let itemPaths = [absPath, resolvedPath]

    if let repoURL, let url = URL(string: repoURL), url.scheme == "file" {
        let pkgsDirectory = (url.path as NSString).appendingPathComponent("pkgs")
        let directories = [pkgsDirectory, (pkgsDirectory as NSString).resolvingSymlinksInPath]
        for itemPath in itemPaths {
            for directory in directories {
                if let relative = pathRelative(itemPath, toDirectory: directory) {
                    return relative
                }
            }
        }
    }
    for itemPath in itemPaths {
        if let relative = pathBelowNearestPkgsDirectory(itemPath) {
            return relative
        }
    }
    return (path as NSString).lastPathComponent
}

/// Extract a minimum_os_version from pkginfo installs
func getMinimumOSVersionFromInstallsApps(_ pkginfo: PlistDict) -> String? {
    if let installer_type = pkginfo["installer_type"] as? String,
       installer_type == "stage_os_installer"
    {
        // don't use the app for this
        return nil
    }
    guard let installs = pkginfo["installs"] as? [PlistDict] else {
        // no valid installs array
        return nil
    }
    var minimumOSVersions = [MunkiVersion]()
    for install in installs {
        if let version = install["minosversion"] as? String {
            minimumOSVersions.append(MunkiVersion(version))
        }
    }
    if let pkgInfoMinimumOSVersion = pkginfo["minimum_os_version"] as? String {
        minimumOSVersions.append(MunkiVersion(pkgInfoMinimumOSVersion))
    }
    return minimumOSVersions.max()?.value
}

/// return contents of file at path, expanding tilde as needed
func fileContents(_ path: String) throws -> String {
    let expandedPath = (path as NSString).expandingTildeInPath
    do {
        return try String(contentsOfFile: expandedPath, encoding: .utf8)
    } catch {
        throw MunkiError("Failed to read file \(expandedPath): \(error)")
    }
}

/// return contents of the script at path, or throw an error if it couldn't be run
func scriptContents(_ path: String) throws -> String {
    let script = try fileContents(path)
    if let problem = scriptProblem(script, strict: true) {
        throw MunkiError("\(path) is not a valid script: \(problem)")
    }
    return script
}

/// Returns the minimum Munki version a pkginfo should require, given the one it requires now (if any)
/// and the oldest version that can use what's in it: the current one unless that is older.
func minimumMunkiVersion(atLeast required: String, current: String?) -> String {
    guard let current, MunkiVersion(current) >= MunkiVersion(required) else {
        return required
    }
    return current
}

/// Return a pkginfo dictionary for installeritem
func makepkginfo(_ filepath: String?,
                 options: PkginfoOptions) throws -> PlistDict
{
    var installeritem = filepath ?? ""
    var pkginfo = PlistDict()

    if !installeritem.isEmpty {
        if !FileManager.default.fileExists(atPath: installeritem) {
            throw MunkiError("File \(installeritem) does not exist")
        }

        // is this the mountpoint for a mounted disk image?
        if pathIsVolumeMountPoint(installeritem) {
            // Get the disk image path for the mountpoint
            // and use that instead of the original item
            if let dmgPath = diskImageForMountPoint(installeritem) {
                installeritem = dmgPath
            }
        }

        // is this a disk image?
        if hasValidDiskImageExt(installeritem) {
            pkginfo = try createPkgInfoFromDmg(installeritem, options: options)
            if pkginfo.isEmpty {
                throw MunkiError("Could not find a supported installer item in \(installeritem)")
            }
            if dmgIsWritable(installeritem) {
                // A writable image changes whenever it's mounted, so a hash of it would never match
                // later. Leave it out (a value like "N/A" would just fail clients' integrity checks).
                pkginfo["installer_item_hash"] = nil
                if options.hidden.printWarnings {
                    printStderr("WARNING: \(installeritem) is a writable disk image. Checksum verification is not supported.")
                }
            }
            // is this a package?
        } else if hasValidPackageExt(installeritem) {
            if let installerTypeRequested = options.type.installerType, options.hidden.printWarnings {
                printStderr("WARNING: installer_type requested is \(installerTypeRequested.rawValue). Provided installer item appears to be an Apple pkg.")
            }
            pkginfo = try createPkgInfoFromPkg(installeritem, options: options)
            if pkginfo.isEmpty {
                throw MunkiError("\(installeritem) doesn't appear to be a valid installer item.")
            }
            if pathIsDirectory(installeritem), options.hidden.printWarnings {
                printStderr("WARNING: \(installeritem) is a bundle-style package!\nTo use it with Munki, you should encapsulate it in a disk image.")
            }
        } else {
            throw MunkiError("\(installeritem) is not a supported installer item!")
        }
        pkginfo["installer_item_location"] = repoPkgPath(installeritem)

        if let uninstalleritem = options.pkg.uninstalleritem {
            pkginfo["uninstallable"] = true
            pkginfo["uninstall_method"] = "uninstall_package"
            // uninstall_package is new in Munki 6.2, so older clients can't use this pkginfo
            pkginfo["minimum_munki_version"] = minimumMunkiVersion(
                atLeast: "6.2", current: pkginfo["minimum_munki_version"] as? String
            )
            if !FileManager.default.fileExists(atPath: uninstalleritem) {
                throw MunkiError("No uninstaller item at \(uninstalleritem)")
            }
            pkginfo["uninstaller_item_location"] = repoPkgPath(uninstalleritem)

            if let hash = sha256hash(file: uninstalleritem) {
                pkginfo["uninstaller_item_hash"] = hash
            } else {
                printStderr("WARNING: Could not read \(uninstalleritem) to get its hash.")
            }
            if let attributes = try? FileManager.default.attributesOfItem(atPath: uninstalleritem) {
                let filesize = (attributes as NSDictionary).fileSize()
                pkginfo["uninstaller_item_size"] = Int(filesize / 1024)
            }
        }

        // No uninstall method yet?
        // if we have receipts, assume we can uninstall using them
        if !pkginfo.keys.contains("uninstall_method") {
            if let receipts = pkginfo["receipts"] as? [PlistDict] {
                if !receipts.isEmpty {
                    pkginfo["uninstallable"] = true
                    pkginfo["uninstall_method"] = "removepackages"
                }
            }
        }

    } else {
        // no installer item
        if options.type.nopkg {
            pkginfo["installer_type"] = "nopkg"
        }
    }

    if !options.other.catalog.isEmpty {
        pkginfo["catalogs"] = options.other.catalog
    }
    if let description = options.override.description {
        pkginfo["description"] = try readFileOrString(description)
    }
    if let displayname = options.override.displayname {
        pkginfo["display_name"] = displayname
    }
    if let name = options.override.name {
        pkginfo["name"] = name
    }
    if let version = options.override.pkgvers {
        pkginfo["version"] = version
    }
    if let category = options.other.category {
        pkginfo["category"] = category
    }
    if let developer = options.other.developer {
        pkginfo["developer"] = developer
    }
    if let iconName = options.other.iconName {
        pkginfo["icon_name"] = iconName
    }

    // process items for installs array
    let (installs, missingFiles) = createInstallsItems(forFiles: options.installs.file)
    for file in missingFiles {
        printStderr(missingInstallsItemWarning(file))
    }
    if !installs.isEmpty {
        pkginfo["installs"] = installs
    }

    // use apps in installs list to figure out a minimum os version
    if let minimumOSVersion = getMinimumOSVersionFromInstallsApps(pkginfo) {
        pkginfo["minimum_os_version"] = minimumOSVersion
    }

    // add pkginfo scripts if specified
    if let installcheckScript = options.script.installcheckScript {
        pkginfo["installcheck_script"] = try scriptContents(installcheckScript)
    }
    if let uninstallcheckScript = options.script.uninstallcheckScript {
        pkginfo["uninstallcheck_script"] = try scriptContents(uninstallcheckScript)
    }
    if let postinstallScript = options.script.postinstallScript {
        pkginfo["postinstall_script"] = try scriptContents(postinstallScript)
    }
    if let preinstallScript = options.script.preinstallScript {
        pkginfo["preinstall_script"] = try scriptContents(preinstallScript)
    }
    if let postuninstallScript = options.script.postuninstallScript {
        pkginfo["postuninstall_script"] = try scriptContents(postuninstallScript)
    }
    if let preuninstallScript = options.script.preuninstallScript {
        pkginfo["preuninstall_script"] = try scriptContents(preuninstallScript)
    }
    if let uninstallScript = options.script.uninstallScript {
        pkginfo["uninstall_script"] = try scriptContents(uninstallScript)
        pkginfo["uninstall_method"] = "uninstall_script"
        pkginfo["uninstallable"] = true
    }
    if let versionScript = options.script.versionScript {
        pkginfo["version_script"] = try scriptContents(versionScript)
    }
    // more options and pkginfo bits
    if !installeritem.isEmpty || options.type.nopkg {
        pkginfo["_metadata"] = pkginfoMetadata()
        pkginfo["autoremove"] = options.other.autoremove
        if pkginfo["catalogs"] == nil {
            pkginfo["catalogs"] = ["testing"]
        }
    }
    if let minimumMunkiVersion = options.other.minimumMunkiVersion {
        pkginfo["minimum_munki_version"] = minimumMunkiVersion
    }
    if options.other.onDemand {
        pkginfo["OnDemand"] = true
    }
    if options.force.unattendedInstall {
        pkginfo["unattended_install"] = true
    }
    if options.force.unattendedUninstall {
        pkginfo["unattended_uninstall"] = true
    }
    if let minimumOSVersion = options.other.minimumOSVersion {
        pkginfo["minimum_os_version"] = minimumOSVersion
    }
    if let maximumOSVersion = options.other.maximumOSVersion {
        pkginfo["maximum_os_version"] = maximumOSVersion
    }
    if !options.other.supportedArchitectures.isEmpty {
        // (each architecture once, in the order given, even if it was specified more than once)
        var seen = Set<SupportedArchitecture>()
        let rawValues = options.other.supportedArchitectures.filter { seen.insert($0).inserted }.map(\.rawValue)
        pkginfo["supported_architectures"] = rawValues
    }
    if let forceInstallAfterDate = options.force.forceInstallAfterDate,
       let date = ISO8601DateFormatter().date(from: forceInstallAfterDate)
    {
        pkginfo["force_install_after_date"] = date
    }
    if let deployment = try options.deployment.pkginfoValue() {
        pkginfo["deployment"] = deployment
    }
    if let restartAction = options.override.restartAction {
        pkginfo["RestartAction"] = restartAction.rawValue
    }
    if let restartActionForUninstall = options.override.restartActionForUninstall {
        pkginfo["RestartActionForUninstall"] = restartActionForUninstall.rawValue
    }
    if let downloadOnLowData = options.other.downloadOnLowData {
        pkginfo["download_on_low_data"] = downloadOnLowData.rawValue
    }
    if !options.other.updateFor.isEmpty {
        pkginfo["update_for"] = options.other.updateFor
    }
    if !options.other.requires.isEmpty {
        pkginfo["requires"] = options.other.requires
    }
    if !options.other.blockingApplication.isEmpty {
        pkginfo["blocking_applications"] = options.other.blockingApplication
    }
    if let uninstallMethod = options.override.uninstallMethod {
        pkginfo["uninstall_method"] = uninstallMethod
        pkginfo["uninstallable"] = true
    }
    if !options.pkg.installerEnvironment.isEmpty {
        pkginfo["installer_environment"] = options.pkg.installerEnvironmentDict
    }
    if let notes = options.other.notes {
        pkginfo["notes"] = try readFileOrString(notes)
    }

    return pkginfo
}

/// prints a warning to stdout if the pkginfo lack info needed to determine if an item is installed
func warnIfNoValidInstallsCriteria(_ pkginfo: PlistDict) {
    if pkginfo["OnDemand"] as? Bool == true ||
        !(pkginfo["installcheck_script"] as? String ?? "").isEmpty ||
        !(pkginfo["version_script"] as? String ?? "").isEmpty ||
        !(pkginfo["installs"] as? [PlistDict] ?? []).isEmpty ||
        !(pkginfo["receipts"] as? [PlistDict] ?? []).isEmpty
    {
        return
    }
    let name = pkginfo["name"] as? String ?? "UNKNOWN"
    printStderr(
        """

        WARNING: pkginfo for \(name) contains no installation check info!
            No useful receipts were detected, and no 'installs' items were provided.
            If you do not add an 'installs' item, a version_script, or an installcheck_script,
            Munki will have no way to determine the item's installation state.
            This can result in repeated installation attempts or failure to
            attempt installation at all.

        """
    )
}
