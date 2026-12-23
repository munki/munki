//
//  repocleanTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/23/26.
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

extension ScratchRepo {
    /// Adds a pkginfo for Foo at `version`, and the installer it refers to
    func addFoo(_ version: String, installer: Bool = true, pkginfoName: String? = nil) throws {
        let location = "Foo-\(version).dmg"
        let pkginfo: PlistDict = [
            "name": "Foo", "version": version, "catalogs": ["production"],
            "installer_item_location": location, "installer_item_size": 1,
        ]
        let fileName = pkginfoName ?? "Foo-\(version).plist"
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: root + "/pkgsinfo/" + fileName))
        if installer {
            try Data("installer".utf8).write(to: URL(fileURLWithPath: root + "/pkgs/" + location))
        }
    }

    func addManifest(_ name: String, items: [String]) throws {
        try plistToData(["managed_installs": items] as PlistDict).write(to: URL(fileURLWithPath: root + "/manifests/" + name))
    }

    func writeRaw(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: root + "/" + path))
    }

    func exists(_ path: String) -> Bool {
        return FileManager.default.fileExists(atPath: root + "/" + path)
    }
}

struct repocleanRefusalTests {
    private func cleaner(_ repo: ScratchRepo, auto: Bool = true, keep: Int = 1) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: auto, keep: keep, repoURL: "scratch"))
    }

    /// Foo 1.0, 2.0 and 3.0 with their installers, and a manifest that uses Foo. With keep 1, 1.0 and 2.0 can go.
    private func repoWithThreeVersions() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        try repo.addManifest("site_default", items: ["Foo"])
        return repo
    }

    @Test func oldVersionsAreDeletedWhenAllIsWell() async throws {
        let repo = try repoWithThreeVersions()
        let result = await cleaner(repo).clean()
        #expect(result)
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist") && !repo.exists("pkgs/Foo-2.0.dmg"))
        #expect(repo.exists("pkgsinfo/Foo-3.0.plist") && repo.exists("pkgs/Foo-3.0.dmg"))
    }

    @Test func aPkginfoThatCantBeParsedStopsAllDeletion() async throws {
        let repo = try repoWithThreeVersions()
        // this pkginfo's installer would look orphaned
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        try Data("installer".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/Broken.dmg"))
        let c = cleaner(repo)
        let result = await c.clean()
        #expect(!result)
        #expect(!c.errors.isEmpty)
        #expect(repo.exists("pkgs/Broken.dmg"))
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist") && repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func aPkginfoWithoutAVersionStopsAllDeletion() async throws {
        let repo = try repoWithThreeVersions()
        let pkginfo: PlistDict = ["name": "NoVersion", "installer_item_location": "NoVersion.dmg"]
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/NoVersion.plist"))
        try Data("installer".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/NoVersion.dmg"))
        let result = await cleaner(repo).clean()
        #expect(!result)
        #expect(repo.exists("pkgs/NoVersion.dmg"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func aManifestThatCantBeReadStopsAllDeletion() async throws {
        let repo = try repoWithThreeVersions()
        // (if it could be read it would pin Foo-1.0)
        try repo.writeRaw("manifests/pinned", "this is not a plist")
        let result = await cleaner(repo).clean()
        #expect(!result)
        #expect(repo.exists("pkgs/Foo-1.0.dmg") && repo.exists("pkgsinfo/Foo-1.0.plist"))
    }

    @Test func aListingThatFailsStopsAllDeletion() async throws {
        for kind in ["pkgsinfo", "pkgs", "manifests"] {
            let repo = try repoWithThreeVersions()
            repo.failListing = [kind]
            let c = cleaner(repo)
            let result = await c.clean()
            #expect(!result, "\(kind)")
            #expect(c.errors.contains { $0.contains("list of \(kind)") })
            #expect(repo.exists("pkgs/Foo-1.0.dmg") && repo.exists("pkgs/Foo-3.0.dmg"))
        }
    }

    @Test func noPkgsinfoItemsButSomePkgsStopsAllDeletion() async throws {
        let repo = try repoWithThreeVersions()
        // the pkgsinfo directory is unreadable, which lists as empty
        try FileManager.default.removeItem(atPath: repo.root + "/pkgsinfo")
        let c = cleaner(repo)
        let result = await c.clean()
        #expect(!result)
        #expect(c.errors.contains { $0.contains("Found no pkgsinfo items") })
        #expect(["Foo-1.0.dmg", "Foo-2.0.dmg", "Foo-3.0.dmg"].allSatisfy { repo.exists("pkgs/" + $0) })
    }

    @Test func noManifestsStopsAnAutoRunButNotAnInteractiveOne() async throws {
        let repo = try repoWithThreeVersions()
        try FileManager.default.removeItem(atPath: repo.root + "/manifests/site_default")
        let auto = cleaner(repo, auto: true)
        let interactive = cleaner(repo, auto: false)
        for c in [auto, interactive] {
            await c.analyzeManifests()
            await c.analyzePkgsinfo()
            await c.findOrphanedPkgs()
            c.checkListings()
        }
        #expect(auto.warnings.count == 1)
        #expect(auto.reasonNotToDelete() != nil)
        // a person can see the warning and decide
        #expect(interactive.reasonNotToDelete() == nil)
        // and an auto run really does stop
        #expect(await !cleaner(repo, auto: true).clean())
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func errorsWithNothingToDeleteStillMeanFailure() async throws {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        let c = cleaner(repo)
        #expect(await !c.clean())
        // (there was nothing to delete, so nothing was)
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist") && repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(c.deletionErrors.isEmpty)
    }

    @Test func aRepoWithNothingToDoAndNoProblemsSucceeds() async throws {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addManifest("site_default", items: ["Foo"])
        #expect(await cleaner(repo).clean())
    }

    @Test func refusingMeansNothingIsDeletedEvenWhenOrphansExist() async throws {
        let repo = try repoWithThreeVersions()
        try Data("x".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/Orphan.dmg"))
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        #expect(await !cleaner(repo).clean())
        #expect(repo.exists("pkgs/Orphan.dmg"))
    }
}

struct pkgsItemPathTests {
    @Test func ordinaryPathsAreKept() {
        #expect(normalizedPkgsItemPath("Foo-1.0.dmg") == "Foo-1.0.dmg")
        #expect(normalizedPkgsItemPath("apps/Foo/Foo-1.0.pkg") == "apps/Foo/Foo-1.0.pkg")
        #expect(normalizedPkgsItemPath("apps/..hidden/a..b.pkg") == "apps/..hidden/a..b.pkg")
    }

    @Test func dotComponentsAndDoubledSlashesAreRemovedToMatchHowTheRepoListsItems() {
        #expect(normalizedPkgsItemPath("./Foo.dmg") == "Foo.dmg")
        #expect(normalizedPkgsItemPath("apps//Foo.dmg") == "apps/Foo.dmg")
        #expect(normalizedPkgsItemPath("apps/./Foo.dmg") == "apps/Foo.dmg")
    }

    @Test func pathsThatCouldLeavePkgsAreRefused() {
        for path in ["../pkgsinfo/Victim.plist", "apps/../../manifests/site_default", "..", "a/..", "/etc/passwd", "/"] {
            #expect(normalizedPkgsItemPath(path) == nil, "\(path)")
        }
    }

    @Test func emptyAndUnprintablePathsAreRefused() {
        for path in ["", ".", "./", "a\u{0}b", "a\nb", "x\u{1B}[0m", "x\u{7F}"] {
            #expect(normalizedPkgsItemPath(path) == nil, "\(path.debugDescription)")
        }
    }
}

struct repocleanUnsafeLocationTests {
    private func cleaner(_ repo: ScratchRepo) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
    }

    private func addPkginfo(_ repo: ScratchRepo, name: String, version: String, location: String, key: String = "installer_item_location") throws {
        let pkginfo: PlistDict = ["name": name, "version": version, "catalogs": ["production"], key: location]
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/\(name)-\(version).plist"))
    }

    @Test func aLocationThatLeavesPkgsStopsAllDeletionAndDeletesNothingElsewhere() async throws {
        for (key, location) in [("installer_item_location", "../pkgsinfo/Victim-1.0.plist"),
                                ("uninstaller_item_location", "../manifests/site_default"),
                                ("installer_item_location", "/etc/hosts")]
        {
            let repo = try ScratchRepo()
            try repo.addFoo("2.0")
            try repo.addFoo("3.0")
            try repo.addManifest("site_default", items: ["Foo"])
            // an old version, to be deleted, with a location that points at something else
            try addPkginfo(repo, name: "Foo", version: "1.0", location: location, key: key)
            let victimPkginfo: PlistDict = ["name": "Victim", "version": "1.0", "catalogs": ["production"]]
            try plistToData(victimPkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Victim-1.0.plist"))
            let c = cleaner(repo)
            #expect(await !c.clean(), "\(location)")
            #expect(c.errors.contains { $0.contains("Unsafe \(key)") })
            #expect(repo.exists("pkgsinfo/Victim-1.0.plist"))
            #expect(repo.exists("manifests/site_default"))
            #expect(repo.exists("pkgs/Foo-2.0.dmg"))
        }
    }

    @Test func deleteItemsNeverDeletesAnUnsafeLocationEvenIfOneGetsThrough() async throws {
        let repo = try ScratchRepo()
        try repo.writeRaw("pkgsinfo/Victim.plist", "x")
        try repo.writeRaw("pkgs/Safe.dmg", "x")
        // (the pkginfo items have to exist, or they can't be deleted, and then their pkgs are kept)
        try repo.writeRaw("pkgsinfo/Old.plist", "x")
        try repo.writeRaw("pkgsinfo/Old2.plist", "x")
        let c = cleaner(repo)
        c.itemsToDelete = [
            ["resource_identifier": "pkgsinfo/Old.plist", "pkg_path": "../pkgsinfo/Victim.plist"],
            ["resource_identifier": "pkgsinfo/Old2.plist", "pkg_path": "Safe.dmg", "uninstallpkg_path": "apps/../../pkgsinfo/Victim.plist"],
        ]
        await c.deleteItems()
        #expect(repo.exists("pkgsinfo/Victim.plist"))
        #expect(!repo.exists("pkgs/Safe.dmg"))
    }

    @Test func aLocationWrittenWithDotsIsStillSeenAsReferencedAndNotDeletedAsAnOrphan() async throws {
        let repo = try ScratchRepo()
        try repo.addManifest("site_default", items: ["Solo"])
        try addPkginfo(repo, name: "Solo", version: "1.0", location: "./apps//Solo-1.0.dmg")
        try FileManager.default.createDirectory(atPath: repo.root + "/pkgs/apps", withIntermediateDirectories: true)
        try repo.writeRaw("pkgs/apps/Solo-1.0.dmg", "installer")
        try repo.writeRaw("pkgs/Orphan.dmg", "x")
        let c = cleaner(repo)
        #expect(await c.clean())
        #expect(c.errors.isEmpty)
        #expect(repo.exists("pkgs/apps/Solo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Orphan.dmg"))
    }
}

struct repocleanFailedDeleteTests {
    private func cleaner(_ repo: ScratchRepo) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
    }

    /// Foo 1.0, 2.0 and 3.0 with their installers and a manifest. With keep 1, 1.0 and 2.0 are to be deleted.
    private func repoWithThreeVersions() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        try repo.addManifest("site_default", items: ["Foo"])
        return repo
    }

    @Test func anInstallerIsKeptWhenItsPkginfoCantBeDeleted() async throws {
        let repo = try repoWithThreeVersions()
        repo.failDeletes = ["pkgsinfo/Foo-1.0.plist"]
        _ = await cleaner(repo).clean()
        // 1.0's pkginfo is still there, so its installer has to be too
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
        // the others are deleted as usual
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist") && !repo.exists("pkgs/Foo-2.0.dmg"))
        #expect(repo.exists("pkgsinfo/Foo-3.0.plist") && repo.exists("pkgs/Foo-3.0.dmg"))
    }

    @Test func aSharedInstallerIsKeptWhenAnyPkginfoThatUsesItCantBeDeleted() async throws {
        let repo = try repoWithThreeVersions()
        // a second pkginfo for 1.0 that uses the same installer
        try repo.addFoo("1.0", pkginfoName: "Foo-1.0-copy.plist")
        // (the copy sorts after Foo-1.0.plist in the listing, so the first is removed before the failure)
        repo.failDeletes = ["pkgsinfo/Foo-1.0-copy.plist"]
        _ = await cleaner(repo).clean()
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(repo.exists("pkgsinfo/Foo-1.0-copy.plist"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func aSharedInstallerIsKeptWhenTheFailingPkginfoIsRemovedFirst() async throws {
        let repo = try repoWithThreeVersions()
        try repo.addFoo("1.0", pkginfoName: "Foo-1.0-copy.plist")
        repo.failDeletes = ["pkgsinfo/Foo-1.0.plist"]
        _ = await cleaner(repo).clean()
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(!repo.exists("pkgsinfo/Foo-1.0-copy.plist"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func anUninstallerIsKeptToo() async throws {
        let repo = try repoWithThreeVersions()
        let pkginfo: PlistDict = [
            "name": "Foo", "version": "0.5", "catalogs": ["production"],
            "installer_item_location": "Foo-0.5.dmg", "uninstaller_item_location": "Foo-0.5-uninstall.pkg",
        ]
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Foo-0.5.plist"))
        try repo.writeRaw("pkgs/Foo-0.5.dmg", "x")
        try repo.writeRaw("pkgs/Foo-0.5-uninstall.pkg", "x")
        repo.failDeletes = ["pkgsinfo/Foo-0.5.plist"]
        _ = await cleaner(repo).clean()
        #expect(repo.exists("pkgs/Foo-0.5.dmg") && repo.exists("pkgs/Foo-0.5-uninstall.pkg"))
    }

    @Test func aSharedInstallerIsDeletedOnceWhenAllItsPkginfoAreDeleted() async throws {
        let repo = try repoWithThreeVersions()
        try repo.addFoo("1.0", pkginfoName: "Foo-1.0-copy.plist")
        _ = await cleaner(repo).clean()
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgsinfo/Foo-1.0-copy.plist"))
        #expect(!repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func aFailedPkgDeleteDoesNotStopTheRest() async throws {
        let repo = try repoWithThreeVersions()
        repo.failDeletes = ["pkgs/Foo-1.0.dmg"]
        _ = await cleaner(repo).clean()
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Foo-2.0.dmg"))
    }
}

struct repocleanKeepTests {
    private func repoWithOldVersions() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        // a manifest that doesn't use Foo, so nothing pins any version (and having no manifests at all
        // would stop an auto run for another reason)
        try repo.addManifest("site_default", items: ["Other"])
        return repo
    }

    @Test func zeroOrNegativeKeepDeletesNothing() async throws {
        for keep in [0, -1, -100] {
            let repo = try repoWithOldVersions()
            let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: keep, repoURL: "scratch"))
            #expect(await !c.clean(), "keep \(keep)")
            for version in ["1.0", "2.0", "3.0"] {
                #expect(repo.exists("pkgsinfo/Foo-\(version).plist") && repo.exists("pkgs/Foo-\(version).dmg"), "keep \(keep)")
            }
        }
    }

    @Test func keepingOneKeepsTheNewestVersion() async throws {
        let repo = try repoWithOldVersions()
        try repo.addManifest("site_default", items: ["Foo"])
        let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
        #expect(await c.clean())
        #expect(repo.exists("pkgsinfo/Foo-3.0.plist") && repo.exists("pkgs/Foo-3.0.dmg"))
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist") && !repo.exists("pkgsinfo/Foo-1.0.plist"))
    }

    @Test func keepingMoreKeepsMore() async throws {
        let repo = try repoWithOldVersions()
        try repo.addManifest("site_default", items: ["Foo"])
        let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 2, repoURL: "scratch"))
        #expect(await c.clean())
        #expect(repo.exists("pkgsinfo/Foo-3.0.plist") && repo.exists("pkgsinfo/Foo-2.0.plist"))
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
    }
}

struct repocleanCaseTests {
    private func cleaner(_ repo: ScratchRepo, keep: Int = 1) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: keep, repoURL: "scratch"))
    }

    private func addPkginfo(_ repo: ScratchRepo, version: String, location: String) throws {
        let pkginfo: PlistDict = ["name": "Foo", "version": version, "catalogs": ["production"], "installer_item_location": location]
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Foo-\(version).plist"))
    }

    @Test func pathSetIgnoresCase() {
        var set = PkgPathSet()
        set.insert("Apps/Foo.dmg")
        #expect(set.contains("apps/foo.dmg"))
        #expect(set.contains("APPS/FOO.DMG"))
        #expect(!set.contains("apps/foo2.dmg"))
        #expect(!PkgPathSet().contains("apps/foo.dmg"))
    }

    @Test func anInstallerReferencedWithDifferentCaseIsNotAnOrphan() async throws {
        let repo = try ScratchRepo()
        try repo.addManifest("site_default", items: ["Foo"])
        try addPkginfo(repo, version: "1.0", location: "Apps/Foo-1.0.dmg")
        try FileManager.default.createDirectory(atPath: repo.root + "/pkgs/apps", withIntermediateDirectories: true)
        try repo.writeRaw("pkgs/apps/foo-1.0.dmg", "installer")
        try repo.writeRaw("pkgs/Orphan.dmg", "x")
        let c = cleaner(repo)
        #expect(await c.clean())
        #expect(c.orphanedPkgs == ["Orphan.dmg"])
        #expect(repo.exists("pkgs/apps/foo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Orphan.dmg"))
    }

    @Test func anInstallerAKeptItemUsesIsNotDeletedWhenAnOldItemNamesItWithDifferentCase() async throws {
        let repo = try ScratchRepo()
        try repo.addManifest("site_default", items: ["Foo"])
        // the old version refers to the installer in lower case; the kept one in mixed case
        try addPkginfo(repo, version: "1.0", location: "foo-shared.dmg")
        try addPkginfo(repo, version: "2.0", location: "Foo-Shared.dmg")
        try repo.writeRaw("pkgs/Foo-Shared.dmg", "installer")
        let c = cleaner(repo)
        #expect(await c.clean())
        // the old pkginfo is deleted
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(repo.exists("pkgsinfo/Foo-2.0.plist"))
        // but the file the kept pkginfo needs is still there
        #expect(repo.exists("pkgs/Foo-Shared.dmg"))
    }

    @Test func installersNothingRefersToAreStillDeletedInAutoMode() async throws {
        let repo = try ScratchRepo()
        try repo.addManifest("site_default", items: ["Foo"])
        try addPkginfo(repo, version: "1.0", location: "Foo-1.0.dmg")
        try repo.writeRaw("pkgs/Foo-1.0.dmg", "installer")
        try repo.writeRaw("pkgs/Foo-1.0.dmg.old", "x")
        try repo.writeRaw("pkgs/Other.dmg", "x")
        let c = cleaner(repo)
        #expect(await c.clean())
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Other.dmg"))
        // a file that doesn't look like an installer is not deleted without being asked
        #expect(repo.exists("pkgs/Foo-1.0.dmg.old"))
    }
}

struct repocleanResultTests {
    private func cleaner(_ repo: ScratchRepo) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
    }

    private func repoWithThreeVersions() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        try repo.addManifest("site_default", items: ["Foo"])
        return repo
    }

    @Test func aCleanRunSucceeds() async throws {
        let repo = try repoWithThreeVersions()
        let c = cleaner(repo)
        #expect(await c.clean())
        #expect(c.deletionErrors.isEmpty)
    }

    @Test func aFailedDeletionOfAPkginfoMakesTheRunFail() async throws {
        let repo = try repoWithThreeVersions()
        repo.failDeletes = ["pkgsinfo/Foo-1.0.plist"]
        let c = cleaner(repo)
        #expect(await !c.clean())
        #expect(c.deletionErrors.count == 1)
        // the rest of the work was still done
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist"))
    }

    @Test func aFailedDeletionOfAPkgMakesTheRunFail() async throws {
        let repo = try repoWithThreeVersions()
        repo.failDeletes = ["pkgs/Foo-2.0.dmg"]
        let c = cleaner(repo)
        #expect(await !c.clean())
        #expect(c.deletionErrors.contains { $0.contains("pkgs/Foo-2.0.dmg") })
    }

    @Test func aFailedDeletionOfAnOrphanMakesTheRunFail() async throws {
        let repo = try repoWithThreeVersions()
        try repo.writeRaw("pkgs/Orphan.dmg", "x")
        repo.failDeletes = ["pkgs/Orphan.dmg"]
        let c = cleaner(repo)
        #expect(await !c.clean())
        #expect(c.deletionErrors.contains { $0.contains("pkgs/Orphan.dmg") })
    }

    @Test func aFailureToRebuildTheCatalogsMakesTheRunFail() async throws {
        let repo = try repoWithThreeVersions()
        repo.failPuts = ["catalogs/all"]
        let c = cleaner(repo)
        #expect(await !c.clean())
        // the deletions themselves went fine
        #expect(c.deletionErrors.isEmpty)
        #expect(!repo.exists("pkgs/Foo-1.0.dmg"))
    }
}

struct repocleanManifestPinTests {
    private func cleaner(_ repo: ScratchRepo) -> RepoCleaner {
        return RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
    }

    private func conditional(_ inner: PlistDict) -> PlistDict {
        return ["condition": "TRUEPREDICATE"].merging(inner) { _, new in new }
    }

    /// Foo 1.0, 2.0 and 3.0 with installers, and one manifest, where only 3.0 is among the newest `keep` (1).
    /// Returns whether Foo 1.0 survived cleaning, and 2.0 too.
    private func clean(withManifest manifest: PlistDict) async throws -> (oneSurvived: Bool, twoSurvived: Bool) {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        try plistToData(manifest).write(to: URL(fileURLWithPath: repo.root + "/manifests/site_default"))
        let c = cleaner(repo)
        #expect(await c.clean())
        return (repo.exists("pkgsinfo/Foo-1.0.plist") && repo.exists("pkgs/Foo-1.0.dmg"),
                repo.exists("pkgsinfo/Foo-2.0.plist") && repo.exists("pkgs/Foo-2.0.dmg"))
    }

    @Test func withoutAPinTheOldVersionsAreDeleted() async throws {
        let result = try await clean(withManifest: ["managed_installs": ["Foo"]])
        #expect(!result.oneSurvived && !result.twoSurvived)
    }

    @Test func aPinInTheManifestKeepsThatVersion() async throws {
        let result = try await clean(withManifest: ["managed_installs": ["Foo", "Foo-1.0"]])
        #expect(result.oneSurvived)
        #expect(!result.twoSurvived)
    }

    @Test func aPinInAConditionalItemKeepsThatVersion() async throws {
        let manifest: PlistDict = ["managed_installs": ["Foo"], "conditional_items": [conditional(["managed_installs": ["Foo-1.0"]])]]
        #expect(try await clean(withManifest: manifest).oneSurvived)
    }

    @Test func aPinInANestedConditionalItemKeepsThatVersion() async throws {
        let inner = conditional(["optional_installs": ["Foo-1.0"]])
        let outer = conditional(["conditional_items": [inner]])
        let manifest: PlistDict = ["managed_installs": ["Foo"], "conditional_items": [outer]]
        let result = try await clean(withManifest: manifest)
        #expect(result.oneSurvived)
        #expect(!result.twoSurvived)
    }

    @Test func aPinInADeeplyNestedConditionalItemKeepsThatVersion() async throws {
        var item = conditional(["managed_uninstalls": ["Foo-1.0"]])
        for _ in 0 ..< 5 {
            item = conditional(["conditional_items": [item]])
        }
        let manifest: PlistDict = ["managed_installs": ["Foo"], "conditional_items": [item]]
        #expect(try await clean(withManifest: manifest).oneSurvived)
    }

    @Test func pinsUnderEveryKeyTheClientReadsAreRespected() async throws {
        for key in ["managed_installs", "managed_uninstalls", "managed_updates", "optional_installs",
                    "optional_uninstalls", "default_installs", "featured_items"]
        {
            // (not a dictionary literal with both, as the key can be managed_installs)
            var manifest: PlistDict = ["managed_installs": ["Foo"]]
            manifest[key] = (manifest[key] as? [String] ?? []) + ["Foo-1.0"]
            #expect(try await clean(withManifest: manifest).oneSurvived, "\(key)")
        }
    }

    @Test func conditionalItemsThatAreNotDictionariesAreIgnored() async throws {
        let manifest: PlistDict = ["managed_installs": ["Foo"], "conditional_items": ["junk", 5]]
        let result = try await clean(withManifest: manifest)
        #expect(!result.oneSurvived)
    }
}

struct repocleanChangedRepoTests {
    /// Foo 1.0, 2.0 and 3.0 with installers and a manifest that uses Foo. With keep 1, 1.0 and 2.0 are to be deleted.
    private func repoWithThreeVersions() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        for version in ["1.0", "2.0", "3.0"] {
            try repo.addFoo(version)
        }
        try repo.addManifest("site_default", items: ["Foo"])
        return repo
    }

    /// Cleans the repo, changing it with `change` after it's analyzed and before it is analyzed again
    private func clean(_ repo: ScratchRepo, change: @escaping () async throws -> Void) async -> (succeeded: Bool, cleaner: RepoCleaner) {
        let cleaner = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
        cleaner.beforeReverify = { try? await change() }
        return await (cleaner.clean(), cleaner)
    }

    @Test func aRepoThatDidntChangeIsCleanedAsPlanned() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {}
        #expect(succeeded)
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist") && !repo.exists("pkgs/Foo-2.0.dmg"))
        #expect(repo.exists("pkgsinfo/Foo-3.0.plist") && repo.exists("pkgs/Foo-3.0.dmg"))
    }

    @Test func aVersionPinnedInTheMeantimeIsKept() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {
            try repo.addManifest("new_manifest", items: ["Foo-1.0"])
        }
        #expect(succeeded)
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist") && repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgsinfo/Foo-2.0.plist") && !repo.exists("pkgs/Foo-2.0.dmg"))
    }

    @Test func anOrphanThatGetsAPkginfoInTheMeantimeIsKept() async throws {
        let repo = try repoWithThreeVersions()
        try repo.writeRaw("pkgs/Uploaded.dmg", "installer")
        let (succeeded, _) = await clean(repo) {
            let pkginfo: PlistDict = ["name": "Bar", "version": "1.0", "catalogs": ["production"], "installer_item_location": "Uploaded.dmg"]
            try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Bar-1.0.plist"))
        }
        #expect(succeeded)
        #expect(repo.exists("pkgs/Uploaded.dmg"))
        // the rest of the plan went ahead
        #expect(!repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func anInstallerThatANewPkginfoSharesIsKeptEvenWhenThatPkginfoIsNotDeleted() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {
            // an old version appears that uses Foo 1.0's installer; it's not in the plan we confirmed
            let pkginfo: PlistDict = ["name": "Foo", "version": "0.5", "catalogs": ["production"], "installer_item_location": "Foo-1.0.dmg"]
            try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Foo-0.5.plist"))
        }
        #expect(succeeded)
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
        #expect(repo.exists("pkgsinfo/Foo-0.5.plist"))
        #expect(repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func nothingNewIsDeletedThatWasNotInTheConfirmedPlan() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {
            try repo.writeRaw("pkgs/NewOrphan.dmg", "x")
            let pkginfo: PlistDict = ["name": "Foo", "version": "0.5", "catalogs": ["production"], "installer_item_location": "Foo-0.5.dmg"]
            try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Foo-0.5.plist"))
            try repo.writeRaw("pkgs/Foo-0.5.dmg", "x")
        }
        #expect(succeeded)
        #expect(repo.exists("pkgs/NewOrphan.dmg"))
        #expect(repo.exists("pkgsinfo/Foo-0.5.plist") && repo.exists("pkgs/Foo-0.5.dmg"))
    }

    @Test func anItemThatIsGoneInTheMeantimeIsNotAProblem() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, cleaner) = await clean(repo) {
            try FileManager.default.removeItem(atPath: repo.root + "/pkgsinfo/Foo-2.0.plist")
            try FileManager.default.removeItem(atPath: repo.root + "/pkgs/Foo-2.0.dmg")
        }
        #expect(succeeded)
        #expect(cleaner.deletionErrors.isEmpty)
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func aProblemFoundTheSecondTimeStopsAllDeletion() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {
            try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        }
        #expect(!succeeded)
        for version in ["1.0", "2.0", "3.0"] {
            #expect(repo.exists("pkgsinfo/Foo-\(version).plist") && repo.exists("pkgs/Foo-\(version).dmg"))
        }
    }

    @Test func ifEverythingIsProtectedInTheMeantimeNothingIsDeletedAndCatalogsAreLeftAlone() async throws {
        let repo = try repoWithThreeVersions()
        let (succeeded, _) = await clean(repo) {
            try repo.addManifest("new_manifest", items: ["Foo-1.0", "Foo-2.0"])
        }
        #expect(succeeded)
        for version in ["1.0", "2.0", "3.0"] {
            #expect(repo.exists("pkgsinfo/Foo-\(version).plist") && repo.exists("pkgs/Foo-\(version).dmg"))
        }
        // (nothing was deleted, so the catalogs weren't rebuilt)
        #expect(repo.catalogFiles().isEmpty)
    }
}

struct repocleanOrphanConfirmationTests {
    /// A repo with Foo 1.0 and 2.0 (1.0 is to be deleted, with keep 1), an orphaned installer and an orphaned README
    private func repoWithOrphans() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addFoo("2.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgs/Orphan.dmg", "installer")
        try repo.writeRaw("pkgs/README.txt", "notes")
        return repo
    }

    /// Cleans interactively, answering the questions in order ("y" or "n", and "n" for any beyond those).
    /// Returns whether it succeeded and the questions that were asked.
    private func clean(_ repo: ScratchRepo, answers: [String], onQuestion: ((Int, String) -> Void)? = nil) async -> (Bool, [String]) {
        let cleaner = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: false, keep: 1, repoURL: "scratch"))
        var asked = [String]()
        cleaner.ask = { question in
            let index = asked.count
            asked.append(question)
            onQuestion?(index, question)
            return index < answers.count ? answers[index] : "n"
        }
        let result = await cleaner.clean()
        return (result, asked)
    }

    @Test func eachKindOfDeletionIsAskedAboutSeparately() async throws {
        let repo = try repoWithOrphans()
        let (succeeded, asked) = await clean(repo, answers: ["y", "y", "y", "y"])
        #expect(succeeded)
        // pkginfo (asked twice), orphaned installers, other files
        #expect(asked.count == 4)
        guard asked.count == 4 else { return } // (so a wrong count is a failure, not a crash)
        #expect(asked[0].contains("pkginfo and pkg items") && asked[1].contains("Are you sure"))
        #expect(asked[2].contains("orphaned installer item"))
        #expect(asked[3].contains("other file"))
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Orphan.dmg"))
        #expect(!repo.exists("pkgs/README.txt"))
    }

    @Test func otherFilesAreOnlyDeletedIfTheirOwnQuestionIsAnsweredYes() async throws {
        let repo = try repoWithOrphans()
        let (succeeded, _) = await clean(repo, answers: ["y", "y", "y", "n"])
        #expect(succeeded)
        #expect(!repo.exists("pkgs/Orphan.dmg"))
        #expect(repo.exists("pkgs/README.txt"))
    }

    @Test func decliningTheInstallersStillAllowsDeletingTheOtherFiles() async throws {
        let repo = try repoWithOrphans()
        _ = await clean(repo, answers: ["y", "y", "n", "y"])
        #expect(repo.exists("pkgs/Orphan.dmg"))
        #expect(!repo.exists("pkgs/README.txt"))
    }

    @Test func decliningThePkginfoItemsDoesNotSkipTheOrphanQuestions() async throws {
        let repo = try repoWithOrphans()
        // (a "no" to the first question means "Are you sure?" isn't asked)
        let (_, asked) = await clean(repo, answers: ["n", "y", "n"])
        #expect(asked.count == 3)
        guard asked.count == 3 else { return }
        #expect(asked[1].contains("orphaned installer item"))
        #expect(repo.exists("pkgsinfo/Foo-1.0.plist") && repo.exists("pkgs/Foo-1.0.dmg"))
        #expect(!repo.exists("pkgs/Orphan.dmg"))
    }

    @Test func sayingNoToEverythingDeletesNothing() async throws {
        let repo = try repoWithOrphans()
        let (succeeded, _) = await clean(repo, answers: [])
        #expect(succeeded)
        for path in ["pkgsinfo/Foo-1.0.plist", "pkgs/Foo-1.0.dmg", "pkgs/Orphan.dmg", "pkgs/README.txt"] {
            #expect(repo.exists(path), "\(path)")
        }
    }

    @Test func noOtherFilesMeansNoQuestionAboutThem() async throws {
        let repo = try repoWithOrphans()
        try FileManager.default.removeItem(atPath: repo.root + "/pkgs/README.txt")
        let (_, asked) = await clean(repo, answers: ["y", "y", "y"])
        #expect(asked.count == 3)
        #expect(!asked.contains { $0.contains("other file") })
    }

    @Test func anInstallerUploadedWhileWeWaitForTheAnswerIsKept() async throws {
        let repo = try repoWithOrphans()
        // while the person is deciding about the orphaned installers, a pkginfo for Orphan.dmg is imported
        let (succeeded, _) = await clean(repo, answers: ["y", "y", "y", "n"]) { index, _ in
            if index == 2 {
                let pkginfo: PlistDict = ["name": "Bar", "version": "1.0", "catalogs": ["production"], "installer_item_location": "Orphan.dmg"]
                try? plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Bar-1.0.plist"))
            }
        }
        #expect(succeeded)
        #expect(repo.exists("pkgs/Orphan.dmg"))
        // and the earlier deletion of pkginfo items went ahead
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
    }

    @Test func autoModeDeletesOrphanedInstallersButNotOtherFilesAndAsksNothing() async throws {
        let repo = try repoWithOrphans()
        let cleaner = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
        var asked = 0
        cleaner.ask = { _ in
            asked += 1
            return "y"
        }
        #expect(await cleaner.clean())
        #expect(asked == 0)
        #expect(!repo.exists("pkgs/Orphan.dmg"))
        #expect(repo.exists("pkgs/README.txt"))
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
    }

    @Test func orphansAreSplitIntoInstallersAndOtherFiles() async throws {
        let repo = try repoWithOrphans()
        try repo.writeRaw("pkgs/Tool.pkg", "x")
        try repo.writeRaw("pkgs/Tool.MPKG", "x")
        try repo.writeRaw("pkgs/macOS.iso", "x")
        let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
        await c.analyzeManifests()
        await c.analyzePkgsinfo()
        await c.findOrphanedPkgs()
        #expect(Set(c.orphanedInstallers) == ["Orphan.dmg", "Tool.pkg", "Tool.MPKG", "macOS.iso"])
        #expect(c.orphanedOtherFiles == ["README.txt"])
    }
}

struct repocleanSkipOrphansTests {
    /// Foo 1.0 and 2.0 (1.0 is to be deleted, with keep 1), an orphaned installer and an orphaned README
    private func repoWithOrphans() throws -> ScratchRepo {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addFoo("2.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgs/Orphan.dmg", "installer")
        try repo.writeRaw("pkgs/README.txt", "notes")
        return repo
    }

    private func cleaner(_ repo: ScratchRepo, auto: Bool, answers: [String] = []) -> (RepoCleaner, () -> [String]) {
        let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: auto, skipOrphans: true, keep: 1, repoURL: "scratch"))
        var asked = [String]()
        c.ask = { question in
            let index = asked.count
            asked.append(question)
            return index < answers.count ? answers[index] : "n"
        }
        return (c, { asked })
    }

    @Test func autoModeWithSkipOrphansKeepsEveryOrphan() async throws {
        let repo = try repoWithOrphans()
        let (c, asked) = cleaner(repo, auto: true)
        #expect(await c.clean())
        #expect(asked().isEmpty)
        #expect(repo.exists("pkgs/Orphan.dmg") && repo.exists("pkgs/README.txt"))
        // the rest of the cleaning is unaffected
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist") && !repo.exists("pkgs/Foo-1.0.dmg"))
    }

    @Test func interactiveRunWithSkipOrphansNeverAsksAboutThem() async throws {
        let repo = try repoWithOrphans()
        let (c, asked) = cleaner(repo, auto: false, answers: ["y", "y", "y", "y"])
        #expect(await c.clean())
        // only the two questions about the pkginfo items
        #expect(asked().count == 2)
        #expect(!asked().contains { $0.contains("orphan") || $0.contains("other file") })
        #expect(repo.exists("pkgs/Orphan.dmg") && repo.exists("pkgs/README.txt"))
        #expect(!repo.exists("pkgsinfo/Foo-1.0.plist"))
    }

    @Test func nothingIsAskedOrDeletedWhenOnlyOrphansExistAndTheyAreSkipped() async throws {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgs/Orphan.dmg", "installer")
        let (c, asked) = cleaner(repo, auto: false, answers: ["y", "y", "y"])
        #expect(await c.clean())
        #expect(asked().isEmpty)
        #expect(repo.exists("pkgs/Orphan.dmg"))
    }

    @Test func skippedOrphansDontMakeAProblemWithTheRepoMatterWhenThereIsNothingToDelete() async throws {
        // (there are errors, so the run fails, as always; but there's no deletion to refuse)
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgs/Orphan.dmg", "installer")
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        let (c, _) = cleaner(repo, auto: true)
        #expect(await !c.clean())
        #expect(repo.exists("pkgs/Orphan.dmg"))
    }

    @Test func withoutTheOptionOrphansAreStillHandled() async throws {
        let repo = try repoWithOrphans()
        let c = RepoCleaner(repo: repo, options: RepoCleanOptions(auto: true, keep: 1, repoURL: "scratch"))
        #expect(await c.clean())
        #expect(!repo.exists("pkgs/Orphan.dmg"))
        #expect(repo.exists("pkgs/README.txt"))
    }
}
