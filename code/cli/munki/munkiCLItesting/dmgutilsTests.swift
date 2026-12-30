//
//  dmgutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 7/16/26.
//

import Foundation
import Testing

/// Listings of what's attached (`hdiutil info`) can briefly leave out or lag behind a disk image that was just
/// attached or detached when other disk image operations are going on at the same time. Returns true if
/// `condition` becomes true within a few seconds.
func eventually(_ condition: () -> Bool) -> Bool {
    for _ in 0 ..< 20 {
        if condition() {
            return true
        }
        usleep(250_000)
    }
    return condition()
}

/// Every suite that attaches, mounts or lists disk images is nested in here. These tests attach and
/// detach real disk images and query `hdiutil info`, so they must not run in parallel with each
/// other (`.serialized` applies to nested suites too)
@Suite(.serialized)
enum DiskImageTests {}

extension DiskImageTests {
    /// These tests attach and detach real disk images and query `hdiutil info`, so they must not
    /// run in parallel with each other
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
                let fixturePath = try #require(
                    TestingResource.path(for: dmgName),
                    "Could not get path for \(dmgName)"
                )
                // work on a copy of our own: the other tests ask about these same disk images (with
                // hdiutil and diskutil) while this one has them mounted, and that confuses both
                let copyDirectory = NSTemporaryDirectory() + "dmgutils-" + UUID().uuidString
                try FileManager.default.createDirectory(atPath: copyDirectory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(atPath: copyDirectory) }
                let dmgPath = copyDirectory + "/" + dmgName
                try FileManager.default.copyItem(atPath: fixturePath, toPath: dmgPath)
                // disk image should not be mounted yet
                let diskIsMounted = diskImageIsMounted(dmgPath)
                #expect(diskIsMounted == false)
                // Continue testing this disk image only if it is not mounted currently
                if !diskIsMounted {
                    let mountPoint = try mountdmg(dmgPath)
                    // now disk image should be mounted
                    #expect(eventually { diskImageIsMounted(dmgPath) })
                    // test pathIsVolumeMountPoint()
                    #expect(eventually { pathIsVolumeMountPoint(mountPoint) })
                    // test diskImageForMountPoint()
                    #expect(eventually { diskImageForMountPoint(mountPoint) == dmgPath })
                    // test mountPointForDiskImage()
                    #expect(eventually { mountPointForDiskImage(dmgPath) == mountPoint })
                    // ensure the mounted disk image has the expected contents
                    #expect(FileManager.default.fileExists(atPath: mountPoint.appending("/Hello, World!")))
                    try unmountdmg(mountPoint)
                    // now disk image should no longer be mounted
                    #expect(eventually { !diskImageIsMounted(dmgPath) })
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

        /// Makes a small disk image of our own, and returns its path and the scratch directory to clean up
        private func makeSmallDiskImage() throws -> (image: String, scratch: String) {
            let scratch = NSTemporaryDirectory() + "dmgutils-small-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: scratch + "/source", withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: URL(fileURLWithPath: scratch + "/source/hello.txt"))
            let image = scratch + "/Small.dmg"
            try createTestDiskImage(from: scratch + "/source", format: "UDZO", volumeName: "SmallVol", at: image)
            return (image, scratch)
        }

        @Test func theAttachmentOfAMountpointIsKnownAndGoesWhenItIsUnmounted() throws {
            let (image, scratch) = try makeSmallDiskImage()
            defer { cleanUpDiskImageScratch(scratch) }
            let mountPoint = try mountdmg(image)
            let attachment = try #require(attachmentForMountPoint(mountPoint))
            #expect((attachment.imagePath as NSString).resolvingSymlinksInPath == (image as NSString).resolvingSymlinksInPath)
            #expect(!attachment.devEntries.isEmpty)
            #expect(attachmentForMountPoint("/not/a/mountpoint") == nil)
            // while it's mounted there are no leftovers to find
            #expect(unmountedAttachments(ofImage: image, among: attachment.devEntries).isEmpty)
            try unmountdmg(mountPoint)
            #expect(devEntriesForDiskImage(image).isEmpty)
        }

        @Test func anAttachmentWithNothingMountedIsFoundOnlyForItsOwnImageAndDevices() throws {
            let (image, scratch) = try makeSmallDiskImage()
            let (otherImage, otherScratch) = try makeSmallDiskImage()
            defer {
                cleanUpDiskImageScratch(scratch)
                cleanUpDiskImageScratch(otherScratch)
            }
            // attach without mounting anything
            let result = runCLI("/usr/bin/hdiutil", arguments: ["attach", "-nomount", "-nobrowse", image])
            try #require(result.exitcode == 0, "attach failed: \(result.error)")
            let devices = devEntriesForDiskImage(image)
            #expect(!devices.isEmpty)
            // found for the image, if the devices are ones we knew about
            #expect(Set(unmountedAttachments(ofImage: image, among: devices)) == Set(devices))
            // not for a device number we didn't know about, nor for another image
            #expect(unmountedAttachments(ofImage: image, among: []).isEmpty)
            #expect(unmountedAttachments(ofImage: otherImage, among: devices).isEmpty)
            detachDevices(devices)
            #expect(devEntriesForDiskImage(image).isEmpty)
        }

        @Test func unmountingSomethingThatIsAlreadyUnmountedIsNotAnError() throws {
            let (image, scratch) = try makeSmallDiskImage()
            defer { cleanUpDiskImageScratch(scratch) }
            let mountPoint = try mountdmg(image)
            try unmountdmg(mountPoint)
            // (something else got there first, say)
            try unmountdmg(mountPoint)
            // nor is a directory that's not a mount point
            try unmountdmg(scratch)
            #expect(mountPointIsListed(mountPoint) == false)
        }

        @Test func aMountPointIsListedWhileMountedAndNotAfter() throws {
            let (image, scratch) = try makeSmallDiskImage()
            defer { cleanUpDiskImageScratch(scratch) }
            let mountPoint = try mountdmg(image)
            #expect(eventually { mountPointIsListed(mountPoint) == true })
            try unmountdmg(mountPoint)
            #expect(eventually { mountPointIsListed(mountPoint) == false })
            #expect(mountPointIsListed("/not/a/mountpoint") == false)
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
}

struct retryingWhileBusyTests {
    private struct SomeError: Error, CustomStringConvertible {
        let description: String
    }

    @Test func aBusyErrorIsTriedAgainUntilItWorks() throws {
        var calls = 0
        let result = try retryingWhileBusy(attempts: 4) { () -> String in
            calls += 1
            if calls < 3 {
                throw SomeError(description: "The operation couldn’t be completed. Resource temporarily unavailable")
            }
            return "done"
        }
        #expect(result == "done")
        #expect(calls == 3)
    }

    @Test func aBusyErrorThatKeepsHappeningIsThrownInTheEnd() {
        var calls = 0
        #expect(throws: (any Error).self) {
            try retryingWhileBusy(attempts: 3) { () -> Int in
                calls += 1
                throw SomeError(description: "Resource temporarily unavailable")
            }
        }
        #expect(calls == 3)
    }

    @Test func anyOtherErrorIsThrownAtOnce() {
        var calls = 0
        #expect(throws: (any Error).self) {
            try retryingWhileBusy(attempts: 4) { () -> Int in
                calls += 1
                throw SomeError(description: "No such file or directory")
            }
        }
        #expect(calls == 1)
    }

    @Test func successTakesOneTry() throws {
        var calls = 0
        _ = try retryingWhileBusy { () -> Int in
            calls += 1
            return 1
        }
        #expect(calls == 1)
    }
}

struct setPermissionsTests {
    /// The current user and group, so chown works without root
    private func itemInfo(mode: String) -> PlistDict {
        return ["user": String(getuid()), "group": String(getgid()), "mode": mode]
    }

    @Test func aFailureToSetTheModeIsReturned() throws {
        let path = NSTemporaryDirectory() + "setPermissions-" + UUID().uuidString
        try Data().write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(setPermissions(itemInfo(mode: "not-a-mode"), path: path) != 0)
        #expect(setPermissions(itemInfo(mode: "o-w,go+rX"), path: path) == 0)
    }
}

struct copyFromDmgTests {
    @Test func havingNoItemsToCopyIsAnError() async throws {
        // this image can be mounted, so only the missing items can cause the error
        let dmgPath = try #require(TestingResource.path(for: "hfs_no_eula.dmg"))
        #expect(await copyFromDmg(dmgPath: dmgPath, itemList: []) != 0)
    }
}
