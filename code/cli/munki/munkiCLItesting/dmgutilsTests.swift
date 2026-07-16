//
//  dmgutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 7/16/26.
//

import Testing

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

    @Test func dmgHasSLAReturnsTrueForHfsWithEulaDMG() async throws {
        // Test we can tell if HFS+ DMG has EULA
        let dmgName = "hfs_with_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == true)
    }

    @Test func dmgHasSLAReturnsFalseForHfsWithNoEulaDMG() async throws {
        // Test we can tell if HFS+ DMG has no EULA
        let dmgName = "hfs_no_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == false)
    }

    @Test func dmgHasSLAReturnsTrueForApfsWithEulaDMG() async throws {
        // Test we can tell if APFS DMG has EULA
        let dmgName = "apfs_with_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == true)
    }

    @Test func dmgHasSLAReturnsFalseForApfsWithNoEulaDMG() async throws {
        // Test we can tell if APFS DMG has no EULA
        let dmgName = "hfs_no_eula.dmg"
        let dmgPath = try #require(
            TestingResource.path(for: dmgName),
            "Could not get path for \(dmgName)"
        )
        #expect(dmgHasSLA(dmgPath) == false)
    }

    @Test func dmgIsWritableReturnsFalseForReadOnlyDMGs() async throws {
        // Ensure read-only disk images are detected as such
        for dmgName in ["hfs_with_eula.dmg", "hfs_no_eula.dmg", "apfs_with_eula.dmg", "apfs_no_eula.dmg"] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            #expect(dmgIsWritable(dmgPath) == false)
        }
    }

    @Test func dmgIsWritableReturnsTrueForReadWriteDMGs() async throws {
        // Ensure writable disk images are detected as such
        for dmgName in ["hfs_rw.dmg", "apfs_rw.dmg"] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            #expect(dmgIsWritable(dmgPath) == true)
        }
    }

    @Test func pathIsVolumeMountPointReturnsFalseForNonMountPath() async throws {
        // test that a directory that is not a volume mount point is detected as such
        #expect(pathIsVolumeMountPoint("/Users/Shared") == false)
    }

    @Test func testsThatMountAndUnmountDMGs() async throws {
        // can we mount and unmount disk images and get
        // info about the mountpoints?
        for dmgName in ["hfs_with_eula.dmg", "hfs_no_eula.dmg", "apfs_with_eula.dmg", "apfs_no_eula.dmg", "hfs_rw.dmg", "apfs_rw.dmg"] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            // disk image should not be mounted yet
            #expect(diskImageIsMounted(dmgPath) == false)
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
