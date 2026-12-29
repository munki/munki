//
//  pkgutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 5/3/25.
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

import Testing

struct nameAndVersionTests {
    /// general tests that nameAndVersion splits strings as expected
    @Test func splitsAsExpected() {
        #expect(nameAndVersion("foo-1.2.3") == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo--1.2.3") == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo-1.2.3-1") == ("foo-1.2.3", "1"))
        #expect(nameAndVersion("foo--1.2.3-1") == ("foo", "1.2.3-1"))

        #expect(nameAndVersion("foov1.2.3", onlySplitOnHyphens: false) == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo 1.2.3", onlySplitOnHyphens: false) == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo_1.2.3", onlySplitOnHyphens: false) == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo.1.2.3", onlySplitOnHyphens: false) == ("foo", "1.2.3"))
        #expect(nameAndVersion("foo 1.2.3b1", onlySplitOnHyphens: false) == ("foo", "1.2.3b1"))
        #expect(nameAndVersion("foo 1.0b1", onlySplitOnHyphens: false) == ("foo", "1.0b1"))
        #expect(nameAndVersion("foo 1.2.3.4b1", onlySplitOnHyphens: false) == ("foo", "1.2.3.4b1"))

        #expect(nameAndVersion("MSWord2021", onlySplitOnHyphens: false) == ("MSWord2021", ""))
    }
}

struct hadValidExtensionTests {
    /// Test that valid package extensions are correctly detected
    @Test func validPackageExtensions() {
        #expect(hasValidPackageExt("foo.pkg") == true)
        #expect(hasValidPackageExt("foo.PKG") == true)
        #expect(hasValidPackageExt("foo.mpkg") == true)
        #expect(hasValidPackageExt("foo.MPKG") == true)
        #expect(hasValidPackageExt("foo.bar.pkg") == true)
        #expect(hasValidPackageExt("foo.bar.mpkg") == true)
    }

    /// Test that invalid package extensions are correctly detected
    @Test func invalidPackageExtensions() {
        #expect(hasValidPackageExt("foo.bar") == false)
        #expect(hasValidPackageExt("foo.pkg.bar") == false)
        #expect(hasValidPackageExt("foo.mpkg.bar") == false)
        #expect(hasValidPackageExt("foo.somepkg") == false)
        #expect(hasValidPackageExt("foo.somempkg") == false)
    }

    /// Test that valid disk image extensions are correctly detected
    @Test func validDiskImageExtensions() {
        #expect(hasValidDiskImageExt("foo.dmg") == true)
        #expect(hasValidDiskImageExt("foo.DMG") == true)
        #expect(hasValidDiskImageExt("foo.iso") == true)
        #expect(hasValidDiskImageExt("foo.ISO") == true)
        #expect(hasValidDiskImageExt("foo.bar.dmg") == true)
        #expect(hasValidDiskImageExt("foo.bar.iso") == true)
    }

    /// Test that invalid disk image extensions are correctly detected
    @Test func invalidDiskImageExtensions() {
        #expect(hasValidDiskImageExt("foo.pkg") == false)
        #expect(hasValidDiskImageExt("foo.mpkg") == false)
        #expect(hasValidDiskImageExt("foo.dmg.pkg") == false)
        #expect(hasValidDiskImageExt("foo.iso.pkg") == false)
        #expect(hasValidDiskImageExt("foo.somedmg") == false)
        #expect(hasValidDiskImageExt("foo.someiso") == false)
    }
}

struct partialFileURLToRelativePathTests {
    /// Test that we get expected path
    @Test func expectedResultsWithHash() {
        #expect(partialFileURLToRelativePath("#foo/bar/baz") == "foo/bar/baz")
        #expect(partialFileURLToRelativePath("#foo%20bar/baz") == "foo bar/baz")
    }

    /// Test that we get expected path (need to find some examples in actual packages)
    @Test func expectedResultsWithFileURL() {
        #expect(partialFileURLToRelativePath("file:///foo/bar/baz") == "/foo/bar/baz")
        #expect(partialFileURLToRelativePath("file:///foo%20bar/baz") == "/foo bar/baz")
    }
}

struct DistFileTests {
    let distribution = """
    <?xml version="1.0" encoding="utf-8" standalone="yes"?>
    <installer-script minSpecVersion="2">
        <title>Munki - Software Management for macOS</title>
        <volume-check>
            <allowed-os-versions>
                <os-version min="10.15"/>
            </allowed-os-versions>
        </volume-check>
        <options hostArchitectures="x86_64,arm64" customize="allow" allow-external-scripts="no"/>
        <domains enable_anywhere="true"/>
        <choices-outline>
            <line choice="core"/>
            <line choice="admin"/>
            <line choice="app"/>
            <line choice="app_usage"/>
            <line choice="launchd"/>
            <line choice="pythonlibs"/>
        </choices-outline>
        <choice id="core" title="Munki core tools" description="Core command-line tools used by Munki.">
            <pkg-ref id="com.googlecode.munki.core"/>
        </choice>
        <choice id="admin" title="Munki admin tools" description="Command-line munki admin tools.">
            <pkg-ref id="com.googlecode.munki.admin"/>
        </choice>
        <choice id="app" title="Managed Software Center" description="Managed Software Center application.">
            <pkg-ref id="com.googlecode.munki.app"/>
        </choice>
        <choice id="app_usage" title="Munki app usage monitoring tool" description="Munki app usage monitoring tool and launchdaemon. Optional install; if installed Munki can use data collected by this tool to automatically remove unused software.">
            <pkg-ref id="com.googlecode.munki.app_usage"/>
        </choice>
        <choice id="python" title="Munki embedded Python" description="Embedded Python 3 framework for Munki.">
            <pkg-ref id="com.googlecode.munki.python"/>
        </choice>
        <choice id="launchd" title="Munki launchd files" description="Core Munki launch daemons and launch agents.">
            <pkg-ref id="com.googlecode.munki.launchd"/>
        </choice>
        <choice id="pythonlibs" title="Munki Python libraries" description="Python libraries for Munki.">
            <pkg-ref id="com.googlecode.munki.pythonlibs"/>
        </choice>
        <pkg-ref id="com.googlecode.munki.core" auth="Root" version="7.0.0.5096" installKBytes="39393" updateKBytes="0">#munkitools_core.pkg</pkg-ref>
        <pkg-ref id="com.googlecode.munki.admin" auth="Root" version="7.0.0.5096" installKBytes="20832" updateKBytes="0">#munkitools_admin.pkg</pkg-ref>
        <pkg-ref id="com.googlecode.munki.app" auth="Root" version="6.6.3.4707" installKBytes="29260" updateKBytes="0">#munkitools_app.pkg</pkg-ref>
        <pkg-ref id="com.googlecode.munki.app_usage" auth="Root" version="7.0.0.5096" installKBytes="1254" updateKBytes="0">#munkitools_app_usage.pkg</pkg-ref>
        <pkg-ref id="com.googlecode.munki.launchd" auth="Root" version="6.6.0.4656" installKBytes="455" updateKBytes="0">#munkitools_launchd.pkg</pkg-ref>
        <pkg-ref id="com.googlecode.munki.pythonlibs" auth="Root" version="6.6.5.5096" installKBytes="975" updateKBytes="0">#munkitools_pythonlibs.pkg</pkg-ref>
        <product id="com.googlecode.munki" version="7.0.0.5096"/>
        <pkg-ref id="com.googlecode.munki.core">
            <bundle-version/>
        </pkg-ref>
        <pkg-ref id="com.googlecode.munki.admin">
            <bundle-version/>
        </pkg-ref>
        <pkg-ref id="com.googlecode.munki.app">
            <bundle-version>
                <bundle CFBundleShortVersionString="6.6.3.4707" CFBundleVersion="4707" id="com.googlecode.munki.MunkiStatus" path="Applications/Managed Software Center.app/Contents/Helpers/MunkiStatus.app"/>
                <bundle CFBundleShortVersionString="6.6.0.4707" CFBundleVersion="4707" id="com.googlecode.munki.munki-notifier" path="Applications/Managed Software Center.app/Contents/Helpers/munki-notifier.app"/>
                <bundle CFBundleShortVersionString="1.0" CFBundleVersion="1" id="com.googlecode.munki.MSCDockTilePlugin" path="Applications/Managed Software Center.app/Contents/PlugIns/MSCDockTilePlugin.docktileplugin"/>
                <bundle CFBundleShortVersionString="6.6.3.4707" CFBundleVersion="4707" id="com.googlecode.munki.ManagedSoftwareCenter" path="Applications/Managed Software Center.app"/>
            </bundle-version>
        </pkg-ref>
        <pkg-ref id="com.googlecode.munki.app_usage">
            <bundle-version/>
        </pkg-ref>
        <pkg-ref id="com.googlecode.munki.launchd">
            <bundle-version/>
        </pkg-ref>
        <pkg-ref id="com.googlecode.munki.pythonlibs">
            <bundle-version/>
        </pkg-ref>
    </installer-script>
    """
    var distPath: String?
    init() throws {
        if let filepath = tempFile() {
            let data = distribution.data(using: .utf8)
            if FileManager.default.createFile(atPath: filepath, contents: data) {
                distPath = filepath
            }
        }
    }

    /// Ensure we get expected value for product version
    @Test func getProductVersionFromDistIsExpected() throws {
        let unwrappedDistPath = try #require(
            distPath, "Failed to create temporary distribution file"
        )
        #expect(getProductVersionFromDist(unwrappedDistPath) == "7.0.0.5096")
    }

    /// Ensure we get expected value for minimum OS version
    @Test func getMinOSVersFromDistIsExpected() throws {
        let unwrappedDistPath = try #require(
            distPath, "Failed to create temporary distribution file"
        )
        #expect(getMinOSVersFromDist(unwrappedDistPath) == "10.15")
    }

    /// Ensure we get the expected receipts from the sample distribution
    @Test func receiptsFromDistFileExpectedCount() throws {
        let unwrappedDistPath = try #require(
            distPath, "Failed to create temporary distribution file"
        )
        let receipts = receiptsFromDistFile(unwrappedDistPath)
        let pkgids = receipts.compactMap { $0["packageid"] as? String }
        #expect(receipts.count == 6)
        #expect(pkgids.contains("com.googlecode.munki.core"))
        #expect(pkgids.contains("com.googlecode.munki.admin"))
        #expect(pkgids.contains("com.googlecode.munki.app"))
        #expect(pkgids.contains("com.googlecode.munki.launchd"))
        #expect(pkgids.contains("com.googlecode.munki.app_usage"))
        #expect(pkgids.contains("com.googlecode.munki.pythonlibs"))
    }
}

struct PackageInfoFileTests {
    let pkginfo = """
    <?xml version="1.0"?>
    <pkg-info format-version="2" install-location="/" identifier="com.googlecode.munki.core" version="7.0.0.5096" generator-version="InstallCmds-860 (24E263)" auth="root">
        <payload numberOfFiles="39" installKBytes="39393"/>
        <bundle-version/>
        <upgrade-bundle/>
        <update-bundle/>
        <atomic-update-bundle/>
        <strict-identifier/>
        <relocate/>
    </pkg-info>
    """
    var pkginfoPath: String?
    init() throws {
        if let filepath = tempFile() {
            let data = pkginfo.data(using: .utf8)
            if FileManager.default.createFile(atPath: filepath, contents: data) {
                pkginfoPath = filepath
            }
        }
    }

    @Test func receiptFromPackageInfoFileGetsExpectedPackageID() throws {
        let unwrappedPkginfoPath = try #require(
            pkginfoPath, "Failed to create temporary pkgInfo file"
        )
        let receipt = try #require(
            receiptFromPackageInfoFile(unwrappedPkginfoPath),
            "Could not get receipt from pkginfo"
        )
        #expect((receipt["packageid"] as? String ?? "") == "com.googlecode.munki.core")
    }

    @Test func receiptFromPackageInfoFileGetsExpectedVersion() throws {
        let unwrappedPkginfoPath = try #require(
            pkginfoPath, "Failed to create temporary pkgInfo file"
        )
        let receipt = try #require(
            receiptFromPackageInfoFile(unwrappedPkginfoPath),
            "Could not get receipt from pkginfo"
        )
        #expect((receipt["version"] as? String ?? "") == "7.0.0.5096")
    }

    @Test func receiptFromPackageInfoFileGetsExpectedSize() throws {
        let unwrappedPkginfoPath = try #require(
            pkginfoPath, "Failed to create temporary pkgInfo file"
        )
        let receipt = try #require(
            receiptFromPackageInfoFile(unwrappedPkginfoPath),
            "Could not get receipt from pkginfo"
        )
        #expect((receipt["installed_size"] as? Int ?? 0) == 39393)
    }
}

struct PayloadFreePackageInfoFileTests {
    let pkginfo = """
    <?xml version="1.0" encoding="utf-8"?>
    <pkg-info postinstall-action="none" preserve-xattr="false" format-version="2" identifier="com.github.munki.pkg.payload-free-pkg-test" version="1.0.1" generator-version="InstallCmds-864 (25D125)" auth="root">
        <bundle-version/>
        <upgrade-bundle/>
        <update-bundle/>
        <atomic-update-bundle/>
        <strict-identifier/>
        <relocate/>
        <scripts>
            <postinstall file="./postinstall" timeout="600"/>
        </scripts>
    </pkg-info>
    """
    var pkginfoPath: String?
    init() throws {
        if let filepath = tempFile() {
            let data = pkginfo.data(using: .utf8)
            if FileManager.default.createFile(atPath: filepath, contents: data) {
                pkginfoPath = filepath
            }
        }
    }

    @Test func receiptFromPackageInfoFileGetsExpectedVersion() throws {
        let unwrappedPkginfoPath = try #require(
            pkginfoPath, "Failed to create temporary pkgInfo file"
        )
        let receipt = try #require(
            receiptFromPackageInfoFile(unwrappedPkginfoPath),
            "Could not get receipt from pkginfo"
        )
        #expect((receipt["version"] as? String ?? "") == "1.0.1")
    }
}

struct getVersionStringTests {
    let plist1: PlistDict = [
        "CFBundleShortVersionString": "1.2.3",
        "CFBundleVersion": "456",
        "CFBundleIdentifier": "com.example.otherpkg",
        "RandomVersionKey": "7.8.9",
    ]

    let plist2: PlistDict = [
        "CFBundleVersion": "456",
        "CFBundleIdentifier": "com.example.otherpkg",
        "RandomVersionKey": "7.8.9",
    ]

    /// Ensure getVersionString returns the CFBundleShortVersionString value
    @Test func getVersionStringReturnsCFBundleShortVersionString() {
        #expect(getVersionString(plist: plist1) == "1.2.3")
    }

    /// Ensure getVersionString returns the CFBundleVersion if CFBundleShortVersionString is not defined
    @Test func getVersionStringReturnsCFBundleVersion() {
        #expect(getVersionString(plist: plist2) == "456")
    }

    /// Ensure getVersionString returns the value for specific key
    @Test func getVersionStringReturnsValueForCustomKey() {
        #expect(getVersionString(plist: plist1, key: "RandomVersionKey") == "7.8.9")
    }
}

struct cancelledInstallTests {
    /// Only -128 means the user cancelled; success and real failures do not
    @Test func onlyCancelExitCodeIsCancelled() {
        #expect(wasCancelled(-128) == true)
        for retcode in [0, 1, 128, -1, -99] {
            #expect(wasCancelled(retcode) == false)
        }
    }

    /// A cancelled install never needs a restart, whatever the package or pkginfo says
    @Test func cancelNeverNeedsRestart() {
        for pkg in [true, false] {
            for pkginfo in [true, false] {
                #expect(restartNeededAfterInstall(
                    retcode: -128, pkgNeedsRestart: pkg, pkginfoNeedsRestart: pkginfo
                ) == false)
            }
        }
    }

    /// Successes and real failures need a restart if either the package or the pkginfo asks for one
    @Test func successAndFailureHonorRestartAction() {
        for retcode in [0, 1, -1, -99] {
            #expect(restartNeededAfterInstall(retcode: retcode, pkgNeedsRestart: false, pkginfoNeedsRestart: false) == false)
            #expect(restartNeededAfterInstall(retcode: retcode, pkgNeedsRestart: true, pkginfoNeedsRestart: false) == true)
            #expect(restartNeededAfterInstall(retcode: retcode, pkgNeedsRestart: false, pkginfoNeedsRestart: true) == true)
        }
    }
}

struct flatPackageInfoTests {
    /// Builds a flat component package with a small payload (so it has a receipt), in a scratch directory
    private func makeFlatPackage(identifier: String, version: String, in scratch: String, name: String) throws -> String {
        let root = scratch + "/root-\(name)"
        try FileManager.default.createDirectory(atPath: root + "/usr/local/share", withIntermediateDirectories: true)
        try Data("payload \(name)".utf8).write(to: URL(fileURLWithPath: root + "/usr/local/share/\(name).txt"))
        let package = scratch + "/\(name).pkg"
        let result = runCLI("/usr/bin/pkgbuild", arguments: [
            "--root", root, "--identifier", identifier, "--version", version, package,
        ])
        guard result.exitcode == 0 else { throw MunkiError("pkgbuild failed: \(result.error)") }
        return package
    }

    private func scratchDirectory() throws -> String {
        let dir = NSTemporaryDirectory() + "flatpkg-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func receiptsAndVersionAreFoundInAFlatPackage() throws {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let package = try makeFlatPackage(identifier: "com.example.flat", version: "2.5", in: scratch, name: "Flat")
        let info = getFlatPackageInfo(package)
        let receipts = info["receipts"] as? [PlistDict] ?? []
        #expect(receipts.count == 1)
        #expect(receipts.first?["packageid"] as? String == "com.example.flat")
        #expect(receipts.first?["version"] as? String == "2.5")
        #expect(info["product_version"] as? String == "2.5")
    }

    @Test func aDistributionPackageIsReadToo() throws {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let component = try makeFlatPackage(identifier: "com.example.dist", version: "3.1", in: scratch, name: "Component")
        let distribution = scratch + "/Distribution.pkg"
        let result = runCLI("/usr/bin/productbuild", arguments: ["--package", component, "--version", "3.1", distribution])
        guard result.exitcode == 0 else { throw MunkiError("productbuild failed: \(result.error)") }
        let info = getFlatPackageInfo(distribution)
        let receipts = info["receipts"] as? [PlistDict] ?? []
        #expect(receipts.contains { $0["packageid"] as? String == "com.example.dist" })
        #expect(info["product_version"] as? String == "3.1")
    }

    @Test func aPathWithDotDotInItWorks() throws {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let package = try makeFlatPackage(identifier: "com.example.dots", version: "1.0", in: scratch, name: "Dots")
        try FileManager.default.createDirectory(atPath: scratch + "/sub", withIntermediateDirectories: true)
        let info = getFlatPackageInfo(scratch + "/sub/../Dots.pkg")
        #expect((info["receipts"] as? [PlistDict])?.count == 1)
        _ = package
    }

    @Test func theWorkingDirectoryIsNeverChanged() throws {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let package = try makeFlatPackage(identifier: "com.example.cwd", version: "1.0", in: scratch, name: "Cwd")
        let before = FileManager.default.currentDirectoryPath
        _ = getFlatPackageInfo(package)
        #expect(FileManager.default.currentDirectoryPath == before)
        #expect(FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath))
    }

    @Test func manyAtOnceDontDisturbTheWorkingDirectoryOrEachOther() async throws {
        let scratch = try scratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        var packages = [(String, String)]()
        for index in 0 ..< 6 {
            let identifier = "com.example.many\(index)"
            try packages.append((identifier, makeFlatPackage(identifier: identifier, version: "1.\(index)", in: scratch, name: "Many\(index)")))
        }
        let before = FileManager.default.currentDirectoryPath
        let found = await withTaskGroup(of: String?.self, returning: [String].self) { group in
            for _ in 0 ..< 4 {
                for (_, package) in packages {
                    group.addTask {
                        let info = getFlatPackageInfo(package)
                        return (info["receipts"] as? [PlistDict])?.first?["packageid"] as? String
                    }
                }
            }
            var ids = [String]()
            for await id in group {
                if let id {
                    ids.append(id)
                }
            }
            return ids
        }
        #expect(found.count == 24)
        #expect(Set(found) == Set(packages.map(\.0)))
        // (this used to leave the process in a directory that had been deleted)
        #expect(FileManager.default.currentDirectoryPath == before)
        #expect(FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath))
    }
}
