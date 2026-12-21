//
//  iconutils.swift
//  munki
//
//  Created by Greg Neagle on 7/11/24.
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
import ImageIO

/// Converts an icns file to a png file.
/// desiredHeight should be one of the "native" icns sizes, like
/// 512, 256, 128, 48, 32, or 16
/// desiredDPI should be either 72 or 144
/// Returns true if successful, false otherwise
func convertIconToPNG(iconPath: String,
                      destinationPath: String,
                      desiredHeight: Int = 512,
                      desiredDPI: Int = 72) -> Bool
{
    typealias CandidateType = (height: Int, dpi: Int, index: Int)

    let iconURL = URL(fileURLWithPath: iconPath) as CFURL
    let pngURL = URL(fileURLWithPath: destinationPath) as CFURL
    guard let imageSource = CGImageSourceCreateWithURL(iconURL, nil) else { return false }
    let imageCount = CGImageSourceGetCount(imageSource)
    if imageCount == 0 {
        return false
    }
    var selectedIndex = -1
    var candidates = [CandidateType]()
    for index in 0 ..< imageCount {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? PlistDict else {
            return false
        }
        let dpi = properties[kCGImagePropertyDPIHeight as String] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        if height == desiredHeight, dpi == desiredDPI {
            // we found one with our desired height and dpi
            selectedIndex = index
            break
        }
        candidates.append((height: height, dpi: dpi, index: index))
    }
    if selectedIndex == -1 {
        // didn't find an exact match, so look through the candidates and pick the best match
        for candidate in candidates {
            // is there a candidate with the desiredHeight, but wrong dpi? Use that
            if candidate.height == desiredHeight {
                selectedIndex = candidate.index
                break
            }
        }
    }
    if selectedIndex == -1 {
        // OK, now look for one with a height bigger than desired, but right dpi
        candidates.sort { $0 < $1 } // sort ascending, lowest height images first
        for candidate in candidates {
            // select the first candidate bigger than the desiredHeight with matching dpi
            if candidate.height > desiredHeight, candidate.dpi == desiredDPI {
                selectedIndex = candidate.index
                break
            }
        }
    }
    if selectedIndex == -1 {
        // still didn't find what we looked for, try again, and ignore DPI
        for candidate in candidates {
            if candidate.height > desiredHeight {
                selectedIndex = candidate.index
                break
            }
        }
    }
    if selectedIndex == -1 {
        // just grab the largest image
        candidates.sort { $0 > $1 } // sort descending, highest height images first
        selectedIndex = candidates[0].index
    }

    if let image = CGImageSourceCreateImageAtIndex(imageSource, selectedIndex, nil),
       let imageDestination = CGImageDestinationCreateWithURL(
           pngURL, "public.png" as CFString, 1, nil
       )
    {
        CGImageDestinationAddImage(imageDestination, image, nil)
        return CGImageDestinationFinalize(imageDestination)
    }

    return false
}

/// Finds the icon file for app_path. Returns a path or nil.
/// The app is not trusted. Its Info.plist names the icon file and its files can be symlinks, so
/// anything that doesn't resolve to a place inside the app bundle is ignored. Otherwise an
/// app could make us read (and then upload) an image from anywhere on this machine.
func findIconForApp(_ appPath: String) -> String? {
    guard pathIsDirectory(appPath, followSymlinks: true) else { return nil }
    let infoPlistPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
    guard pathResolvesInside(infoPlistPath, directory: appPath),
          let info = try? readPlist(fromFile: infoPlistPath) as? PlistDict
    else {
        return nil
    }
    let appName = (appPath as NSString).lastPathComponent
    var iconFilename = info["CFBundleIconFile"] as? String ?? info["CFBundleIconName"] as? String ?? appName
    if (iconFilename as NSString).pathExtension.isEmpty {
        iconFilename += ".icns"
    }
    let iconPath = (appPath as NSString).appendingPathComponent(
        "Contents/Resources/\(iconFilename)"
    )
    guard pathIsRegularFile(iconPath) || pathIsSymlink(iconPath) else {
        return nil
    }
    guard pathResolvesInside(iconPath, directory: appPath) else {
        // either it's a dangling symlink, or it points outside the app
        if canonicalPath(iconPath) != nil {
            printStderr("Ignoring icon outside the application: \(printableArchiveMemberName(iconPath))")
        }
        return nil
    }
    return iconPath
}

// MARK: extracting application bits from package archives

/// Returns true if `name` is a safe name for an archive member to have: it is not empty or
/// absolute, has no ".." component, and has no control characters (which includes newlines,
/// which would make a listing that has one name per line ambiguous).
func isSafeArchiveMemberName(_ name: String) -> Bool {
    if name.isEmpty || name.hasPrefix("/") {
        return false
    }
    if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
        return false
    }
    return !name.split(separator: "/", omittingEmptySubsequences: false).contains("..")
}

/// Returns `name` in a form that's safe to print: control characters (such as terminal escape
/// sequences and newlines) are replaced, and long names are cut short
private func printableArchiveMemberName(_ name: String) -> String {
    let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.prefix(100).map {
        ($0.value < 0x20 || $0.value == 0x7F) ? "?" : $0
    }))
    return name.unicodeScalars.count > 100 ? cleaned + "..." : cleaned
}

/// The archive members we want: the Info.plist and the .icns files of applications.
/// (The same members `*.app/Contents/Info.plist` and `*.app/Contents/Resources/*.icns` match.)
private let appBitsMemberRegex = try! NSRegularExpression(
    pattern: #"^(.*\.app/Contents/Info\.plist|.*\.app/Contents/Resources/.*\.icns)$"#
)

/// Returns the names from `memberNames` that are application Info.plists and icons
func selectAppBitsMembers(_ memberNames: [String]) -> [String] {
    return memberNames.filter {
        appBitsMemberRegex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
    }
}

/// Returns `name` as a pax pattern that matches only that exact name.
/// pax doesn't support backslash escapes, but a glob character inside a bracket
/// expression is taken literally.
func paxPattern(matchingExactly name: String) -> String {
    var pattern = ""
    for character in name {
        switch character {
        case "[": pattern += "[[]"
        case "*": pattern += "[*]"
        case "?": pattern += "[?]"
        case "\\": pattern += "[\\]"
        default: pattern.append(character)
        }
    }
    return pattern
}

/// Extracts application Info.plist and .icns files into exportDir from a package archive file
/// (a pax/cpio archive, or an Apple Archive). The archive is not trusted, so:
/// - its member names are listed first, and if any is unsafe (see isSafeArchiveMemberName)
///   the archive is refused entirely, because no real package has such names;
/// - only the members we want are extracted, each by its exact name, never by pattern.
/// Returns 0 on success, -999 if there's no archive, -998 if there's no exportDir, -997 if
/// the archive's contents can't be listed, -996 if it has unsafe names, or the exit code of
/// the tool that failed to extract.
func extractAppBitsFromPkgArchive(_ archivePath: String, exportDir: String) -> Int {
    if !pathIsRegularFile(archivePath) {
        return -999
    }
    if !pathIsDirectory(exportDir) {
        return -998
    }

    // 1. list what's in the archive, with pax or, if that can't read it, as an Apple Archive
    enum ArchiveTool { case pax, aa }
    var tool = ArchiveTool.pax
    var listing = runCLI("/bin/pax", arguments: ["-zf", archivePath])
    if listing.exitcode != 0 || !listing.outputComplete, pathExists("/usr/bin/aa") {
        tool = .aa
        listing = runCLI("/usr/bin/aa", arguments: ["list", "-i", archivePath])
    }
    // a partial listing could hide an unsafe name
    if listing.exitcode != 0 || !listing.outputComplete {
        return -997
    }
    let memberNames = listing.output.components(separatedBy: "\n").filter { !$0.isEmpty }

    // 2. refuse the whole archive if any name is unsafe
    if let unsafeName = memberNames.first(where: { !isSafeArchiveMemberName($0) }) {
        printStderr("Refusing to extract \(archivePath): it has an unsafe path: \(printableArchiveMemberName(unsafeName))")
        return -996
    }

    // 3. extract only the members we want, by exact name, a few at a time
    let wanted = selectAppBitsMembers(memberNames)
    for chunkStart in stride(from: 0, to: wanted.count, by: 200) {
        let chunk = wanted[chunkStart ..< min(chunkStart + 200, wanted.count)]
        let result: CLIResults
        switch tool {
        case .pax:
            // pax extracts into the directory it is run in. Run it from a shell that changes
            // to exportDir first, so we don't change this process's working directory.
            // ("$@" passes the names through without the shell interpreting them.)
            result = runCLI(
                "/bin/sh",
                arguments: ["-c", "cd -- \"$1\" || exit 99; shift; exec /bin/pax \"$@\"", "sh", exportDir,
                            "-rzf", archivePath, "--"] + chunk.map { paxPattern(matchingExactly: $0) }
            )
        case .aa:
            result = runCLI(
                "/usr/bin/aa",
                arguments: ["extract", "-i", archivePath, "-d", exportDir]
                    + chunk.flatMap { ["-include-path", $0] }
            )
        }
        if result.exitcode != 0 {
            return result.exitcode
        }
    }
    return 0
}

/// `pkgutil --bom` extracts a package's BOMs into a new temporary directory named like
/// "Foo.pkg.boms.AbC123" and leaves it to us to remove. Given the path of one of those BOMs,
/// returns that directory, or nil if the BOM isn't in a directory with that name.
/// (The BOM is in it directly, or in a directory for a component of a distribution package.)
func pkgutilBomDirectory(for bomPath: String, pkgPath: String) -> String? {
    let escapedName = NSRegularExpression.escapedPattern(for: (pkgPath as NSString).lastPathComponent)
    guard let nameRegex = try? NSRegularExpression(pattern: "^\(escapedName)\\.boms\\.[A-Za-z0-9]+$") else {
        return nil
    }
    var directory = (bomPath as NSString).deletingLastPathComponent
    for _ in 0 ..< 3 {
        if directory.isEmpty || directory == "/" {
            return nil
        }
        let name = (directory as NSString).lastPathComponent
        if nameRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil {
            return directory
        }
        directory = (directory as NSString).deletingLastPathComponent
    }
    return nil
}

/// Extracts application icons from a flat package.
/// Returns a list of paths to icns files.
func extractAppIconsFromFlatPkg(_ pkgPath: String) -> [String] {
    let result = runCLI("/usr/sbin/pkgutil", arguments: ["--bom", pkgPath])
    if result.exitcode != 0 {
        printStderr("Could not get bom files from \(pkgPath): \(result.error)")
        return [String]()
    }
    let bomFilePaths = result.output.components(separatedBy: .newlines)
    defer {
        // pkgutil left the BOMs in a temporary directory for us to clean up
        for directory in Set(bomFilePaths.compactMap({ pkgutilBomDirectory(for: $0, pkgPath: pkgPath) })) {
            if pathIsDirectory(directory) {
                try? FileManager.default.removeItem(atPath: directory)
            }
        }
    }
    var pkgDict = [String: [String]]()
    for bomFile in bomFilePaths {
        // bomfile path is of the form:
        // /tmp/Foo.pkg.boms.2Rxa1z/FooComponent.pkg/Bom
        let tempPath = (bomFile as NSString).deletingLastPathComponent
        var pkgName = (tempPath as NSString).lastPathComponent
        if !pkgName.hasSuffix(".pkg") {
            // pkgPath is not a distribution-style pkg; we're working with
            // a component package
            pkgName = ""
        }
        let result = runCLI("/usr/bin/lsbom", arguments: ["-s", bomFile])
        if result.exitcode != 0 {
            printStderr("Could not get contents of bom: \(bomFile): \(result.error)")
            continue
        }
        let outputLines = result.output.components(separatedBy: .newlines)
        let infoPlistLines = outputLines.filter {
            $0.hasSuffix(".app/Contents/Info.plist")
        }.map {
            ($0 as NSString).standardizingPath
        }
        if !infoPlistLines.isEmpty {
            pkgDict[pkgName] = infoPlistLines
        }
    }
    if pkgDict.isEmpty {
        return [String]()
    }
    var iconPaths = [String]()
    if let pkgTmp = TempDir.shared.makeTempDir(),
       let exportTmp = TempDir.shared.makeTempDir()
    {
        defer {
            try? FileManager.default.removeItem(atPath: pkgTmp)
        }
        let expandedPkgPath = (pkgTmp as NSString).appendingPathComponent("pkg")
        let expandResult = runCLI(
            "/usr/sbin/pkgutil", arguments: ["--expand", pkgPath, expandedPkgPath]
        )
        if expandResult.exitcode == 0 {
            // (sorted: a dictionary's order changes from run to run, and the order the icons are
            // found in decides their names, like Foo_1 and Foo_2)
            for pkg in pkgDict.keys.sorted() {
                let archivePath = (expandedPkgPath as NSString).appendingPathComponent("\(pkg)/Payload")
                let err = extractAppBitsFromPkgArchive(archivePath, exportDir: exportTmp)
                if err == 0 {
                    if let infoPaths = pkgDict[pkg]?.sorted() {
                        for infoPath in infoPaths {
                            let fullPath = (exportTmp as NSString).appendingPathComponent(infoPath)
                            let appPath = ((fullPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                            if let iconPath = findIconForApp(appPath) {
                                iconPaths.append(iconPath)
                            }
                        }
                    }
                } else {
                    printStderr("Could not extract application icons from \(archivePath)")
                    return iconPaths
                }
            }
        } else {
            printStderr("Could not expand \(pkgPath): \(expandResult.error)")
        }
    }
    return iconPaths
}

/// Returns a list of paths to application Info.plists
func getAppInfoPathsFromBOM(_ bomFile: String) -> [String] {
    var paths = [String]()
    if pathIsRegularFile(bomFile) {
        let result = runCLI("/usr/bin/lsbom", arguments: ["-s", bomFile])
        if result.exitcode == 0 {
            let lines = result.output.components(separatedBy: .newlines)
            paths = lines.filter {
                $0.hasSuffix(".app/Contents/Info.plist")
            }
        }
    }
    return paths
}

/// Returns a dict with pkg paths as keys and filename lists as values
func findInfoPlistPathsInBundlePkg(_ pkgPath: String) -> [String: [String]] {
    var pkgDict = [String: [String]]()
    let bomFile = (pkgPath as NSString).appendingPathComponent("Contents/Archive.bom")
    if pathIsRegularFile(bomFile) {
        // single (simple) package
        let infoPaths = getAppInfoPathsFromBOM(bomFile)
        if !infoPaths.isEmpty {
            pkgDict[pkgPath] = infoPaths
        }
    } else {
        // maybe meta or dist package; look for component pkgs
        var pkgs = [String]()
        let pkgContentsDir = (pkgPath as NSString).appendingPathComponent("Contents")
        if pathIsDirectory(pkgContentsDir) {
            let filemanager = FileManager.default
            let dirEnum = filemanager.enumerator(atPath: pkgContentsDir)
            while let file = dirEnum?.nextObject() as? String {
                if file.hasSuffix(".pkg") || file.hasSuffix(".mpkg") {
                    let fullPath = (pkgContentsDir as NSString).appendingPathComponent(file)
                    pkgs.append(fullPath)
                }
            }
        }
        for pkg in pkgs {
            // Inception time
            let anotherPkgDict = findInfoPlistPathsInBundlePkg(pkg)
            pkgDict.merge(anotherPkgDict) { _, second in second }
        }
    }
    return pkgDict
}

/// Returns a list of paths for application icons found inside the bundle pkg at pkg_path
func extractAppIconsFromBundlePkg(_ pkgPath: String) -> [String] {
    var iconPaths = [String]()
    let pkgDict = findInfoPlistPathsInBundlePkg(pkgPath)
    if let exportTmp = TempDir.shared.makeTempDir() {
        // (sorted so the icons come back in the same order every time; see extractAppIconsFromFlatPkg)
        for pkg in pkgDict.keys.sorted() {
            let archivePath = (pkg as NSString).appendingPathComponent("Contents/Archive.pax.gz")
            if pathIsRegularFile(archivePath) {
                let err = extractAppBitsFromPkgArchive(archivePath, exportDir: exportTmp)
                if err == 0,
                   let infoPaths = pkgDict[pkg]?.sorted()
                {
                    for infoPath in infoPaths {
                        let fullPath = ((exportTmp as NSString).appendingPathComponent(infoPath) as NSString).standardizingPath
                        let appPath = ((fullPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                        if let iconPath = findIconForApp(appPath) {
                            iconPaths.append(iconPath)
                        }
                    }
                }
            }
        }
    }
    return iconPaths
}
