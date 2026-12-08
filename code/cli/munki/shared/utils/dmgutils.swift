//
//  dmgutils.swift
//  munki
//
//  Created by Greg Neagle on 6/30/24.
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

/// Generalized helper for calling either `hdiutil` or `diskutil` and getting plist dictionary data back
func diskImageToolData(_ tool: String, arguments: [String], stdIn: String = "") throws -> PlistDict {
    var args = arguments
    if tool == "/usr/bin/hdiutil", !args.contains("-plist") {
        args.append("-plist")
    }
    if tool == "/usr/sbin/diskutil", !args.contains("--plist") {
        args.append("--plist")
    }
    let results = runCLI(tool, arguments: args, stdIn: stdIn)
    if results.exitcode != 0 {
        throw MunkiError("\(pathBaseName(tool)) error \(results.error) with arguments \(arguments)")
    }
    let (plistStr, _) = parseFirstPlist(fromString: results.output)
    if !plistStr.isEmpty {
        do {
            if let plist = try readPlist(fromString: plistStr) as? PlistDict {
                return plist
            }
        } catch {
            throw MunkiError("\(pathBaseName(tool)) error with arguments \(arguments): could not parse plist output")
        }
    }
    return PlistDict()
}

/// Runs an hdiutil command on a dmg and attempts to return a plist data structure
func hdiutilData(arguments: [String], stdIn: String = "") throws -> PlistDict {
    return try diskImageToolData("/usr/bin/hdiutil", arguments: arguments, stdIn: stdIn)
}

/// Runs a diskutil command on a dmg and attempts to return a plist data structure
func diskutilData(arguments: [String], stdIn: String = "") throws -> PlistDict {
    return try diskImageToolData("/usr/sbin/diskutil", arguments: arguments, stdIn: stdIn)
}

/// Attempts to determine if the given disk image is writable
func dmgIsWritable(_ dmgPath: String) -> Bool {
    let imageInfo: PlistDict? = if #available(macOS 27, *) {
        try? diskutilData(arguments: ["image", "info", dmgPath])
    } else {
        try? hdiutilData(arguments: ["imageinfo", dmgPath])
    }
    // Important! `hdiutil imageinfo` and `diskutil image info` do not return the same
    // infomation. key names can be different, and the returned values for these keys
    // may also differ
    if let imageInfo {
        // key from `diskutil image info` is "Image Format";
        // key from `hdiutil imageinfo` is "Format"
        if let format = imageInfo["Image Format"] as? String ?? imageInfo["Format"] as? String,
           ["UDSB", "UDSP", "UDRW", "RdWr"].contains(format)
        {
            return true
        }
        if let formatDescription = imageInfo["Format Description"] as? String {
            return formatDescription.lowercased().contains("read-write")
        }
    }
    return false
}

/// Returns true if dmg has a Software License Agreement.
/// These dmgs normally cannot be attached without user intervention
func dmgHasSLA(_ dmgPath: String) -> Bool {
    // we must explicitly call `hdiutil imageinfo` since `diskutil image info`
    // does not return info about SLA/EULA (and actually requires you agree to the SLA)
    guard let imageInfo = try? hdiutilData(arguments: ["imageinfo", dmgPath]) else { return false }
    if let properties = imageInfo["Properties"] as? PlistDict,
       let hasSLA = properties["Software License Agreement"] as? Bool
    {
        return hasSLA
    }
    return false
}

/// Runs hdiutil info on a dmg and returns a plist data structure
/// NOTE: hdiutil info is _not_ deprecated in macOS 27
func hdiutilInfo() throws -> PlistDict {
    return try hdiutilData(arguments: ["info"])
}

/// Returns a boolean to indicate if path is a mountpoint for a disk image
func pathIsVolumeMountPoint(_ path: String) -> Bool {
    guard let info = try? hdiutilInfo() else { return false }
    if let images = info["images"] as? [PlistDict] {
        // "images" is an array of dicts
        for image in images {
            if let systemEntities = image["system-entities"] as? [PlistDict] {
                // "system-entities" is an array of dicts
                for entity in systemEntities {
                    if let mountpoint = entity["mount-point"] as? String {
                        // there's a mount-point for this!
                        if path == mountpoint {
                            // our path is this mountpoint
                            return true
                        }
                    }
                }
            }
        }
    }
    return false
}

/// Attempts to find the path to a dmg for a given mount point
func diskImageForMountPoint(_ path: String) -> String? {
    guard let info = try? hdiutilInfo() else { return nil }
    if let images = info["images"] as? [PlistDict] {
        // "images" is an array of dicts
        for image in images {
            if let imagePath = image["image-path"] as? String,
               let systemEntities = image["system-entities"] as? [PlistDict]
            {
                // "system-entities" is an array of dicts
                for entity in systemEntities {
                    if let mountpoint = entity["mount-point"] as? String,
                       // there's a mount-point for this!
                       path == mountpoint
                    {
                        // our path is this mountpoint
                        return imagePath
                    }
                }
            }
        }
    }
    return nil
}

/// Returns the mountpoint for the given disk image/
func mountPointForDiskImage(_ dmgPath: String) -> String? {
    guard let info = try? hdiutilInfo() else { return nil }
    if let images = info["images"] as? [PlistDict] {
        // "images" is an array of dicts
        for image in images {
            if let imagePath = image["image-path"] as? String,
               // "image-path" is path to dmg file
               imagePath == dmgPath,
               // this is our disk image
               let systemEntities = image["system-entities"] as? [PlistDict]
            {
                // "system-entities" is an array of dicts
                for entity in systemEntities {
                    if let mountpoint = entity["mount-point"] as? String {
                        // there's a mount-point for this!
                        return mountpoint
                    }
                }
            }
        }
    }
    return nil
}

/// Returns true if the given disk image is currently mounted
func diskImageIsMounted(_ dmgPath: String) -> Bool {
    if mountPointForDiskImage(dmgPath) != nil {
        return true
    }
    return false
}

/// Returns the device entries (like "/dev/disk5" and "/dev/disk5s1") for any currently
/// attached instances of the given disk image, whether or not they have a mountpoint
func devEntriesForDiskImage(_ dmgPath: String) -> [String] {
    guard let info = try? hdiutilInfo() else { return [] }
    let resolvedPath = (dmgPath as NSString).resolvingSymlinksInPath
    var devEntries = [String]()
    for image in info["images"] as? [PlistDict] ?? [] {
        guard let imagePath = image["image-path"] as? String,
              imagePath == dmgPath || (imagePath as NSString).resolvingSymlinksInPath == resolvedPath
        else { continue }
        for entity in image["system-entities"] as? [PlistDict] ?? [] {
            if let devEntry = entity["dev-entry"] as? String {
                devEntries.append(devEntry)
            }
        }
    }
    return devEntries
}

/// Detaches the given devices (as returned by devEntriesForDiskImage).
/// Used to clean up after an attach that succeeded, but that we could not use.
/// Failures are ignored; detaching a whole disk also detaches its partitions,
/// so later entries may already be gone.
func detachDevices(_ devEntries: [String]) {
    // shortest first: "/dev/disk5" before "/dev/disk5s1"
    for devEntry in devEntries.sorted(by: { $0.count < $1.count }) {
        try? unmountdmg(devEntry)
    }
}

/// Attempts to mount the dmg at dmgpath
/// and returns the first item in the list of mountpoints
/// If useShadow is true, mount image with shadow file.
///     - Currently this parameter is not used anywhere in Munki; it has been in the past.
///     - We may be able to remove this in the future
/// If randomMountpoint, mount at random dir under /tmp
/// If readOnly, mount the image as read-only (even if it's a r/w disk image)
func mountdmg(_ dmgPath: String,
              useShadow: Bool = false,
              useExistingMounts: Bool = false,
              randomMountpoint: Bool = true,
              skipVerification: Bool = false,
              readOnly: Bool = true) throws -> String
{
    let dmgName = (dmgPath as NSString).lastPathComponent

    if useExistingMounts, let currentMountPoint = mountPointForDiskImage(dmgPath) {
        return currentMountPoint
    }

    // remember what was already attached, so if the attach succeeds but we can't use the
    // result, we detach only what we attached
    let devEntriesBefore = Set(devEntriesForDiskImage(dmgPath))
    func detachLeakedDevices() {
        detachDevices(Array(Set(devEntriesForDiskImage(dmgPath)).subtracting(devEntriesBefore)))
    }

    // attempt to mount the dmg
    var stdIn = ""
    if dmgHasSLA(dmgPath) {
        stdIn = "Y\n"
    }
    var arguments = [String]()
    let plistData: PlistDict
    let useDiskutil = if #available(macOS 27, *) {
        true
    } else {
        false
    }
    if useDiskutil {
        arguments = ["image", "attach", dmgPath, "--nobrowse"]
        if skipVerification {
            // sadly, `diskutil image attach` does not support -noVerify, so we ignore `skipVerification`
        }
        if randomMountpoint {
            // we should not use our existing TempDir mechanism because when it gets
            // cleaned up, it could attempt to descend into a mountpoint and remove things there.
            // Instead we'll create new temp dir paths, which will get cleaned up when
            // the dmg is unmounted
            let dirName = "dmg-\(UUID().uuidString)"
            let mountDir = FileManager.default.temporaryDirectory.appendingPathComponent(
                dirName, isDirectory: true
            ).path
            arguments += ["--mountPoint", mountDir]
        }
        if useShadow {
            arguments.append("--shadow")
        } else if readOnly {
            arguments.append("--readOnly")
        }
        do {
            plistData = try diskutilData(arguments: arguments, stdIn: stdIn)
        } catch {
            // the attach might have succeeded even if we could not parse the output
            detachLeakedDevices()
            throw error
        }
    } else {
        arguments = ["attach", dmgPath, "-nobrowse"]
        if randomMountpoint {
            arguments += ["-mountRandom", "/tmp"]
        }
        if useShadow {
            arguments.append("-shadow")
        } else if readOnly {
            arguments.append("-readonly")
        }
        if skipVerification {
            arguments.append("-noverify")
        }
        do {
            plistData = try hdiutilData(arguments: arguments, stdIn: stdIn)
        } catch {
            // the attach might have succeeded even if we could not parse the output
            detachLeakedDevices()
            throw error
        }
    }
    if let systemEntities = plistData["system-entities"] as? [PlistDict] {
        for entity in systemEntities {
            if let mountPoint = entity["mount-point"] as? String {
                return mountPoint
            }
        }
    }
    // the image is attached, but there's no mountpoint to return, so we can't unmount it later
    detachLeakedDevices()
    if useDiskutil {
        throw MunkiError("Could not get mountpoint info from results of diskutil image attach \(dmgName)")
    } else {
        throw MunkiError("Could not get mountpoint info from results of hdiutil attach \(dmgName)")
    }
}

/// Unmounts the dmg at mountpoint, using `diskutil` or `hdiutil` as appropriate
func unmountdmg(_ mountpoint: String) throws {
    let tool: String
    let arguments: [String]
    let forceArguments: [String]
    if #available(macOS 27, *) {
        tool = "/usr/sbin/diskutil"
        arguments = ["eject", mountpoint]
        forceArguments = ["eject", "force", mountpoint]
    } else {
        tool = "/usr/bin/hdiutil"
        arguments = ["detach", mountpoint]
        forceArguments = ["detach", mountpoint, "-force"]
    }
    let results = runCLI(tool, arguments: arguments)
    if results.exitcode != 0 {
        // regular unmount failed; try to force unmount
        let results = runCLI(tool, arguments: forceArguments)
        if results.exitcode != 0 {
            throw MunkiError("Failed to unmount \(mountpoint): \(results.error)")
        }
    }
}

// DMG creation

/// A subclass of ProcessRunner to create disk images
class DiskImageCreateFromFolderRunner: ProcessRunner {
    var wrapperDir: String?
    var tool = ""
    var arguments = [String]()

    init(sourceDir: String, outputPath: String) {
        if #available(macOS 27, *) {
            if pathIsBundle(sourceDir) {
                // An awful hack to get around the fact that using `diskutil image create from`
                // when pointed at an application bundle (or a bundle-style package) will create
                // a disk image containing the _contents_ of the app bundle, and not a disk image
                // containing the app bundle itself.
                //
                // We make a temp wrapper directory, and then use cp -cpR to APFS "clone" the item
                // so that it does not take up additional disk space and preserves the original
                // timestamps, permissions, and extended attributes.
                // (We could use FileManager's copyItem, but that requires a lot more work to also
                // preserve timestamps, permissions, and extended attributes. Like I said, this is
                // an awful hack.)
                // We then create a disk image of the wrapper directory.
                //
                // One positive side-effect of this approach is we can now create disk images
                // of apps in /Applications without triggering an admin authentication dialog.
                wrapperDir = TempDir.shared.makeTempDir()
                if let wrapperDir {
                    // A trailing slash makes cp -R copy the _contents_ of a directory instead
                    // of the directory itself, so remove any
                    var itemToClone = sourceDir
                    while itemToClone.count > 1, itemToClone.hasSuffix("/") {
                        itemToClone.removeLast()
                    }
                    let result = runCLI("/bin/cp", arguments: ["-cpR", itemToClone, wrapperDir])
                    if result.exitcode == 0 {
                        let volName = (pathBaseName(itemToClone) as NSString).deletingPathExtension
                        tool = "/usr/sbin/diskutil"
                        arguments = [
                            "image", "create", "from", "--volumeName", volName, wrapperDir, outputPath,
                        ]
                    } else {
                        // don't leave a partial clone around
                        // (can't call methods on self before super.init)
                        try? FileManager.default.removeItem(atPath: wrapperDir)
                        self.wrapperDir = nil
                    }
                }
            } else {
                // sourceDir is not a bundle; just create a disk image normally
                tool = "/usr/sbin/diskutil"
                arguments = [
                    "image", "create", "from", sourceDir, outputPath,
                ]
            }
            if !tool.isEmpty {
                super.init(tool, arguments: arguments)
                return
            }
        }
        // fallback to hdiutil for pre-macOS 27, and if creating the wrapper directory or item
        // clone fails
        // `hdiutil create -srcfolder` does not have the issue with bundles that is addressed
        // with the wrapper directory when using `diskutil image create from`, so this is
        // all much simpler
        tool = "/usr/bin/hdiutil"
        arguments = ["create", "-fs", "HFS+", "-srcfolder", sourceDir, outputPath]
        super.init(tool, arguments: arguments)
    }

    /// If we made an APFS clone in a wrapper directory, remove it.
    /// Safe to call more than once.
    func removeWrapperDir() {
        if let wrapperDir {
            try? FileManager.default.removeItem(atPath: wrapperDir)
            self.wrapperDir = nil
        }
    }

    deinit {
        // make sure the task gets terminated
        cancel()
        removeWrapperDir()
    }

    override func processError(_ str: String) {
        super.processError(str)
        printStderr(str, terminator: "")
        fflush(stderr)
    }

    override func processOutput(_ str: String) {
        super.processOutput(str)
        print(str, terminator: "")
        fflush(stdout)
    }
}

/// Wraps dirPath (generally an app bundle or bundle-style pkg into a disk image.
/// Returns path to the created dmg file
/// It can take a while, depending on the size of the item
func makeDmg(_ dirPath: String) -> String {
    let itemname = (dirPath as NSString).lastPathComponent
    print("Making disk image containing \(itemname)...")
    let dmgName = (itemname as NSString).deletingPathExtension + ".dmg"
    guard let tmpDir = TempDir.shared.makeTempDir() else {
        printStderr("Disk image creation failed: Can't get a temporary directory")
        return ""
    }
    let dmgPath = (tmpDir as NSString).appendingPathComponent(dmgName)
    let dmgCreator = DiskImageCreateFromFolderRunner(sourceDir: dirPath, outputPath: dmgPath)
    dmgCreator.run()
    // the clone (if any) is no longer needed, so free the space now
    dmgCreator.removeWrapperDir()
    if dmgCreator.results.exitcode != 0 {
        printStderr("Disk image creation failed.")
        return ""
    }
    print("Disk image created at: \(dmgPath)")
    return dmgPath
}
