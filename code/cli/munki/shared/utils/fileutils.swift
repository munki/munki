//
//  fileutils.swift
//  munki
//
//  Created by Greg Neagle on 7/9/24.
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

/// Returns true if path exists/
func pathExists(_ path: String) -> Bool {
    return FileManager.default.fileExists(atPath: path)
}

/// Returns type of file at path
func fileType(_ path: String) -> FileAttributeType? {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
       let fileTypeString = attrs[.type] as? FileAttributeType
    {
        return fileTypeString
    }
    return nil
}

/// Returns true if path is a regular file/
func pathIsRegularFile(_ path: String) -> Bool {
    if let fileType = fileType(path) {
        return fileType == .typeRegular
    }
    return false
}

/// Returns true if path is a symlink
func pathIsSymlink(_ path: String) -> Bool {
    if let fileType = fileType(path) {
        return fileType == .typeSymbolicLink
    }
    return false
}

/// Returns the uid of the owner of the item at path. Does not follow symlinks.
func ownerID(_ path: String) -> Int? {
    return (try? FileManager.default.attributesOfItem(atPath: path))?[.ownerAccountID] as? Int
}

/// Removes a flag or trigger file from a directory other users can write to.
/// Returns true if nothing is left at path.
func removeFlagFile(_ path: String) -> Bool {
    // FileManager can't remove a symlink that has the user immutable flag
    _ = lchflags(path, 0)
    try? FileManager.default.removeItem(atPath: path)
    if fileType(path) != nil {
        // a directory can hold items we can't remove; get it off the watched path
        _ = rename(path, "\(path).\(UUID().uuidString)")
    }
    return fileType(path) == nil
}

/// Returns true if path is a directory; follows symlinks if followSymlinks=true
func pathIsDirectory(_ path: String, followSymlinks: Bool = false) -> Bool {
    if let fileType = fileType(path) {
        if fileType == .typeDirectory {
            return true
        }
        if followSymlinks, fileType == .typeSymbolicLink {
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                if (target as NSString).isAbsolutePath {
                    return pathIsDirectory(target, followSymlinks: true)
                } else {
                    // path relative to the original path
                    // need to convert to standardized absolute path
                    let parentDir = dirName(path)
                    let fullPath = (parentDir as NSString).appendingPathComponent(target)
                    return pathIsDirectory(fullPath, followSymlinks: true)
                }
            }
        }
    }
    return false
}

/// Returns true if path is a file and is executable/
func pathIsExecutableFile(_ path: String) -> Bool {
    if pathIsDirectory(path) {
        return false
    }
    return FileManager.default.isExecutableFile(atPath: path)
}

/// Returns true if path is a bundle-style directory.
func pathIsBundle(_ path: String) -> Bool {
    let bundleExtensions = ["action",
                            "app",
                            "bundle",
                            "clr",
                            "colorPicker",
                            "component",
                            "dictionary",
                            "docset",
                            "framework",
                            "fs",
                            "kext",
                            "loginPlugin",
                            "mdiimporter",
                            "monitorPanel",
                            "mpkg",
                            "osax",
                            "pkg",
                            "plugin",
                            "prefPane",
                            "qlgenerator",
                            "saver",
                            "service",
                            "slideSaver",
                            "SpeechRecognizer",
                            "SpeechSynthesizer",
                            "SpeechVoice",
                            "spreporter",
                            "wdgt"]
    return pathIsDirectory(path) &&
        bundleExtensions.contains((path as NSString).pathExtension)
}

/// Returns size of file in bytes
func getSizeOfFile(_ path: String) -> Int {
    if let attributes = try? FileManager.default.attributesOfItem(atPath: path) {
        return attributes[.size] as? Int ?? 0
    }
    return 0
}

/// Returns size of directory in bytes by recursively adding
/// up the size of all files within
func getSizeOfDirectory(_ path: String) -> Int {
    var totalSize = 0
    let filemanager = FileManager.default
    let dirEnum = filemanager.enumerator(atPath: path)
    while let file = dirEnum?.nextObject() as? String {
        let fullpath = (path as NSString).appendingPathComponent(file)
        if pathIsRegularFile(fullpath),
           let attributes = try? filemanager.attributesOfItem(atPath: fullpath)
        {
            let filesize = attributes[.size] as? Int ?? 0
            totalSize += filesize
        }
    }
    return totalSize
}

/// Recursively gets size of pathname in bytes
func getSize(_ path: String) -> Int {
    if pathIsDirectory(path) {
        return getSizeOfDirectory(path)
    }
    if pathIsRegularFile(path) {
        return getSizeOfFile(path)
    }
    return 0
}

/// Returns absolute path to item referred to by path
func getAbsolutePath(_ path: String) -> String {
    if (path as NSString).isAbsolutePath {
        return ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath
    }
    let cwd = FileManager.default.currentDirectoryPath
    let composedPath = (cwd as NSString).appendingPathComponent(path)
    return ((composedPath as NSString).standardizingPath as NSString).resolvingSymlinksInPath
}

/// Returns the canonical form of `path`, with every symlink and "." and ".." resolved,
/// or nil if the path doesn't exist
func canonicalPath(_ path: String) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath(path, &buffer) != nil else { return nil }
    return String(cString: buffer)
}

/// Returns true if `path`, after resolving every symlink and ".." in it, is inside `directory`
/// (which is resolved too). A path that doesn't exist is not inside anything.
func pathResolvesInside(_ path: String, directory: String) -> Bool {
    guard let resolvedPath = canonicalPath(path),
          let resolvedDirectory = canonicalPath(directory)
    else {
        return false
    }
    let prefix = resolvedDirectory.hasSuffix("/") ? resolvedDirectory : resolvedDirectory + "/"
    return resolvedPath.hasPrefix(prefix)
}

/// Remove items in dirPath that aren't in the keepList
func cleanUpDir(_ dirPath: String, keeping keepList: [String]) {
    if !pathIsDirectory(dirPath) {
        return
    }
    let filemanager = FileManager.default
    let dirEnum = filemanager.enumerator(atPath: dirPath)
    var foundDirectories = [String]()
    while let file = dirEnum?.nextObject() as? String {
        let fullPath = (dirPath as NSString).appendingPathComponent(file)
        if pathIsDirectory(fullPath) {
            foundDirectories.append(fullPath)
            continue
        }
        if !keepList.contains(file) {
            try? filemanager.removeItem(atPath: fullPath)
        }
    }
    // clean up any empty directories
    for directory in foundDirectories.reversed() {
        if let contents = try? filemanager.contentsOfDirectory(atPath: directory),
           contents.isEmpty
        {
            try? filemanager.removeItem(atPath: directory)
        }
    }
}

/// Return a basename string; String is treated as a URL string;
/// falls back to treating the string as a path if it won't parse as a URL.
/// Examples:
///    "http://foo/bar/path/foo.dmg" => "foo.dmg"
///    "/path/foo.dmg" => "foo.dmg"
func baseName(_ str: String) -> String {
    if let url = URL(string: str) {
        return url.lastPathComponent
    } else {
        return (str as NSString).lastPathComponent
    }
}

/// Return the last component of a filesystem path.
/// Unlike baseName, the string is never interpreted as a URL, so characters like
/// '#', '?' and '%' in file names are preserved.
/// Examples:
///    "/path/foo#1.dmg" => "foo#1.dmg"
///    "/path/a%20b.pkg" => "a%20b.pkg"
func pathBaseName(_ path: String) -> String {
    return (path as NSString).lastPathComponent
}

/// Return a dirname string.
/// Examples::
///    "/path/foo.dmg" => "/path"
///    "/path" => "/"
///    "/" => "/"
///    "foo.dmg" => ""
func dirName(_ str: String) -> String {
    return (str as NSString).deletingLastPathComponent
}

/// Return the path to the current executable's directory
func currentExecutableDir(appendingPathComponent: String = "") -> String {
    if let executablePath = Bundle.main.executablePath {
        return ((executablePath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(appendingPathComponent)
    }
    return appendingPathComponent
}

/// Check the permissions on a given file path; fail if owner or group
/// is not root/admin or the group is not 'wheel', or
/// if other users are able to write to the file. This prevents
/// escalated execution of arbitrary code.
func verifyPathOwnershipAndPermissions(_ path: String) -> Bool {
    let filemanager = FileManager.default
    var attributes: [FileAttributeKey: Any]
    do {
        attributes = try filemanager.attributesOfItem(atPath: path)
    } catch {
        printStderr("\(path): could not get filesystem attributes")
        return false
    }
    let owner = attributes[.ownerAccountName] as? String
    let group = attributes[.groupOwnerAccountName] as? String
    let mode = attributes[.posixPermissions] as? Int ?? 0
    if owner != "root" {
        printStderr("\(path) owner is not root!")
        return false
    }
    if !["admin", "wheel"].contains(group) {
        printStderr("\(path) group is not in wheel or admin!")
        return false
    }
    if mode_t(mode) & S_IWOTH != 0 {
        printStderr("\(path) is world writable!")
        return false
    }
    // passed all the tests!
    return true
}

/// Make sure that the executable and all containing directories are owned
/// by root:wheel or root:admin, and not writeable by other users.
func verifyExecutableOwnershipAndPermissions() -> Bool {
    guard var path = Bundle.main.executablePath else {
        printStderr("Could not get path to this executable!")
        return false
    }
    while path != "/" {
        if !verifyPathOwnershipAndPermissions(path) {
            return false
        }
        path = (path as NSString).deletingLastPathComponent
    }
    return true
}

/// Why not use Foundation's FileManager.DirectoryEnumerator?
/// Why drop to POSIX calls like opendir, readdir, closedir, lstat, and stat?
///
/// A recursive list of files built via FileManager.DirectoryEnumerator is in a very different order than one built
/// with Python's os.walk(), making it difficult to prove that (for example), the result of `makecatalogs` is
/// the same from the Swift version as it is from the Python version.
///
/// Also, Munki expects to follow directory symlinks, which FileManager.DirectoryEnumerator does not.
///
/// Finally, building a recursive list of files using FileManager.DirectoryEnumerator is much slower (5x-20x) than
/// the equivalent Python code based on os.walk(). This implementation is very close, speed-wise, to the Python
/// implementation.
///
/// Returns a list of filepaths, relative to `top`.
/// Inspired by code here: https://forums.fast.ai/t/fast-file-enumeration-in-swift/44709/1
func listFilesRecursively(_ top: String, followLinks: Bool = true, skipDotFiles: Bool = true) -> [String] {
    var dirs = [String]()
    var paths = [String]()
    guard let dirp = opendir(top) else { return [] }
    while let dir_entry = readdir(dirp) {
        let entryName = withUnsafeBytes(of: dir_entry.pointee.d_name) { rawPtr -> String? in
            let ptr = rawPtr.baseAddress!.assumingMemoryBound(to: CChar.self)
            return String(cString: ptr, encoding: .utf8)
        }
        // avoids a stat call for most directory entries
        let entryType = dir_entry.pointee.d_type
        guard let entryName, entryName != ".", entryName != ".." else { continue }
        if skipDotFiles, entryName.hasPrefix(".") {
            continue
        }
        if entryType == DT_DIR {
            // it's a directory
            dirs.append(entryName)
            continue
        }
        if entryType == DT_UNKNOWN || entryType == DT_LNK {
            // need to find the type of the unknown item or the symlink's target
            let itemPath = (top as NSString).appendingPathComponent(entryName)
            // (if stat fails, as it does for a dangling symlink, it's not a directory; it's listed
            // as a file, so that whatever uses it finds out that it can't be read)
            var sb = stat()
            let isDir = stat(itemPath, &sb) == 0 && (sb.st_mode & S_IFMT) == S_IFDIR
            if isDir {
                if entryType == DT_LNK, !followLinks {
                    // don't follow symlinks to directories
                    continue
                }
                dirs.append(entryName)
                continue
            }
        }
        paths.append(entryName)
    }
    closedir(dirp)
    // now process any subdirectories
    for dir in dirs {
        let fulldir = (top as NSString).appendingPathComponent(dir)
        paths = paths + listFilesRecursively(
            fulldir, followLinks: followLinks, skipDotFiles: skipDotFiles
        ).map {
            (dir as NSString).appendingPathComponent($0)
        }
    }
    return paths
}
