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

    @Test func errorsWithNothingToDeleteAreNotARefusal() async throws {
        let repo = try ScratchRepo()
        try repo.addFoo("1.0")
        try repo.addManifest("site_default", items: ["Foo"])
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        let result = await cleaner(repo).clean()
        #expect(result)
    }

    @Test func refusingMeansNothingIsDeletedEvenWhenOrphansExist() async throws {
        let repo = try repoWithThreeVersions()
        try Data("x".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/Orphan.dmg"))
        try repo.writeRaw("pkgsinfo/Broken.plist", "this is not a plist")
        #expect(await !cleaner(repo).clean())
        #expect(repo.exists("pkgs/Orphan.dmg"))
    }
}
