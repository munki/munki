//
//  iconutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/21/26.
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
import Testing

// MARK: helpers for building archives, including hostile ones

/// One member of a test archive. Names are stored exactly as given, which normal archiving
/// tools won't do for names like "sub/../../x"
private struct ArchiveMember {
    var name: String
    var contents = Data()
    var symlinkTarget: String?

    init(_ name: String, _ text: String = "") {
        self.name = name
        contents = Data(text.utf8)
    }

    init(_ name: String, symlinkTo target: String) {
        self.name = name
        symlinkTarget = target
    }
}

/// Builds a ustar archive from members (names and link targets up to 100 bytes)
private func ustar(_ members: [ArchiveMember]) -> Data {
    var archive = Data()
    func field(_ text: String, _ length: Int) -> [UInt8] {
        var bytes = Array(text.utf8.prefix(length))
        bytes += [UInt8](repeating: 0, count: length - bytes.count)
        return bytes
    }
    func octal(_ value: Int, _ length: Int) -> [UInt8] {
        let digits = String(value, radix: 8)
        return Array((String(repeating: "0", count: max(0, length - 1 - digits.count)) + digits).utf8) + [0]
    }
    for member in members {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: [UInt8], at offset: Int) {
            header.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
        }
        let isLink = member.symlinkTarget != nil
        put(field(member.name, 100), at: 0)
        put(octal(isLink ? 0o777 : 0o644, 8), at: 100)
        put(octal(0, 8), at: 108)
        put(octal(0, 8), at: 116)
        put(octal(isLink ? 0 : member.contents.count, 12), at: 124)
        put(octal(0, 12), at: 136)
        put([UInt8](repeating: 0x20, count: 8), at: 148) // checksum is computed with spaces here
        put([isLink ? UInt8(ascii: "2") : UInt8(ascii: "0")], at: 156)
        put(field(member.symlinkTarget ?? "", 100), at: 157)
        put(Array("ustar".utf8) + [0], at: 257)
        put(Array("00".utf8), at: 263)
        let checksum = header.reduce(0) { $0 + Int($1) }
        put(Array(String(format: "%06o", checksum).utf8) + [0, 0x20], at: 148)
        archive.append(contentsOf: header)
        if !isLink {
            archive.append(member.contents)
            archive.append(Data(repeating: 0, count: (512 - member.contents.count % 512) % 512))
        }
    }
    archive.append(Data(repeating: 0, count: 1024))
    return archive
}

/// A scratch directory with an "export" directory (where extraction happens) in it, and a place
/// for archives. Anything that lands outside "export" but inside the scratch directory
/// shows up in `outsideFiles`.
private final class Scratch {
    let root: String
    let exportDir: String

    init() throws {
        // (use the canonical path, so paths match what the tools report: /private/var, not /var)
        let temp = canonicalPath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = (temp as NSString).appendingPathComponent("iconutilsTests-\(UUID().uuidString)")
        exportDir = root + "/export"
        try FileManager.default.createDirectory(atPath: exportDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    /// Writes members to a gzipped pax/tar archive and returns its path
    func makeArchive(_ members: [ArchiveMember], name: String = "Payload") throws -> String {
        let path = (root as NSString).appendingPathComponent(name)
        try ustar(members).write(to: URL(fileURLWithPath: path + ".tar"))
        let result = runCLI("/usr/bin/gzip", arguments: ["-f", path + ".tar"])
        try #require(result.exitcode == 0)
        return path + ".tar.gz"
    }

    /// Files and symlinks under the export directory, relative to it
    var extracted: [String] {
        let enumerator = FileManager.default.enumerator(atPath: exportDir)
        var found = [String]()
        while let item = enumerator?.nextObject() as? String {
            let full = (exportDir as NSString).appendingPathComponent(item)
            if !pathIsDirectory(full) || pathIsSymlink(full) {
                found.append(item)
            }
        }
        return found.sorted()
    }

    /// Everything in the scratch directory that is not the export directory or an archive
    var outsideFiles: [String] {
        let enumerator = FileManager.default.enumerator(atPath: root)
        var found = [String]()
        while let item = enumerator?.nextObject() as? String {
            if item.hasPrefix("export") || item.hasSuffix(".tar.gz") || item.hasSuffix(".aar") || item == "src" || item.hasPrefix("src/") {
                continue
            }
            found.append(item)
        }
        return found.sorted()
    }

    func read(_ relativePath: String) -> String? {
        let path = (exportDir as NSString).appendingPathComponent(relativePath)
        return (try? String(contentsOfFile: path, encoding: .utf8))
    }
}

// MARK: the rules

struct archiveMemberNameTests {
    @Test func ordinaryNamesAreSafe() {
        for name in [
            "./Applications/Foo.app/Contents/Info.plist",
            "Foo.app/Contents/Info.plist",
            "Foo [beta] (1).app/Contents/Info.plist",
            "a b/c d",
            "./-dash.app/x",
            "weird..name/ok",
            "...",
            "dir/.../file",
            "./Foo.app/",
            ".",
        ] {
            #expect(isSafeArchiveMemberName(name), "\(name.debugDescription)")
        }
    }

    @Test func namesThatCouldEscapeAreUnsafe() {
        for name in [
            "../x",
            "sub/../../x",
            "sub/..",
            "..",
            "a/../b",
            "./../x",
            "/etc/passwd",
            "/",
            "",
        ] {
            #expect(!isSafeArchiveMemberName(name), "\(name.debugDescription)")
        }
    }

    @Test func namesWithControlCharactersAreUnsafe() {
        for name in ["a\nb", "a\u{0}b", "a\tb", "a\rb", "\u{1B}[31mred", "a\u{7F}b"] {
            #expect(!isSafeArchiveMemberName(name), "\(name.debugDescription)")
        }
    }
}

struct selectAppBitsMembersTests {
    @Test func picksInfoPlistsAndIcons() {
        let names = [
            "./Foo.app/Contents/Info.plist",
            "./Foo.app/Contents/Resources/Foo.icns",
            "./Foo.app/Contents/Resources/sub/Other.icns",
            "./Foo.app/Contents/MacOS/Foo",
            "./Foo.app/Contents/Resources/Foo.png",
            "./Foo.app/Contents/Resources/Foo.icns.bak",
            "./Foo.app/Contents/Frameworks/Bar.app/Contents/Info.plist",
            "./Foo.app/Info.plist",
            "./Other/Contents/Info.plist",
            "./Foo.app/Contents/Resources/",
        ]
        #expect(selectAppBitsMembers(names) == [
            "./Foo.app/Contents/Info.plist",
            "./Foo.app/Contents/Resources/Foo.icns",
            "./Foo.app/Contents/Resources/sub/Other.icns",
            "./Foo.app/Contents/Frameworks/Bar.app/Contents/Info.plist",
        ])
    }

    @Test func picksNothingFromAnEmptyList() {
        #expect(selectAppBitsMembers([]).isEmpty)
    }
}

struct paxPatternTests {
    @Test func plainNamesAreUnchanged() {
        #expect(paxPattern(matchingExactly: "./Foo.app/Contents/Info.plist") == "./Foo.app/Contents/Info.plist")
    }

    @Test func globCharactersAreEscapedWithBracketExpressions() {
        #expect(paxPattern(matchingExactly: "a[b]*?\\c") == "a[[]b]" + "[*]" + "[?]" + "[\\]c")
    }
}

// MARK: extraction from pax archives

struct extractAppBitsFromPkgArchiveTests {
    private let good: [ArchiveMember] = [
        ArchiveMember("./Good.app/Contents/Info.plist", "good plist"),
        ArchiveMember("./Good.app/Contents/Resources/Good.icns", "good icon"),
    ]

    @Test func extractsApplicationInfoPlistsAndIconsAndNothingElse() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive(good + [
            ArchiveMember("./Good.app/Contents/MacOS/Good", "binary"),
            ArchiveMember("./Good.app/Contents/Resources/Good.png", "not an icns"),
            ArchiveMember("./usr/local/bin/tool", "tool"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted == ["Good.app/Contents/Info.plist", "Good.app/Contents/Resources/Good.icns"])
        #expect(scratch.read("Good.app/Contents/Info.plist") == "good plist")
        #expect(scratch.read("Good.app/Contents/Resources/Good.icns") == "good icon")
        #expect(scratch.outsideFiles.isEmpty)
    }

    @Test func namesWithSpacesBracketsAndGlobCharactersAreExtractedExactly() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive([
            ArchiveMember("./Foo [beta] (1).app/Contents/Info.plist", "brackets"),
            ArchiveMember("./a b*?.app/Contents/Info.plist", "glob"),
            ArchiveMember("./a bXY.app/Contents/Info.plist", "would match the glob if it were a pattern"),
            ArchiveMember("./-dash.app/Contents/Info.plist", "dash"),
            ArchiveMember("./back\\slash.app/Contents/Info.plist", "backslash"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.read("Foo [beta] (1).app/Contents/Info.plist") == "brackets")
        #expect(scratch.read("a b*?.app/Contents/Info.plist") == "glob")
        #expect(scratch.read("a bXY.app/Contents/Info.plist") == "would match the glob if it were a pattern")
        #expect(scratch.read("-dash.app/Contents/Info.plist") == "dash")
        #expect(scratch.read("back\\slash.app/Contents/Info.plist") == "backslash")
    }

    @Test func aNameThatBeginsWithADashIsNotTakenForAnOption() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive([
            ArchiveMember("-v.app/Contents/Info.plist", "starts with a dash"),
            ArchiveMember("--help.app/Contents/Info.plist", "starts with two"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.read("-v.app/Contents/Info.plist") == "starts with a dash")
        #expect(scratch.read("--help.app/Contents/Info.plist") == "starts with two")
    }

    @Test func aNameThatWouldMatchAGlobIsNotExtractedByAnotherNamesPattern() throws {
        let scratch = try Scratch()
        // only the first has an icon we want; the pattern for it must not pull in the second
        let archive = try scratch.makeArchive([
            ArchiveMember("./a[1].app/Contents/Info.plist", "literal"),
            ArchiveMember("./a1.app/Contents/Info.plist", "a different app"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted.count == 2)
        #expect(scratch.read("a[1].app/Contents/Info.plist") == "literal")
        #expect(scratch.read("a1.app/Contents/Info.plist") == "a different app")
    }

    @Test func manyApplicationsAreExtractedInBatches() throws {
        let scratch = try Scratch()
        let members = (0 ..< 450).map { ArchiveMember("./App\($0).app/Contents/Info.plist", "plist \($0)") }
        let archive = try scratch.makeArchive(members)
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted.count == 450)
        #expect(scratch.read("App449.app/Contents/Info.plist") == "plist 449")
    }

    @Test func anArchiveWithNothingWeWantSucceedsAndExtractsNothing() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive([ArchiveMember("./usr/bin/tool", "x")])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted.isEmpty)
    }

    @Test func theWorkingDirectoryIsNotChanged() throws {
        let scratch = try Scratch()
        let before = FileManager.default.currentDirectoryPath
        let archive = try scratch.makeArchive(good)
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(FileManager.default.currentDirectoryPath == before)
    }

    // MARK: hostile archives

    /// pax stops "../x" but not "sub/../../x", which wrote a file outside the extraction directory
    @Test func anEntryThatEscapesThroughADotDotInTheMiddleRefusesTheArchive() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive(good + [
            ArchiveMember("sub/../../escaped.app/Contents/Resources/x.icns", "ESCAPED"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == -996)
        #expect(scratch.outsideFiles.isEmpty, "outside: \(scratch.outsideFiles)")
        // nothing at all is extracted from an archive like that, not even the good members
        #expect(scratch.extracted.isEmpty)
    }

    @Test func anEntryWithALeadingDotDotRefusesTheArchive() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive(good + [ArchiveMember("../escaped.app/Contents/Info.plist", "ESCAPED")])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == -996)
        #expect(scratch.outsideFiles.isEmpty)
        #expect(scratch.extracted.isEmpty)
    }

    @Test func aDotDotAtTheEndRefusesTheArchive() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive(good + [ArchiveMember("Good.app/Contents/Resources/..", "")])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == -996)
    }

    @Test func aNameWithANewlineRefusesTheArchive() throws {
        let scratch = try Scratch()
        // the listing has one name per line, so a newline could fake a second entry
        let archive = try scratch.makeArchive(good + [
            ArchiveMember("harmless\n../../evil.app/Contents/Info.plist", "ESCAPED"),
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) != 0)
        #expect(scratch.outsideFiles.isEmpty)
        #expect(scratch.extracted.isEmpty)
    }

    @Test func anAbsoluteNameDoesNotWriteWhereItPoints() throws {
        let scratch = try Scratch()
        let target = scratch.root + "/absolute.app/Contents/Info.plist"
        let archive = try scratch.makeArchive(good + [ArchiveMember(target, "ABSOLUTE")])
        _ = extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir)
        #expect(!FileManager.default.fileExists(atPath: target))
    }

    @Test func aSymlinkCannotBeUsedToWriteOutsideTheExportDirectory() throws {
        let scratch = try Scratch()
        let outside = scratch.root + "/outside-dir"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        let archive = try scratch.makeArchive(good + [
            ArchiveMember("./Link.app/Contents/Resources/x.icns", symlinkTo: outside),
            ArchiveMember("./Link.app/Contents/Resources/x.icns/planted.icns", "PLANTED"),
        ])
        _ = extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: outside))?.isEmpty == true)
    }

    // MARK: things that aren't usable archives

    @Test func aFileThatIsNotAnArchiveCannotBeListed() throws {
        let scratch = try Scratch()
        let path = scratch.root + "/garbage"
        try Data("this is not an archive".utf8).write(to: URL(fileURLWithPath: path))
        #expect(extractAppBitsFromPkgArchive(path, exportDir: scratch.exportDir) == -997)
        #expect(scratch.extracted.isEmpty)
    }

    @Test func aMissingArchiveIsReported() throws {
        let scratch = try Scratch()
        #expect(extractAppBitsFromPkgArchive(scratch.root + "/nope.tar.gz", exportDir: scratch.exportDir) == -999)
    }

    @Test func aMissingExportDirectoryIsReported() throws {
        let scratch = try Scratch()
        let archive = try scratch.makeArchive(good)
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.root + "/nope") == -998)
    }
}

// MARK: extraction from Apple Archives

struct extractAppBitsFromAppleArchiveTests {
    private func makeAppleArchive(_ scratch: Scratch, files: [String: String]) throws -> String {
        let source = scratch.root + "/src"
        for (path, text) in files {
            let full = (source as NSString).appendingPathComponent(path)
            try FileManager.default.createDirectory(
                atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try text.write(toFile: full, atomically: true, encoding: .utf8)
        }
        let archive = scratch.root + "/Payload.aar"
        let result = runCLI("/usr/bin/aa", arguments: ["archive", "-d", source, "-o", archive])
        try #require(result.exitcode == 0, "aa archive failed: \(result.error)")
        return archive
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/aa")))
    func extractsOnlyTheApplicationBitsByExactName() throws {
        let scratch = try Scratch()
        let archive = try makeAppleArchive(scratch, files: [
            "Good.app/Contents/Info.plist": "good plist",
            "Good.app/Contents/Resources/Good.icns": "good icon",
            "Good.app/Contents/Resources/junk.txt": "junk",
            "Foo [beta] (1).app/Contents/Info.plist": "brackets",
            "usr/bin/tool": "tool",
        ])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted == [
            "Foo [beta] (1).app/Contents/Info.plist",
            "Good.app/Contents/Info.plist",
            "Good.app/Contents/Resources/Good.icns",
        ])
        #expect(scratch.read("Foo [beta] (1).app/Contents/Info.plist") == "brackets")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/aa")))
    func anAppleArchiveWithNothingWeWantSucceeds() throws {
        let scratch = try Scratch()
        let archive = try makeAppleArchive(scratch, files: ["usr/bin/tool": "tool"])
        #expect(extractAppBitsFromPkgArchive(archive, exportDir: scratch.exportDir) == 0)
        #expect(scratch.extracted.isEmpty)
    }
}

// MARK: finding an app's icon

struct findIconForAppTests {
    /// Makes an app bundle in the scratch directory and returns its path
    private func makeApp(
        _ scratch: Scratch,
        name: String = "Demo",
        info: PlistDict? = ["CFBundleIconFile": "AppIcon"],
        icons: [String: String] = ["AppIcon.icns": "icon"]
    ) throws -> String {
        let app = scratch.root + "/\(name).app"
        try FileManager.default.createDirectory(atPath: app + "/Contents/Resources", withIntermediateDirectories: true)
        if let info {
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
        }
        for (iconName, contents) in icons {
            try contents.write(toFile: app + "/Contents/Resources/" + iconName, atomically: true, encoding: .utf8)
        }
        return app
    }

    // MARK: ordinary apps

    @Test func findsTheIconNamedByCFBundleIconFileAddingTheExtension() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch)
        #expect(findIconForApp(app) == app + "/Contents/Resources/AppIcon.icns")
    }

    @Test func findsTheIconWhenTheNameHasAnExtension() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, info: ["CFBundleIconFile": "Custom.icns"], icons: ["Custom.icns": "icon"])
        #expect(findIconForApp(app) == app + "/Contents/Resources/Custom.icns")
    }

    @Test func usesCFBundleIconNameWhenThereIsNoCFBundleIconFile() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, info: ["CFBundleIconName": "Named"], icons: ["Named.icns": "icon"])
        #expect(findIconForApp(app) == app + "/Contents/Resources/Named.icns")
    }

    @Test func fallsBackToTheNameOfTheApp() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, name: "Plain", info: [:], icons: ["Plain.app.icns": "icon"])
        // the fallback is the app's file name, "Plain.app", which already has an extension
        #expect(findIconForApp(app) == nil)
        try "icon".write(toFile: app + "/Contents/Resources/Plain.app", atomically: true, encoding: .utf8)
        #expect(findIconForApp(app) == app + "/Contents/Resources/Plain.app")
    }

    @Test func noIconFileMeansNoIcon() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, icons: [:])
        #expect(findIconForApp(app) == nil)
    }

    @Test func aMissingInfoPlistMeansNoIcon() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, info: nil)
        #expect(findIconForApp(app) == nil)
    }

    @Test func somethingThatIsNotADirectoryMeansNoIcon() throws {
        let scratch = try Scratch()
        try "x".write(toFile: scratch.root + "/file.app", atomically: true, encoding: .utf8)
        #expect(findIconForApp(scratch.root + "/file.app") == nil)
        #expect(findIconForApp(scratch.root + "/missing.app") == nil)
    }

    @Test func aSymlinkInsideTheBundleIsFollowed() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, info: ["CFBundleIconFile": "Link"], icons: ["Real.icns": "icon"])
        try FileManager.default.createSymbolicLink(
            atPath: app + "/Contents/Resources/Link.icns", withDestinationPath: "Real.icns"
        )
        #expect(findIconForApp(app) == app + "/Contents/Resources/Link.icns")
    }

    @Test func aDotDotThatStaysInsideTheBundleIsFine() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, info: ["CFBundleIconFile": "../Resources/AppIcon.icns"])
        #expect(findIconForApp(app) != nil)
    }

    @Test func anAppThatIsItselfASymlinkToTheRealBundleWorks() throws {
        let scratch = try Scratch()
        let real = try makeApp(scratch, name: "Real")
        let link = scratch.root + "/Link.app"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        #expect(findIconForApp(link) == link + "/Contents/Resources/AppIcon.icns")
    }

    // MARK: apps that try to make us read something else

    private func plantOutsideImage(_ scratch: Scratch) throws -> String {
        let outside = scratch.root + "/private-image.heic"
        try "PRIVATE".write(toFile: outside, atomically: true, encoding: .utf8)
        return outside
    }

    /// This used to return the path, and ImageIO would then read the image it points at
    @Test func aSymlinkToAFileOutsideTheBundleIsIgnored() throws {
        let scratch = try Scratch()
        let outside = try plantOutsideImage(scratch)
        let app = try makeApp(scratch, icons: [:])
        try FileManager.default.createSymbolicLink(atPath: app + "/Contents/Resources/AppIcon.icns", withDestinationPath: outside)
        #expect(findIconForApp(app) == nil)
    }

    @Test func aChainOfSymlinksThatEndsOutsideTheBundleIsIgnored() throws {
        let scratch = try Scratch()
        let outside = try plantOutsideImage(scratch)
        let app = try makeApp(scratch, icons: [:])
        try FileManager.default.createSymbolicLink(atPath: app + "/Contents/Resources/Hop.icns", withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(atPath: app + "/Contents/Resources/AppIcon.icns", withDestinationPath: "Hop.icns")
        #expect(findIconForApp(app) == nil)
    }

    @Test func aResourcesDirectoryThatIsASymlinkOutsideTheBundleIsIgnored() throws {
        let scratch = try Scratch()
        let elsewhere = scratch.root + "/elsewhere"
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        try "icon".write(toFile: elsewhere + "/AppIcon.icns", atomically: true, encoding: .utf8)
        let app = try makeApp(scratch, icons: [:])
        try FileManager.default.removeItem(atPath: app + "/Contents/Resources")
        try FileManager.default.createSymbolicLink(atPath: app + "/Contents/Resources", withDestinationPath: elsewhere)
        #expect(findIconForApp(app) == nil)
    }

    /// an icon name from the app's own Info.plist can climb out of the bundle without any symlink
    @Test func anIconNameWithDotDotThatLeavesTheBundleIsIgnored() throws {
        let scratch = try Scratch()
        _ = try plantOutsideImage(scratch)
        // from Demo.app/Contents/Resources: up to Contents, Demo.app, and the scratch directory
        let app = try makeApp(scratch, info: ["CFBundleIconFile": "../../../private-image.heic"], icons: [:])
        #expect(FileManager.default.fileExists(atPath: app + "/Contents/Resources/../../../private-image.heic"))
        #expect(findIconForApp(app) == nil)
    }

    @Test func anAbsoluteIconNameCannotReachOutsideTheBundle() throws {
        let scratch = try Scratch()
        let outside = try plantOutsideImage(scratch)
        let app = try makeApp(scratch, info: ["CFBundleIconFile": outside], icons: [:])
        #expect(findIconForApp(app) == nil)
    }

    @Test func aSiblingDirectoryWhoseNameStartsLikeTheAppIsOutside() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, icons: [:])
        let sibling = app + "-evil"
        try FileManager.default.createDirectory(atPath: sibling, withIntermediateDirectories: true)
        try "icon".write(toFile: sibling + "/x.icns", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: app + "/Contents/Resources/AppIcon.icns", withDestinationPath: sibling + "/x.icns"
        )
        #expect(findIconForApp(app) == nil)
    }

    @Test func aDanglingSymlinkIsIgnored() throws {
        let scratch = try Scratch()
        let app = try makeApp(scratch, icons: [:])
        try FileManager.default.createSymbolicLink(
            atPath: app + "/Contents/Resources/AppIcon.icns", withDestinationPath: scratch.root + "/nowhere"
        )
        #expect(findIconForApp(app) == nil)
    }

    @Test func anInfoPlistThatIsASymlinkOutsideTheBundleIsNotRead() throws {
        let scratch = try Scratch()
        let outsidePlist = scratch.root + "/other.plist"
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIconFile": "AppIcon"], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: outsidePlist))
        let app = try makeApp(scratch, info: nil)
        try FileManager.default.createSymbolicLink(atPath: app + "/Contents/Info.plist", withDestinationPath: outsidePlist)
        #expect(findIconForApp(app) == nil)
    }
}

// MARK: icons in bundle-style packages

struct bundlePkgIconTests {
    /// Makes a bundle-style component package at `path` (like Foo.pkg) that contains the
    /// applications named in `apps`, each with an Info.plist and an icon
    private func makeComponentPkg(_ scratch: Scratch, at path: String, apps: [String]) throws {
        let contents = path + "/Contents"
        try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)

        // the files that would be installed, as a directory to make a BOM from
        let stage = scratch.root + "/stage-\(UUID().uuidString)"
        var members = [ArchiveMember]()
        for app in apps {
            let base = "\(app).app/Contents"
            try FileManager.default.createDirectory(atPath: "\(stage)/\(base)/Resources", withIntermediateDirectories: true)
            let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIconFile</key><string>AppIcon</string></dict></plist>"
            try plist.write(toFile: "\(stage)/\(base)/Info.plist", atomically: true, encoding: .utf8)
            try "icon of \(app)".write(toFile: "\(stage)/\(base)/Resources/AppIcon.icns", atomically: true, encoding: .utf8)
            members.append(ArchiveMember("./\(base)/Info.plist", plist))
            members.append(ArchiveMember("./\(base)/Resources/AppIcon.icns", "icon of \(app)"))
        }
        let bom = runCLI("/usr/bin/mkbom", arguments: [stage, contents + "/Archive.bom"])
        try #require(bom.exitcode == 0, "mkbom failed: \(bom.error)")
        let archive = try scratch.makeArchive(members, name: "payload-\(UUID().uuidString)")
        try FileManager.default.moveItem(atPath: archive, toPath: contents + "/Archive.pax.gz")
        try FileManager.default.removeItem(atPath: stage)
    }

    /// The icon text for each icon found, which says which app it came from
    private func iconTexts(_ paths: [String]) -> [String] {
        return paths.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.sorted()
    }

    @Test func aSimpleBundlePkgYieldsItsIcon() throws {
        let scratch = try Scratch()
        let pkg = scratch.root + "/Simple.pkg"
        try makeComponentPkg(scratch, at: pkg, apps: ["Demo"])
        #expect(iconTexts(extractAppIconsFromBundlePkg(pkg)) == ["icon of Demo"])
    }

    /// The condition was `hasSuffix(".pkg"), hasSuffix(".mpkg")`, which no name can satisfy
    @Test func aMetaPkgYieldsTheIconsOfItsComponentPkgs() throws {
        let scratch = try Scratch()
        let meta = scratch.root + "/Meta.mpkg"
        try makeComponentPkg(scratch, at: meta + "/Contents/Packages/First.pkg", apps: ["First"])
        try makeComponentPkg(scratch, at: meta + "/Contents/Packages/Second.pkg", apps: ["Second"])
        #expect(iconTexts(extractAppIconsFromBundlePkg(meta)) == ["icon of First", "icon of Second"])
    }

    @Test func componentPkgsAreFoundInsideAMetaPkg() throws {
        let scratch = try Scratch()
        let meta = scratch.root + "/Meta.mpkg"
        let component = meta + "/Contents/Packages/Only.pkg"
        try makeComponentPkg(scratch, at: component, apps: ["Only"])
        let found = findInfoPlistPathsInBundlePkg(meta)
        #expect(Array(found.keys) == [component])
        #expect(found[component] == ["./Only.app/Contents/Info.plist"])
    }

    @Test func aMetaPkgInsideAMetaPkgIsSearchedToo() throws {
        let scratch = try Scratch()
        let outer = scratch.root + "/Outer.mpkg"
        let inner = outer + "/Contents/Packages/Inner.mpkg"
        try makeComponentPkg(scratch, at: outer + "/Contents/Packages/Top.pkg", apps: ["Top"])
        try makeComponentPkg(scratch, at: inner + "/Contents/Packages/Deep.pkg", apps: ["Deep"])
        #expect(iconTexts(extractAppIconsFromBundlePkg(outer)) == ["icon of Deep", "icon of Top"])
    }

    @Test func aComponentPkgWithSeveralAppsYieldsAllTheirIcons() throws {
        let scratch = try Scratch()
        let meta = scratch.root + "/Meta.mpkg"
        try makeComponentPkg(scratch, at: meta + "/Contents/Packages/Both.pkg", apps: ["Alpha", "Beta"])
        #expect(iconTexts(extractAppIconsFromBundlePkg(meta)) == ["icon of Alpha", "icon of Beta"])
    }

    @Test func aMetaPkgWithNoApplicationsYieldsNothing() throws {
        let scratch = try Scratch()
        let meta = scratch.root + "/Meta.mpkg"
        try FileManager.default.createDirectory(atPath: meta + "/Contents/Packages/Empty.pkg/Contents", withIntermediateDirectories: true)
        try "not a package".write(toFile: meta + "/Contents/Packages/readme.pkg.txt", atomically: true, encoding: .utf8)
        #expect(findInfoPlistPathsInBundlePkg(meta).isEmpty)
        #expect(extractAppIconsFromBundlePkg(meta).isEmpty)
    }

    @Test func directoriesThatMerelyContainPkgInTheirNameAreNotPackages() throws {
        let scratch = try Scratch()
        let meta = scratch.root + "/Meta.mpkg"
        // "Fake.pkg.d" and "mpkgs" don't end in .pkg or .mpkg
        try makeComponentPkg(scratch, at: meta + "/Contents/Packages/Fake.pkg.d", apps: ["Fake"])
        try makeComponentPkg(scratch, at: meta + "/Contents/Packages/mpkgs", apps: ["Fake2"])
        #expect(findInfoPlistPathsInBundlePkg(meta).isEmpty)
    }
}

// MARK: cleaning up after pkgutil --bom

struct pkgutilBomDirectoryTests {
    @Test func aBomDirectlyInTheTemporaryDirectory() {
        #expect(
            pkgutilBomDirectory(for: "/tmp/Foo.pkg.boms.AbC123/Bom", pkgPath: "/some/where/Foo.pkg")
                == "/tmp/Foo.pkg.boms.AbC123"
        )
    }

    @Test func aBomInsideAComponentOfADistributionPackage() {
        #expect(
            pkgutilBomDirectory(for: "/tmp/Foo.pkg.boms.2Rxa1z/FooComponent.pkg/Bom", pkgPath: "/x/Foo.pkg")
                == "/tmp/Foo.pkg.boms.2Rxa1z"
        )
    }

    @Test func aBomTwoLevelsDown() {
        #expect(
            pkgutilBomDirectory(for: "/tmp/Foo.pkg.boms.x/Outer.pkg/Inner.pkg/Bom", pkgPath: "/x/Foo.pkg")
                == "/tmp/Foo.pkg.boms.x"
        )
    }

    @Test func aDirectoryForADifferentPackageIsNotOurs() {
        #expect(pkgutilBomDirectory(for: "/tmp/Other.pkg.boms.AbC123/Bom", pkgPath: "/x/Foo.pkg") == nil)
    }

    @Test func namesThatOnlyPartlyMatchAreNotOurs() {
        for directory in [
            "Foo.pkg.boms.", // nothing after the dot
            "Foo.pkg.boms", // no suffix at all
            "Foo.pkg.boms.Ab-C", // not the characters mkdtemp uses
            "Foo.pkg.boms.Ab C",
            "xFoo.pkg.boms.AbC", // starts with something else
            "Foo.pkg.boms.AbC.old", // ends with something else
            "Foo.pkgXboms.AbC", // the dots have to be dots
            "foo.pkg.boms.AbC", // case matters
        ] {
            #expect(pkgutilBomDirectory(for: "/tmp/\(directory)/Bom", pkgPath: "/x/Foo.pkg") == nil, "\(directory)")
        }
    }

    @Test func packageNamesWithPatternCharactersAreMatchedLiterally() {
        #expect(
            pkgutilBomDirectory(for: "/tmp/A+B (1).pkg.boms.xyz/Bom", pkgPath: "/x/A+B (1).pkg")
                == "/tmp/A+B (1).pkg.boms.xyz"
        )
        // "." in the package name is not "any character"
        #expect(pkgutilBomDirectory(for: "/tmp/AXpkg.boms.xyz/Bom", pkgPath: "/x/A.pkg") == nil)
    }

    @Test func aBomTooFarBelowIsNotFound() {
        #expect(
            pkgutilBomDirectory(for: "/tmp/Foo.pkg.boms.x/a/b/c/Bom", pkgPath: "/x/Foo.pkg") == nil
        )
    }

    @Test func pathsWithNoSuchDirectoryAreNotFound() {
        #expect(pkgutilBomDirectory(for: "/Bom", pkgPath: "/x/Foo.pkg") == nil)
        #expect(pkgutilBomDirectory(for: "Bom", pkgPath: "/x/Foo.pkg") == nil)
        #expect(pkgutilBomDirectory(for: "", pkgPath: "/x/Foo.pkg") == nil)
        #expect(pkgutilBomDirectory(for: "/tmp/Bom", pkgPath: "/x/Foo.pkg") == nil)
    }
}

struct flatPkgTemporaryFilesTests {
    /// Directories pkgutil may have left for `pkgName`, in the places it may have put them
    private func leftovers(for pkgName: String) -> [String] {
        var found = [String]()
        for directory in Set(["/tmp", NSTemporaryDirectory()]) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            found += names.filter { $0.hasPrefix(pkgName + ".boms.") }.map { directory + "/" + $0 }
        }
        return found
    }

    /// Makes a component package, with the apps named in `apps`, at `path`
    private func makeComponentPkg(_ scratch: Scratch, apps: [String], at path: String) throws {
        let root = scratch.root + "/root-\(UUID().uuidString)"
        // every package has something in it, even if it has no applications
        try FileManager.default.createDirectory(atPath: root + "/usr/local/share", withIntermediateDirectories: true)
        try "readme".write(toFile: root + "/usr/local/share/readme.txt", atomically: true, encoding: .utf8)
        for app in apps {
            let contents = "\(root)/Applications/\(app).app/Contents"
            try FileManager.default.createDirectory(atPath: contents + "/Resources", withIntermediateDirectories: true)
            let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIconFile</key><string>AppIcon</string></dict></plist>"
            try plist.write(toFile: contents + "/Info.plist", atomically: true, encoding: .utf8)
            try "icon of \(app)".write(toFile: contents + "/Resources/AppIcon.icns", atomically: true, encoding: .utf8)
        }
        let result = runCLI("/usr/bin/pkgbuild", arguments: [
            "--root", root, "--identifier", "test.\(UUID().uuidString)", "--version", "1", path,
        ])
        try #require(result.exitcode == 0, "pkgbuild failed: \(result.error)")
    }

    private func iconTexts(_ paths: [String]) -> [String] {
        return paths.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.sorted()
    }

    @Test func noTemporaryDirectoryIsLeftBehindForAComponentPackage() throws {
        let scratch = try Scratch()
        let name = "iconutilsTests-\(UUID().uuidString).pkg"
        let pkg = scratch.root + "/" + name
        try makeComponentPkg(scratch, apps: ["Demo"], at: pkg)
        defer { for directory in leftovers(for: name) {
            try? FileManager.default.removeItem(atPath: directory)
        } }

        #expect(iconTexts(extractAppIconsFromFlatPkg(pkg)) == ["icon of Demo"])
        #expect(leftovers(for: name).isEmpty, "left behind: \(leftovers(for: name))")
    }

    @Test func noTemporaryDirectoryIsLeftBehindWhenThereAreNoApplications() throws {
        let scratch = try Scratch()
        let name = "iconutilsTests-\(UUID().uuidString).pkg"
        let pkg = scratch.root + "/" + name
        try makeComponentPkg(scratch, apps: [], at: pkg)
        defer { for directory in leftovers(for: name) {
            try? FileManager.default.removeItem(atPath: directory)
        } }

        #expect(extractAppIconsFromFlatPkg(pkg).isEmpty)
        #expect(leftovers(for: name).isEmpty, "left behind: \(leftovers(for: name))")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/productbuild")))
    func noTemporaryDirectoryIsLeftBehindForADistributionPackage() throws {
        let scratch = try Scratch()
        let first = scratch.root + "/first.pkg"
        let second = scratch.root + "/second.pkg"
        try makeComponentPkg(scratch, apps: ["Alpha"], at: first)
        try makeComponentPkg(scratch, apps: ["Beta"], at: second)
        let name = "iconutilsTests-\(UUID().uuidString).pkg"
        let distribution = scratch.root + "/" + name
        let build = runCLI("/usr/bin/productbuild", arguments: ["--package", first, "--package", second, distribution])
        try #require(build.exitcode == 0, "productbuild failed: \(build.error)")
        defer { for directory in leftovers(for: name) {
            try? FileManager.default.removeItem(atPath: directory)
        } }

        #expect(iconTexts(extractAppIconsFromFlatPkg(distribution)) == ["icon of Alpha", "icon of Beta"])
        #expect(leftovers(for: name).isEmpty, "left behind: \(leftovers(for: name))")
    }
}
