//
//  dmgutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 7/16/26.
//

import Testing

/// These tests attach and detach real disk images and query `hdiutil info`, so they must not
/// run in parallel with each other
@Suite(.serialized)
struct dmgutilsTests {
    // Test functionality of dmgutils functions
    // When we implement support for using `diskutil image` to
    // replace some `hdiutil` calls in macOS 27, we can
    // verify the replacements work!

    // Since the Swift testing runner tries to run as many tests as
    // possible simultaneously, the tests that mount and unmount disk
    // images can stomp on each other -- the tests will succeed when
    // run independently, but if more than one is run at the same time
    // they can interfere with each other, so testsThatMountAndUnmountDMGs()
    // tests many different things sequentially, one disk image at a time.
    // It's more complex than I'd like, but avoids two tests trying to
    // operate on the same disk image at the same time

    @Test func dmgHasSLAReturnsTrueForHfsWithEulaDMG() throws {
        // Test we can tell if HFS+ DMG has EULA
        let dmgName = "hfs_with_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == true)
    }

    @Test func dmgHasSLAReturnsFalseForHfsWithNoEulaDMG() throws {
        // Test we can tell if HFS+ DMG has no EULA
        let dmgName = "hfs_no_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == false)
    }

    @Test func dmgHasSLAReturnsTrueForApfsWithEulaDMG() throws {
        // Test we can tell if APFS DMG has EULA
        let dmgName = "apfs_with_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == true)
    }

    @Test func dmgHasSLAReturnsFalseForApfsWithNoEulaDMG() throws {
        // Test we can tell if APFS DMG has no EULA
        let dmgName = "apfs_no_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == false)
    }

    @Test func dmgIsWritableReturnsFalseForReadOnlyDMGs() throws {
        // Ensure read-only disk images are detected as such
        for dmgName in [
            "hfs_with_eula.dmg",
            "hfs_no_eula.dmg",
            "apfs_with_eula.dmg",
            "apfs_no_eula.dmg",
        ] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            #expect(dmgIsWritable(dmgPath) == false)
        }
    }

    @Test func dmgIsWritableReturnsTrueForReadWriteDMGs() throws {
        // Ensure writable disk images are detected as such
        for dmgName in ["hfs_rw.dmg", "apfs_rw.dmg"] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            #expect(dmgIsWritable(dmgPath) == true)
        }
    }

    @Test func pathIsVolumeMountPointReturnsFalseForNonMountPath() {
        // test that a directory that is not a volume mount point is detected as such
        #expect(pathIsVolumeMountPoint("/Users/Shared") == false)
    }

    @Test func canMountAndUnmountDMGs() throws {
        // can we mount and unmount disk images and get
        // info about the mountpoints?
        for dmgName in [
            "hfs_with_eula.dmg",
            "hfs_no_eula.dmg",
            "apfs_with_eula.dmg",
            "apfs_no_eula.dmg",
            "hfs_rw.dmg",
            "apfs_rw.dmg",
        ] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            // disk image should not be mounted yet
            let diskIsMounted = diskImageIsMounted(dmgPath)
            #expect(diskIsMounted == false)
            // Continue testing this disk image only if it is not mounted currently
            if !diskIsMounted {
                let mountPoint = try mountdmg(dmgPath)
                // now disk image should be mounted
                #expect(diskImageIsMounted(dmgPath) == true)
                // test pathIsVolumeMountPoint()
                #expect(pathIsVolumeMountPoint(mountPoint) == true)
                // test diskImageForMountPoint()
                #expect(diskImageForMountPoint(mountPoint) == dmgPath)
                // test mountPointForDiskImage()
                #expect(mountPointForDiskImage(dmgPath) == mountPoint)
                // ensure the mounted disk image has the expected contents
                #expect(FileManager.default.fileExists(atPath: mountPoint.appending("/Hello, World!")))
                try unmountdmg(mountPoint)
                // now disk image should no longer be mounted
                #expect(diskImageIsMounted(dmgPath) == false)
            }
        }
    }

    @Test func dmgCreatedFromAppContainsApp() throws {
        let fm = FileManager.default
        let appName = "Fake.app"
        let tempDirPath = try #require(
            TempDir.shared.path,
            "Could not get path for temp dir"
        )
        let appPath = (tempDirPath as NSString).appendingPathComponent(appName)
        try? fm.createDirectory(atPath: appPath, withIntermediateDirectories: true)
        // appPath should exist
        #expect(pathIsDirectory(appPath))
        let dmgPath = makeDmg(appPath)
        // dmgPath should be non-empty
        #expect(dmgPath.isEmpty == false)
        // disk image should not be mounted yet
        let diskIsMounted = diskImageIsMounted(dmgPath)
        #expect(diskIsMounted == false)
        // Continue testing this disk image only if it is not mounted currently
        if !diskIsMounted {
            let mountPoint = try mountdmg(dmgPath)
            // now disk image should be mounted
            #expect(diskImageIsMounted(dmgPath) == true)
            // mounted disk image should contain Fake.app at the root
            let dmgAppPath = (mountPoint as NSString).appendingPathComponent(appName)
            #expect(pathIsDirectory(dmgAppPath))
            try unmountdmg(mountPoint)
            // now disk image should no longer be mounted
            #expect(diskImageIsMounted(dmgPath) == false)
            // clean up disk image
            try? fm.removeItem(atPath: dmgPath)
        }
        // clean up fake app bundle
        try? fm.removeItem(atPath: appPath)
    }

    /// Creates a disk image with no filesystem, so it can be attached but not mounted
    private func makeUnmountableDMG() throws -> String {
        let tempDirPath = try #require(
            TempDir.shared.path,
            "Could not get path for temp dir"
        )
        let dmgPath = (tempDirPath as NSString).appendingPathComponent("\(UUID().uuidString).dmg")
        let results = runCLI(
            "/usr/bin/hdiutil", arguments: ["create", "-size", "2m", "-layout", "NONE", dmgPath]
        )
        try #require(results.exitcode == 0, "Could not create test disk image: \(results.error)")
        return dmgPath
    }

    @Test func detachDevicesDetachesAttachedImageWithNoMountpoint() throws {
        let dmgPath = try makeUnmountableDMG()
        defer { try? FileManager.default.removeItem(atPath: dmgPath) }
        // attach without mounting, which gives us a device but no mountpoint
        let results = runCLI("/usr/bin/hdiutil", arguments: ["attach", dmgPath, "-nomount"])
        try #require(results.exitcode == 0, "Could not attach test disk image: \(results.error)")
        let devEntries = devEntriesForDiskImage(dmgPath)
        defer { detachDevices(devEntriesForDiskImage(dmgPath)) } // in case the test fails
        #expect(devEntries.isEmpty == false)
        #expect(diskImageIsMounted(dmgPath) == false)
        detachDevices(devEntries)
        #expect(devEntriesForDiskImage(dmgPath).isEmpty)
    }

    @Test func mountdmgThrowsAndLeavesNothingAttachedForUnmountableImage() throws {
        let dmgPath = try makeUnmountableDMG()
        defer { try? FileManager.default.removeItem(atPath: dmgPath) }
        defer { detachDevices(devEntriesForDiskImage(dmgPath)) } // in case the test fails
        #expect(throws: (any Error).self) {
            _ = try mountdmg(dmgPath)
        }
        #expect(devEntriesForDiskImage(dmgPath).isEmpty)
    }
}
