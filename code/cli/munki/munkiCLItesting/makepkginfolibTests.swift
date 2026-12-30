//
//  makepkginfolibTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 5/9/25.
//

import Testing

struct pkginfolibTests {
    @Test func getOneMinimumOSVersionFromInstalls() {
        let pkginfo: PlistDict = [
            "installs": [
                ["minosversion": "10.11.0"],
            ],
        ]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == "10.11.0")
    }

    @Test func getHighestMinimumOSVersionFromInstalls() {
        let pkginfo: PlistDict = [
            "installs": [
                ["minosversion": "11.0"],
                ["minosversion": "10.15.0"],
            ],
        ]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == "11.0")
    }

    @Test func getHighestMinimumOSVersionFromInstallsAndPkginfoHigher() {
        let pkginfo: PlistDict = [
            "installs": [
                ["minosversion": "11.0"],
                ["minosversion": "10.15.0"],
            ],
            "minimum_os_version": "12.0",
        ]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == "12.0")
    }

    @Test func getHighestMinimumOSVersionFromInstallsAndPkginfoLower() {
        let pkginfo: PlistDict = [
            "installs": [
                ["minosversion": "11.0"],
                ["minosversion": "10.15.0"],
            ],
            "minimum_os_version": "10.7",
        ]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == "11.0")
    }

    @Test func getHighestMinimumOSVersionFromEmptyInstallsIsNil() {
        let pkginfo: PlistDict = [:]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == nil)
    }

    @Test func getHighestMinimumOSVersionFromStageOsInstallerIsNil() {
        let pkginfo: PlistDict = [
            "installer_type": "stage_os_installer",
            "installs": [
                ["minosversion": "11.0"],
                ["minosversion": "10.15.0"],
            ],
            "minimum_os_version": "10.7",
        ]
        #expect(getMinimumOSVersionFromInstallsApps(pkginfo) == nil)
    }
}

struct forceInstallAfterDateTests {
    /// Clients only honor this key when it is a date, not a string
    @Test func forceInstallAfterDateIsStoredAsDate() throws {
        let options = try PkginfoOptions(
            override: .parse([]),
            script: .parse([]),
            dmg: .parse([]),
            pkg: .parse([]),
            force: .parse(["--force_install_after_date", "2030-01-01T12:00:00Z"]),
            installs: .parse([]),
            type: .parse([]),
            other: .parse([]),
            hidden: .parse([])
        )
        let pkginfo = try makepkginfo(nil, options: options)
        let expected = ISO8601DateFormatter().date(from: "2030-01-01T12:00:00Z")
        #expect(pkginfo["force_install_after_date"] as? Date == expected)
    }
}

/// Makes a disk image of the folder `source`. `hdiutil create` sometimes fails when other disk image
/// operations are going on at the same time ("Directory not empty"), so it's tried a few times.
func createTestDiskImage(from source: String, format: String, volumeName: String, at image: String) throws {
    var lastError = ""
    for attempt in 1 ... 4 {
        try? FileManager.default.removeItem(atPath: image)
        let result = runCLI("/usr/bin/hdiutil", arguments: [
            "create", "-srcfolder", source, "-format", format, "-volname", volumeName, "-ov", image,
        ])
        if result.exitcode == 0 {
            return
        }
        lastError = result.error
        if attempt < 4 {
            usleep(UInt32(300_000 * attempt))
        }
    }
    throw MunkiError("hdiutil create failed: \(lastError)")
}

/// Removes a scratch directory that has disk images in it, after detaching any of them that are
/// still attached (a test that fails partway can leave one attached)
func cleanUpDiskImageScratch(_ scratch: String) {
    let name = (scratch as NSString).lastPathComponent
    if let info = try? hdiutilInfo() {
        for image in info["images"] as? [PlistDict] ?? [] {
            if let imagePath = image["image-path"] as? String, imagePath.contains(name) {
                detachDevices((image["system-entities"] as? [PlistDict] ?? []).compactMap { $0["dev-entry"] as? String })
            }
        }
    }
    try? FileManager.default.removeItem(atPath: scratch)
}

struct writableDiskImageTests {
    /// Makes a disk image of the given format holding a small application, in a scratch directory.
    /// Returns the path to the image, and the scratch directory to clean up.
    private func makeDiskImage(format: String) throws -> (image: String, scratch: String) {
        let scratch = NSTemporaryDirectory() + "pkginfo-dmg-" + UUID().uuidString
        let appContents = scratch + "/source/Foo.app/Contents"
        try FileManager.default.createDirectory(atPath: appContents, withIntermediateDirectories: true)
        let info: PlistDict = [
            "CFBundleName": "Foo", "CFBundleIdentifier": "com.example.foo", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
        ]
        try plistToData(info).write(to: URL(fileURLWithPath: appContents + "/Info.plist"))
        let image = scratch + "/Foo-\(format).dmg"
        try createTestDiskImage(from: scratch + "/source", format: format, volumeName: "FooVol", at: image)
        return (image, scratch)
    }

    private func options(_ hidden: [String] = []) throws -> PkginfoOptions {
        return try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
            force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]),
            hidden: .parse(hidden)
        )
    }

    @Test func aReadOnlyDiskImageGetsAHash() throws {
        let (image, scratch) = try makeDiskImage(format: "UDZO")
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(image, options: options())
        #expect((pkginfo["installer_item_hash"] as? String)?.count == 64)
        #expect(pkginfo["installer_item_size"] is Int)
    }

    @Test func aWritableDiskImageGetsNoHashAtAll() throws {
        let (image, scratch) = try makeDiskImage(format: "UDRW")
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(image, options: options())
        #expect(pkginfo["installer_item_hash"] == nil)
        // the rest of the pkginfo is still made
        #expect(pkginfo["name"] as? String == "Foo")
        #expect(pkginfo["installer_item_size"] is Int)
    }

    @Test func aWritableDiskImageGetsNoHashEvenWhenWarningsAreOff() throws {
        let (image, scratch) = try makeDiskImage(format: "UDRW")
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(image, options: options(["--no-print-warnings"]))
        #expect(pkginfo["installer_item_hash"] == nil)
    }
}

struct minimumMunkiVersionTests {
    @Test func noCurrentVersionMeansTheRequiredOne() {
        #expect(minimumMunkiVersion(atLeast: "6.2", current: nil) == "6.2")
    }

    @Test func anOlderCurrentVersionIsRaised() {
        for current in ["0", "2.2", "6.0", "6.1.9", "5.9.9.9"] {
            #expect(minimumMunkiVersion(atLeast: "6.2", current: current) == "6.2", "\(current)")
        }
    }

    @Test func aNewerOrEqualCurrentVersionIsKept() {
        for current in ["6.2", "6.2.0", "6.3", "7.0", "7.0.1"] {
            #expect(minimumMunkiVersion(atLeast: "6.2", current: current) == current, "\(current)")
        }
    }

    @Test func versionsAreComparedAsNumbersNotAsText() {
        // "10.0" sorts before "6.2" as text
        #expect(minimumMunkiVersion(atLeast: "6.2", current: "10.0") == "10.0")
        #expect(minimumMunkiVersion(atLeast: "6.2", current: "6.10") == "6.10")
    }
}

struct uninstallerPackageTests {
    private func options(_ pkgArguments: [String], other: [String] = []) throws -> PkginfoOptions {
        return try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse(pkgArguments),
            force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse(other),
            hidden: .parse([])
        )
    }

    /// Makes a disk image with an application on it, and a stand-in uninstaller item, in a scratch directory
    private func makeItems() throws -> (installer: String, uninstaller: String, scratch: String) {
        let scratch = NSTemporaryDirectory() + "pkginfo-uninstall-" + UUID().uuidString
        let appContents = scratch + "/source/Foo.app/Contents"
        try FileManager.default.createDirectory(atPath: appContents, withIntermediateDirectories: true)
        let info: PlistDict = [
            "CFBundleName": "Foo", "CFBundleIdentifier": "com.example.foo", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
        ]
        try plistToData(info).write(to: URL(fileURLWithPath: appContents + "/Info.plist"))
        let installer = scratch + "/Foo.dmg"
        try createTestDiskImage(from: scratch + "/source", format: "UDZO", volumeName: "FooVol", at: installer)
        let uninstaller = scratch + "/Uninstall-Foo.pkg"
        try Data("pretend uninstaller".utf8).write(to: URL(fileURLWithPath: uninstaller))
        return (installer, uninstaller, scratch)
    }

    @Test func anUninstallerPackageRequiresMunki62() throws {
        let (installer, uninstaller, scratch) = try makeItems()
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(installer, options: options(["--uninstallerpkg", uninstaller]))
        #expect(pkginfo["uninstall_method"] as? String == "uninstall_package")
        #expect(pkginfo["minimum_munki_version"] as? String == "6.2")
        #expect(pkginfo["uninstaller_item_location"] as? String == "Uninstall-Foo.pkg")
    }

    @Test func withoutAnUninstallerPackageNoMinimumVersionIsSet() throws {
        let (installer, _, scratch) = try makeItems()
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(installer, options: options([]))
        #expect(pkginfo["minimum_munki_version"] == nil)
    }

    @Test func aHigherMinimumVersionGivenOnTheCommandLineIsKept() throws {
        let (installer, uninstaller, scratch) = try makeItems()
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(
            installer, options: options(["--uninstallerpkg", uninstaller], other: ["--minimum-munki-version", "7.0"])
        )
        #expect(pkginfo["minimum_munki_version"] as? String == "7.0")
    }
}

struct pkgsPathTests {
    @Test func pathRelativeToADirectoryUsesWholeComponents() {
        #expect(pathRelative("/repo/pkgs/apps/Foo.dmg", toDirectory: "/repo/pkgs") == "apps/Foo.dmg")
        #expect(pathRelative("/repo/pkgs/Foo.dmg", toDirectory: "/repo/pkgs") == "Foo.dmg")
        #expect(pathRelative("/repo/pkgs-old/Foo.dmg", toDirectory: "/repo/pkgs") == nil)
        #expect(pathRelative("/repo/other/Foo.dmg", toDirectory: "/repo/pkgs") == nil)
        #expect(pathRelative("/repo/pkgs", toDirectory: "/repo/pkgs") == nil)
        #expect(pathRelative("/repo", toDirectory: "/repo/pkgs") == nil)
    }

    @Test func theNearestPkgsDirectoryAboveTheItemIsUsed() {
        #expect(pathBelowNearestPkgsDirectory("/Volumes/munki_repo/pkgs/apps/Foo.dmg") == "apps/Foo.dmg")
        #expect(pathBelowNearestPkgsDirectory("/pkgs/Foo.dmg") == "Foo.dmg")
        // a repo that is itself somewhere with a "pkgs" in its path
        #expect(pathBelowNearestPkgsDirectory("/Users/x/pkgs/repo/pkgs/apps/Foo.dmg") == "apps/Foo.dmg")
        // the item's own name doesn't count as a pkgs directory
        #expect(pathBelowNearestPkgsDirectory("/repo/apps/pkgs") == nil)
        #expect(pathBelowNearestPkgsDirectory("/repo/pkgs-old/Foo.dmg") == nil)
        #expect(pathBelowNearestPkgsDirectory("/Foo.dmg") == nil)
    }

    // MARK: with real files

    private func makeRepo(_ files: [String]) throws -> String {
        let root = NSTemporaryDirectory() + "pkgspath-" + UUID().uuidString
        for file in files {
            let path = root + "/" + file
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        }
        return root
    }

    @Test func aFileRepoGivesThePathBelowItsPkgsDirectory() throws {
        let root = try makeRepo(["pkgs/apps/Foo.dmg", "pkgs/Bar.pkg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let repoURL = URL(fileURLWithPath: root).absoluteString
        #expect(repoPkgPath(root + "/pkgs/apps/Foo.dmg", repoURL: repoURL) == "apps/Foo.dmg")
        #expect(repoPkgPath(root + "/pkgs/Bar.pkg", repoURL: repoURL) == "Bar.pkg")
    }

    @Test func aRepoOnAShareOrNoRepoStillGetsTheSubdirectory() throws {
        // this used to give just "Foo.dmg" unless repo_url was a file URL
        let root = try makeRepo(["pkgs/apps/Foo.dmg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let item = root + "/pkgs/apps/Foo.dmg"
        #expect(repoPkgPath(item, repoURL: "smb://server/munki_repo") == "apps/Foo.dmg")
        #expect(repoPkgPath(item, repoURL: "https://example.com/repo") == "apps/Foo.dmg")
        #expect(repoPkgPath(item, repoURL: nil) == "apps/Foo.dmg")
    }

    @Test func aFileOutsideAnyPkgsDirectoryGetsJustItsName() throws {
        let root = try makeRepo(["downloads/Foo.dmg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(repoPkgPath(root + "/downloads/Foo.dmg", repoURL: nil) == "Foo.dmg")
        #expect(repoPkgPath(root + "/downloads/Foo.dmg", repoURL: URL(fileURLWithPath: root).absoluteString) == "Foo.dmg")
    }

    @Test func aSiblingDirectoryWhoseNameStartsWithPkgsIsNotThePkgsDirectory() throws {
        let root = try makeRepo(["pkgs-old/Foo.dmg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let repoURL = URL(fileURLWithPath: root).absoluteString
        #expect(repoPkgPath(root + "/pkgs-old/Foo.dmg", repoURL: repoURL) == "Foo.dmg")
    }

    @Test func aRepoWhoseOwnPathHasAPkgsDirectoryWorks() throws {
        let base = try makeRepo(["pkgs/repo/pkgs/apps/Foo.dmg"])
        defer { try? FileManager.default.removeItem(atPath: base) }
        let root = base + "/pkgs/repo"
        let item = root + "/pkgs/apps/Foo.dmg"
        #expect(repoPkgPath(item, repoURL: URL(fileURLWithPath: root).absoluteString) == "apps/Foo.dmg")
        #expect(repoPkgPath(item, repoURL: nil) == "apps/Foo.dmg")
    }

    @Test func aSubdirectoryNamedPkgsInsideThePkgsDirectoryIsKeptWhenTheRepoIsKnown() throws {
        let root = try makeRepo(["pkgs/vendor/pkgs/Foo.dmg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let item = root + "/pkgs/vendor/pkgs/Foo.dmg"
        #expect(repoPkgPath(item, repoURL: URL(fileURLWithPath: root).absoluteString) == "vendor/pkgs/Foo.dmg")
    }

    @Test func aSymlinkedPathToTheRepoStillMatches() throws {
        let root = try makeRepo(["pkgs/apps/Foo.dmg"])
        let link = NSTemporaryDirectory() + "pkgspath-link-" + UUID().uuidString
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: root)
        defer {
            try? FileManager.default.removeItem(atPath: link)
            try? FileManager.default.removeItem(atPath: root)
        }
        // the repo is configured by its real path; the item is reached through the link, and the other way around
        #expect(repoPkgPath(link + "/pkgs/apps/Foo.dmg", repoURL: URL(fileURLWithPath: root).absoluteString) == "apps/Foo.dmg")
        #expect(repoPkgPath(root + "/pkgs/apps/Foo.dmg", repoURL: URL(fileURLWithPath: link).absoluteString) == "apps/Foo.dmg")
    }

    @Test func aSymlinkInPkgsIsRecordedWhereItIsNotWhereItPoints() throws {
        let root = try makeRepo(["pkgs/apps/placeholder", "elsewhere/Real.dmg"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createSymbolicLink(atPath: root + "/pkgs/apps/Foo.dmg", withDestinationPath: root + "/elsewhere/Real.dmg")
        #expect(repoPkgPath(root + "/pkgs/apps/Foo.dmg", repoURL: URL(fileURLWithPath: root).absoluteString) == "apps/Foo.dmg")
        #expect(repoPkgPath(root + "/pkgs/apps/Foo.dmg", repoURL: nil) == "apps/Foo.dmg")
    }
}

struct diskImageProblemsTests {
    /// Builds a disk image from the files given (path inside the image: contents), and a scratch directory to clean up.
    /// `packages` are also made into real installer packages with pkgbuild, at those paths.
    private func makeDiskImage(files: [String: String] = [:], packages: [String] = []) throws -> (image: String, scratch: String) {
        let scratch = NSTemporaryDirectory() + "pkginfo-dmgproblems-" + UUID().uuidString
        let source = scratch + "/source"
        try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: true)
        for (path, contents) in files {
            let full = source + "/" + path
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: URL(fileURLWithPath: full))
        }
        for package in packages {
            let full = source + "/" + package
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let result = runCLI("/usr/bin/pkgbuild", arguments: ["--nopayload", "--identifier", "com.example.test", "--version", "1.0", full])
            guard result.exitcode == 0 else { throw MunkiError("pkgbuild failed: \(result.error)") }
        }
        let image = scratch + "/Test.dmg"
        try createTestDiskImage(from: source, format: "UDZO", volumeName: "ProblemVol", at: image)
        return (image, scratch)
    }

    private func options(_ pkgArguments: [String] = []) throws -> PkginfoOptions {
        return try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse(pkgArguments),
            force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]),
            hidden: .parse([])
        )
    }

    /// The message of the error makepkginfo() throws, or nil if it doesn't throw
    private func errorMessage(_ image: String, _ pkgArguments: [String] = []) throws -> String? {
        do {
            _ = try makepkginfo(image, options: options(pkgArguments))
            return nil
        } catch let error as MunkiError {
            return error.description
        }
    }

    @Test func aPackageNamedOnTheImageIsUsed() throws {
        let (image, scratch) = try makeDiskImage(packages: ["sub/Foo.pkg"])
        defer { cleanUpDiskImageScratch(scratch) }
        let pkginfo = try makepkginfo(image, options: options(["--pkgname", "sub/Foo.pkg"]))
        #expect(pkginfo["package_path"] as? String == "sub/Foo.pkg")
        #expect(pkginfo["installer_item_hash"] is String)
        #expect(!diskImageIsMounted(image))
    }

    @Test func aPackageThatIsNotOnTheImageIsAnErrorAndTheImageIsEjected() throws {
        let (image, scratch) = try makeDiskImage(files: ["readme.txt": "hello"])
        defer { cleanUpDiskImageScratch(scratch) }
        let message = try errorMessage(image, ["--pkgname", "Missing.pkg"])
        #expect(message?.contains("There is no package named Missing.pkg") == true)
        #expect(!diskImageIsMounted(image))
    }

    @Test func aPkgnameThatIsNotAPackageIsAnErrorNotAnAlmostEmptyPkginfo() throws {
        let (image, scratch) = try makeDiskImage(files: ["readme.txt": "hello"])
        defer { cleanUpDiskImageScratch(scratch) }
        let message = try errorMessage(image, ["--pkgname", "readme.txt"])
        #expect(message?.contains("is not a package") == true)
        #expect(!diskImageIsMounted(image))
    }

    @Test func aPackageThatCantBeReadEjectsTheImageToo() throws {
        // "Bad.pkg" is a text file, not a package; reading its metadata fails
        let (image, scratch) = try makeDiskImage(files: ["Bad.pkg": "not a package"])
        defer { cleanUpDiskImageScratch(scratch) }
        #expect(try errorMessage(image) != nil)
        #expect(!diskImageIsMounted(image))
        #expect(try errorMessage(image, ["--pkgname", "Bad.pkg"]) != nil)
        #expect(!diskImageIsMounted(image))
    }

    @Test func anImageWithNothingToInstallSaysWhy() throws {
        let (image, scratch) = try makeDiskImage(files: ["readme.txt": "hello"])
        defer { cleanUpDiskImageScratch(scratch) }
        let message = try errorMessage(image)
        #expect(message?.contains("Could not find a supported installer item in") == true)
        // (and the reason, which used to be thrown away)
        #expect(message?.contains("No application found on disk image") == true)
        #expect(!diskImageIsMounted(image))
    }

    @Test func anImageThatWasAlreadyMountedIsLeftMounted() throws {
        let (image, scratch) = try makeDiskImage(packages: ["Foo.pkg"])
        defer { cleanUpDiskImageScratch(scratch) }
        let mountpoint = try mountdmg(image)
        defer { try? unmountdmg(mountpoint) }
        _ = try makepkginfo(image, options: options())
        #expect(eventually { diskImageIsMounted(image) })
    }
}

struct md5ChecksumTests {
    private func scratchDirectory() throws -> String {
        let dir = NSTemporaryDirectory() + "md5-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Makes the file unreadable, and returns false if that makes no difference (as it doesn't to root)
    private func makeUnreadable(_ path: String) -> Bool {
        chmod(path, 0)
        return FileManager.default.contents(atPath: path) == nil
    }

    // MARK: md5hash(file:)

    @Test func hashOfAFile() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/abc"))
        try Data().write(to: URL(fileURLWithPath: dir + "/empty"))
        #expect(md5hash(file: dir + "/abc") == "900150983cd24fb0d6963f7d28e17f72")
        #expect(md5hash(file: dir + "/empty") == "d41d8cd98f00b204e9800998ecf8427e")
    }

    @Test func thereIsNoHashOfSomethingThatCantBeRead() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(md5hash(file: dir + "/missing") == nil)
        #expect(md5hash(file: dir) == nil)
        try FileManager.default.createSymbolicLink(atPath: dir + "/dangling", withDestinationPath: dir + "/nowhere")
        #expect(md5hash(file: dir + "/dangling") == nil)
    }

    // MARK: installs items

    @Test func aFileGetsItsChecksum() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/thing"))
        let item = createInstallsItem(dir + "/thing")
        #expect(item["type"] as? String == "file")
        #expect(item["md5checksum"] as? String == "900150983cd24fb0d6963f7d28e17f72")
    }

    @Test func aFileThatCantBeReadGetsNoChecksumNotAnEmptyOne() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/locked"))
        guard makeUnreadable(dir + "/locked") else { return } // (running as root)
        let item = createInstallsItem(dir + "/locked")
        #expect(item["type"] as? String == "file")
        #expect(item["path"] as? String == dir + "/locked")
        #expect(item["md5checksum"] == nil)
    }

    @Test func aDanglingSymlinkGetsNoChecksumNotAnEmptyOne() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createSymbolicLink(atPath: dir + "/dangling", withDestinationPath: dir + "/nowhere")
        let item = createInstallsItem(dir + "/dangling")
        #expect(item["md5checksum"] == nil)
    }

    @Test func aDirectoryOrALinkToOneGetsNoChecksum() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir + "/folder", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/folder")
        #expect(createInstallsItem(dir + "/folder")["md5checksum"] == nil)
        #expect(createInstallsItem(dir + "/link")["md5checksum"] == nil)
    }

    // MARK: what clients do with them

    @Test func theClientComparesTheChecksum() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/thing"))
        let path = dir + "/thing"
        #expect(try filesystemItemStatus(["path": path, "md5checksum": "900150983cd24fb0d6963f7d28e17f72"]) == .same)
        #expect(try filesystemItemStatus(["path": path, "md5checksum": "0123456789abcdef0123456789abcdef"]) == .different)
        #expect(try filesystemItemStatus(["path": path]) == .same)
        #expect(try filesystemItemStatus(["path": dir + "/missing", "md5checksum": "900150983cd24fb0d6963f7d28e17f72"]) == .notPresent)
    }

    @Test func aFileTheClientCantReadIsNeverTheSameAsAnyChecksumEvenAnEmptyOne() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/locked"))
        guard makeUnreadable(dir + "/locked") else { return } // (running as root)
        // (an empty checksum is what older versions of makepkginfo could write for a file they couldn't read)
        #expect(try filesystemItemStatus(["path": dir + "/locked", "md5checksum": ""]) == .different)
        #expect(try filesystemItemStatus(["path": dir + "/locked", "md5checksum": "900150983cd24fb0d6963f7d28e17f72"]) == .different)
    }
}

struct symbolicModeTests {
    @Test func symbolicModesAreValid() {
        for mode in ["a+rX", "u=rwx", "go-w", "u=rwx,go=rx", "o-w,go+rX", "a=rx", "g=u", "u+s", "a+rwxXst", "u=rwx+s", "ug=rw"] {
            #expect(isValidSymbolicMode(mode), "\(mode)")
        }
    }

    @Test func theDefaultModeTheClientUsesIsValid() {
        #expect(isValidSymbolicMode("o-w,go+rX"))
    }

    @Test func anythingElseIsNotValidEvenIfPartOfItLooksLikeAMode() {
        let invalid = [
            "", "755", "rwx", "+x", "u", "u=", "=rwx",
            "a+rX junk", "junk a+rX", "a+rX;rm -rf /", "a+rX\n", " a+rX", "a+rX ",
            "-R", "--reference=/etc/passwd", "a+rX,", ",a+rX", "a+rX,,go-w", "a+rX,junk",
            "u+r,x", "a+rX\u{0}",
        ]
        for mode in invalid {
            #expect(!isValidSymbolicMode(mode), "\(mode.debugDescription)")
        }
    }

    @Test func theOptionRejectsAnInvalidMode() throws {
        #expect(throws: (any Error).self) {
            _ = try DragNDropOptions.parse(["--mode", "a+rX junk"])
        }
        #expect(throws: (any Error).self) {
            _ = try DragNDropOptions.parse(["--mode", "755"])
        }
        let options = try DragNDropOptions.parse(["--mode", "o-w,go+rX"])
        #expect(options.mode == "o-w,go+rX")
    }
}

struct catalogOptionTests {
    @Test func ordinaryCatalogNamesAreAccepted() throws {
        let options = try AdditionalPkginfoOptions.parse(["--catalog", "production", "-c", "testing"])
        #expect(options.catalog == ["production", "testing"])
    }

    @Test func aCatalogNameThatCantBeAFileNameIsRejected() throws {
        for name in ["a/b", "../x", ".hidden", "..", "", " "] {
            #expect(throws: (any Error).self, "\(name.debugDescription)") {
                _ = try AdditionalPkginfoOptions.parse(["--catalog", name])
            }
        }
    }

    @Test func oneBadNameAmongGoodOnesIsStillRejected() throws {
        #expect(throws: (any Error).self) {
            _ = try AdditionalPkginfoOptions.parse(["--catalog", "production", "--catalog", "bad/name", "--catalog", "testing"])
        }
    }

    @Test func theMessageNamesTheCatalog() {
        let message = invalidCatalogNameMessage("a/b")
        #expect(message.contains("\"a/b\""))
        #expect(message.contains("not a valid catalog name"))
    }

    @Test func noCatalogGetsTheDefault() throws {
        let options = try AdditionalPkginfoOptions.parse([])
        #expect(options.catalog.count == 1)
        #expect(isValidCatalogName(options.catalog[0]))
    }
}

struct diskImageItemPathTests {
    @Test func itemsInsideTheImageAreAccepted() {
        for path in ["Foo.app", "Folder/Foo.app", "/Volumes/Foo/Foo.app", "/Foo.app", "a..b/Foo.app", "..hidden/Foo.app", "Foo..app"] {
            #expect(isPathInsideDiskImage(path), "\(path)")
        }
    }

    @Test func aDotDotComponentIsRefused() {
        for path in ["..", "../Foo.app", "Folder/../../Foo.app", "/Volumes/Foo/../../etc/passwd", "Folder/..", "./../x"] {
            #expect(!isPathInsideDiskImage(path), "\(path)")
        }
    }

    @Test func theItemOptionRefusesDotDot() throws {
        // (the item option's names: --itemname, --appname, -i and -a)
        for name in ["--itemname", "--appname", "-i", "-a"] {
            #expect(throws: (any Error).self, "\(name)") {
                _ = try DragNDropOptions.parse([name, "../../etc"])
            }
        }
        #expect(throws: (any Error).self) {
            _ = try DragNDropOptions.parse(["--itemname", "Folder/../../x.app"])
        }
        let options = try DragNDropOptions.parse(["--itemname", "Folder/Foo.app"])
        #expect(options.item == "Folder/Foo.app")
    }

    @Test func anItemWithDotDotThatGetsPastTheOptionIsStillNotRead() throws {
        // a "mounted image" with an app inside, and an app outside it that must not be found
        let scratch = NSTemporaryDirectory() + "item-escape-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        for place in ["mounted", "outside"] {
            let contents = scratch + "/\(place)/Foo.app/Contents"
            try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
            let info: PlistDict = [
                "CFBundleName": "Foo", "CFBundleIdentifier": "com.example.\(place)", "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            ]
            try plistToData(info).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        }
        var options = try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
            force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]),
            hidden: .parse([])
        )
        // the item is what the command line would refuse
        options.dmg.item = "../outside/Foo.app"
        #expect(throws: (any Error).self) {
            _ = try createPkgInfoForDragNDrop(scratch + "/mounted", options: options)
        }
        // and a legitimate item works
        options.dmg.item = "Foo.app"
        let pkginfo = try createPkgInfoForDragNDrop(scratch + "/mounted", options: options)
        #expect(pkginfo["name"] as? String == "Foo")
    }

    @Test func anAbsolutePathToAnItemInsideTheImageIsResolved() throws {
        // --itemname with a full path into the mount point of an image that's already mounted
        let mount = NSTemporaryDirectory() + "item-abs-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: mount) }
        for app in ["Foo.app", "Sub/Bar.app"] {
            let contents = mount + "/\(app)/Contents"
            try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
            let info: PlistDict = [
                "CFBundleName": (app as NSString).lastPathComponent, "CFBundleIdentifier": "com.example.\(app)",
                "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "2.5", "CFBundleVersion": "1",
            ]
            try plistToData(info).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        }
        for app in ["Foo.app", "Sub/Bar.app"] {
            for item in [app, mount + "/" + app] {
                var options = try PkginfoOptions(
                    override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
                    force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]), hidden: .parse([])
                )
                options.dmg.item = item
                let pkginfo = try createPkgInfoForDragNDrop(mount, options: options)
                #expect(pkginfo["version"] as? String == "2.5", "\(item)")
                #expect(pkginfo["installer_type"] as? String == "copy_from_dmg", "\(item)")
                let source = (pkginfo["items_to_copy"] as? [PlistDict])?.first?["source_item"] as? String
                #expect(source == app, "\(item)")
            }
        }
    }

    @Test func anItemThatIsNotOnTheImageIsAnError() throws {
        let scratch = NSTemporaryDirectory() + "item-missing-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let mount = scratch + "/mounted"
        let elsewhere = scratch + "/elsewhere/Foo.app"
        for directory in [mount + "/Sub", elsewhere] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
        // the last one exists, but not on this image
        for item in ["Missing.app", "Sub/Missing.app", mount + "/Missing.app", elsewhere] {
            var options = try PkginfoOptions(
                override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
                force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]), hidden: .parse([])
            )
            options.dmg.item = item
            #expect("\(item)") {
                _ = try createPkgInfoForDragNDrop(mount, options: options)
            } throws: { error in
                (error as? MunkiError)?.description.contains("not found on disk image") == true
            }
        }
    }

    @Test func anItemWithoutANameIsAnError() throws {
        // these would make a pkginfo that replaces all of /Applications
        let mount = NSTemporaryDirectory() + "item-root-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: mount) }
        let contents = mount + "/Foo.app/Contents"
        try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
        let info: PlistDict = [
            "CFBundleName": "Foo", "CFBundleIdentifier": "com.example.foo", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "2.5", "CFBundleVersion": "1",
        ]
        try plistToData(info).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        for item in [mount + "/", mount + "//", "/", ".", "./", "Foo.app/.", "Sub/."] {
            var options = try PkginfoOptions(
                override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
                force: .parse([]), installs: .parse([]), type: .parse([]), other: .parse([]), hidden: .parse([])
            )
            options.dmg.item = item
            #expect("\(item)") {
                _ = try createPkgInfoForDragNDrop(mount, options: options)
            } throws: { error in
                (error as? MunkiError)?.description.contains("is not the name of an item") == true
            }
        }
    }
}

struct supportedArchitecturesTests {
    private func pkginfo(arguments: [String]) throws -> PlistDict {
        let options = try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
            force: .parse([]), installs: .parse([]), type: .parse([]),
            other: .parse(arguments), hidden: .parse([])
        )
        return try makepkginfo(nil, options: options)
    }

    @Test func eachArchitectureIsWrittenOnce() throws {
        let result = try pkginfo(arguments: ["--arch", "arm64", "--arch", "arm64"])
        #expect(result["supported_architectures"] as? [String] == ["arm64"])
    }

    @Test func orderIsKeptWhenThereAreDuplicates() throws {
        let first = try pkginfo(arguments: ["--arch", "x86_64", "--arch", "arm64", "--arch", "x86_64", "--arch", "arm64"])
        #expect(first["supported_architectures"] as? [String] == ["x86_64", "arm64"])
        let second = try pkginfo(arguments: ["--arch", "arm64", "--arch", "x86_64", "--arch", "arm64"])
        #expect(second["supported_architectures"] as? [String] == ["arm64", "x86_64"])
    }

    @Test func differentSpellingsOfTheOptionCountAsTheSame() throws {
        let result = try pkginfo(arguments: ["--arch", "arm64", "--supported_architecture", "arm64", "--supported-architecture", "arm64"])
        #expect(result["supported_architectures"] as? [String] == ["arm64"])
    }

    @Test func noArchitectureMeansNoKey() throws {
        #expect(try pkginfo(arguments: [])["supported_architectures"] == nil)
    }

    @Test func nothingIsPrintedAboutDuplicates() throws {
        // (it's silent on purpose; the result is the same as if each had been given once)
        let once = try pkginfo(arguments: ["--arch", "arm64", "--arch", "x86_64"])
        let twice = try pkginfo(arguments: ["--arch", "arm64", "--arch", "x86_64", "--arch", "arm64", "--arch", "x86_64"])
        #expect(once["supported_architectures"] as? [String] == twice["supported_architectures"] as? [String])
    }
}

struct missingInstallsFileTests {
    private func scratchDirectory() throws -> String {
        let dir = NSTemporaryDirectory() + "installs-files-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func filesThatExistGetItemsAndMissingOnesAreReported() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/there"))
        let (items, missing) = createInstallsItems(forFiles: [dir + "/there", dir + "/not-there", dir + "/also/not-there"])
        #expect(items.count == 1)
        #expect(items.first?["path"] as? String == dir + "/there")
        #expect(missing == [dir + "/not-there", dir + "/also/not-there"])
    }

    @Test func aTrailingSlashIsIgnoredWhenLookingForAFolder() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir + "/folder", withIntermediateDirectories: true)
        let (items, missing) = createInstallsItems(forFiles: [dir + "/folder/", dir + "/nope/"])
        #expect(items.first?["path"] as? String == dir + "/folder")
        // (reported without the slash, the way the item would have been recorded)
        #expect(missing == [dir + "/nope"])
    }

    @Test func nothingMissingMeansNothingReported() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("x".utf8).write(to: URL(fileURLWithPath: dir + "/a"))
        let (items, missing) = createInstallsItems(forFiles: [dir + "/a"])
        #expect(items.count == 1)
        #expect(missing.isEmpty)
        #expect(createInstallsItems(forFiles: []).items.isEmpty)
    }

    @Test func theWarningNamesThePathAndSaysItIsLeftOut() {
        let warning = missingInstallsItemWarning("/Applications/Missing.app")
        #expect(warning.hasPrefix("WARNING: "))
        #expect(warning.contains("/Applications/Missing.app"))
        #expect(warning.contains("--file"))
        #expect(warning.contains("not in the 'installs' array"))
    }

    @Test func makepkginfoLeavesAMissingItemOutOfTheInstallsArray() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("abc".utf8).write(to: URL(fileURLWithPath: dir + "/there"))
        let options = try PkginfoOptions(
            override: .parse([]), script: .parse([]), dmg: .parse([]), pkg: .parse([]),
            force: .parse([]), installs: .parse(["--file", dir + "/there", "--file", dir + "/missing"]),
            type: .parse(["--nopkg"]), other: .parse([]), hidden: .parse([])
        )
        let pkginfo = try makepkginfo(nil, options: options)
        let installs = pkginfo["installs"] as? [PlistDict] ?? []
        #expect(installs.count == 1)
        #expect(installs.first?["path"] as? String == dir + "/there")
    }
}

struct installerEnvironmentTests {
    @Test func goodEntriesAreAccepted() {
        #expect(installerEnvironmentProblem([]) == nil)
        #expect(installerEnvironmentProblem(["USER=CURRENT_CONSOLE_USER"]) == nil)
        #expect(installerEnvironmentProblem(["A=1", "B=two words", "C="]) == nil)
        // only the first "=" splits the entry
        #expect(installerEnvironmentProblem(["FLAGS=-a=b"]) == nil)
    }

    @Test func anEntryWithoutAnEqualsSignIsAProblem() {
        #expect(installerEnvironmentProblem(["FOO"])?.contains("key=value") == true)
        #expect(installerEnvironmentProblem(["A=1", "FOO"]) != nil)
    }

    @Test func anEmptyKeyIsAProblem() {
        #expect(installerEnvironmentProblem(["=value"])?.contains("can't be empty") == true)
        #expect(installerEnvironmentProblem(["="])?.contains("can't be empty") == true)
        #expect(installerEnvironmentProblem(["A=1", "=2"]) != nil)
    }

    @Test func aKeyWithWhitespaceOrControlCharactersIsAProblem() {
        for entry in ["MY VAR=1", " A=1", "A\t=1", "A\nB=1", "A\u{0}B=1"] {
            #expect(installerEnvironmentProblem([entry])?.contains("whitespace or control") == true, "\(entry.debugDescription)")
        }
    }

    @Test func aRepeatedKeyIsAProblemEvenWithDifferentValues() {
        #expect(installerEnvironmentProblem(["A=1", "A=2"])?.contains("repeated") == true)
        #expect(installerEnvironmentProblem(["A=1", "B=2", "A=1"]) != nil)
        // keys that differ in case are different keys
        #expect(installerEnvironmentProblem(["a=1", "A=2"]) == nil)
    }

    @Test func theOptionRefusesWhatIsWrongWithIt() throws {
        for argument in ["=value", "FOO", "MY VAR=1"] {
            #expect(throws: (any Error).self, "\(argument)") {
                _ = try ApplePackageOptions.parse(["--installer-environment", argument])
            }
        }
        #expect(throws: (any Error).self) {
            _ = try ApplePackageOptions.parse(["-E", "A=1", "-E", "A=2"])
        }
        let options = try ApplePackageOptions.parse(["-E", "USER=CURRENT_CONSOLE_USER", "--installer_environment", "B=2"])
        #expect(options.installerEnvironmentDict == ["USER": "CURRENT_CONSOLE_USER", "B": "2"])
    }
}

struct scriptOptionTests {
    private let keysAndOptions = [
        "installcheck_script": "--installcheck-script", "uninstallcheck_script": "--uninstallcheck-script",
        "preinstall_script": "--preinstall-script", "postinstall_script": "--postinstall-script",
        "preuninstall_script": "--preuninstall-script", "postuninstall_script": "--postuninstall-script",
        "uninstall_script": "--uninstall-script", "version_script": "--version-script",
    ]

    /// Runs makepkginfo with `script` in a file given with `option`
    private func pkginfo(_ option: String, script: String) throws -> PlistDict {
        let path = NSTemporaryDirectory() + "scriptOptionTests-" + UUID().uuidString
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let options = try PkginfoOptions(
            override: .parse([]), script: .parse([option, path]), dmg: .parse([]), pkg: .parse([]),
            force: .parse([]), installs: .parse([]), type: .parse(["--nopkg"]), other: .parse([]), hidden: .parse([])
        )
        return try makepkginfo(nil, options: options)
    }

    @Test func aGoodScriptIsUsedUnchanged() throws {
        let script = "#!/opt/custom/python -s\nprint('hi')\n"
        for (key, option) in keysAndOptions {
            #expect(try pkginfo(option, script: script)[key] as? String == script, "\(option)")
        }
    }

    @Test func aScriptThatCantRunIsAnErrorForEveryOption() {
        for option in keysAndOptions.values {
            for script in ["", "echo hi\n", "#/bin/sh\n", "\n#!/bin/sh\n", "#!/bin/sh\r\necho hi\r\n", "#!/usr/bin/env python3\r\n"] {
                #expect(throws: MunkiError.self, "\(option) \(script.debugDescription)") {
                    _ = try pkginfo(option, script: script)
                }
            }
        }
    }
}
