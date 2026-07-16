//
//  dmgutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 7/16/26.
//

import Testing

struct dmgutilsTests {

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

    @Test func mountDmgs() async throws {
        // test we can mount disk images in HFS+ and APFS formats,
        // with and without EULAs
        for dmgName in ["hfs_with_eula.dmg", "hfs_no_eula.dmg", "apfs_with_eula.dmg", "apfs_no_eula.dmg"] {
            let dmgPath = try #require(
                TestingResource.path(for: dmgName),
                "Could not get path for \(dmgName)"
            )
            let mountPoint = try mountdmg(dmgPath)
            #expect(FileManager.default.fileExists(atPath: mountPoint.appending("/Hello, World!")))
            try unmountdmg(mountPoint)
        }
    }

}
