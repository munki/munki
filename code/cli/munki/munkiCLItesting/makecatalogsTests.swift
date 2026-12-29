//
//  makecatalogsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/22/26.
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

/// A repo in a temporary directory, which can be told to fail writing particular identifiers
final class ScratchRepo: Repo {
    let root: String
    var failPuts = Set<String>()
    var failListing = Set<String>()
    /// kinds whose listing fails with an error that isn't a MunkiError
    var failListingOther = Set<String>()
    var failDeletes = Set<String>()

    required init(_: String) throws {
        root = ""
    }

    init() throws {
        root = NSTemporaryDirectory() + "makecatalogs-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        for kind in ["pkgsinfo", "pkgs", "catalogs", "icons", "manifests"] {
            try FileManager.default.createDirectory(atPath: root + "/" + kind, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    func list(_ kind: String) async throws -> [String] {
        if failListing.contains(kind) {
            throw MunkiError("could not list \(kind)")
        }
        if failListingOther.contains(kind) {
            throw NSError(domain: "ScratchRepo", code: 7, userInfo: [NSLocalizedDescriptionKey: "plugin trouble with \(kind)"])
        }
        return listFilesRecursively(root + "/" + kind)
    }

    func get(_ identifier: String) async throws -> Data {
        guard let data = FileManager.default.contents(atPath: root + "/" + identifier) else {
            throw MunkiError("could not read \(identifier)")
        }
        return data
    }

    func get(_ identifier: String, toFile local_file_path: String) async throws {
        try await get(identifier).write(to: URL(fileURLWithPath: local_file_path))
    }

    func put(_ identifier: String, content: Data) async throws {
        if failPuts.contains(identifier) {
            throw MunkiError("could not write \(identifier)")
        }
        try content.write(to: URL(fileURLWithPath: root + "/" + identifier), options: .atomic)
    }

    func put(_ identifier: String, fromFile local_file_path: String) async throws {
        try await put(identifier, content: Data(contentsOf: URL(fileURLWithPath: local_file_path)))
    }

    func delete(_ identifier: String) async throws {
        if failDeletes.contains(identifier) {
            throw MunkiError("could not delete \(identifier)")
        }
        try FileManager.default.removeItem(atPath: root + "/" + identifier)
    }

    func pathFor(_ identifier: String) -> String? {
        return root + "/" + identifier
    }

    func addPkginfo(_ name: String, catalogs: [String], installerItem: String? = nil, installerHash: String? = nil) throws {
        var pkginfo: PlistDict = ["name": name, "version": "1.0", "catalogs": catalogs, "installer_type": "nopkg"]
        if let installerItem {
            pkginfo["installer_type"] = nil
            pkginfo["installer_item_location"] = installerItem
            pkginfo["installer_item_hash"] = installerHash
        }
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: root + "/pkgsinfo/" + name + ".plist"))
    }

    func addCatalogFile(_ name: String) throws {
        try Data("old".utf8).write(to: URL(fileURLWithPath: root + "/catalogs/" + name))
    }

    func catalogFiles() -> [String] {
        return listFilesRecursively(root + "/catalogs").sorted()
    }
}

struct makecatalogsTests {
    @Test func writesCatalogsAndRemovesStaleOnes() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"])
        try repo.addCatalogFile("retired")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(repo.catalogFiles() == ["all", "production"])
    }

    @Test func staleCatalogsAreDeletedAfterTheNewOnesAreWritten() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"])
        try repo.addCatalogFile("retired")
        // record what the repo looks like at the moment "retired" is deleted
        final class Recorder: @unchecked Sendable { var filesAtDelete = [String]() }
        let recorder = Recorder()
        let watching = WatchingRepo(repo) { recorder.filesAtDelete = repo.catalogFiles() }
        var maker = try await CatalogsMaker(repo: watching, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(recorder.filesAtDelete.contains("production"))
        #expect(recorder.filesAtDelete.contains("all"))
    }

    @Test func failingToWriteACatalogKeepsTheOldCatalogs() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"])
        try repo.addCatalogFile("retired")
        try repo.addCatalogFile("production")
        repo.failPuts = ["catalogs/production"]
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(!maker.errors.isEmpty)
        // nothing was deleted, and the old production catalog is as it was
        #expect(repo.catalogFiles() == ["all", "production", "retired"])
        #expect(try String(contentsOfFile: repo.root + "/catalogs/production", encoding: .utf8) == "old")
    }

    @Test func aCatalogThatDiffersOnlyByCaseIsNotDeletedAfterItIsRewritten() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["Production"])
        try repo.addCatalogFile("production")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        // however the filesystem treats the two names, there is a Production catalog with the item
        let files = repo.catalogFiles()
        let match = files.first { $0.lowercased() == "production" }
        #expect(match != nil)
        if let match {
            let data = try await repo.get("catalogs/" + match)
            let items = try readPlist(fromData: data) as? [PlistDict]
            #expect(items?.count == 1)
        }
    }
}

struct makecatalogsEmptyListingTests {
    @Test func noPkgsinfoWithExistingCatalogsChangesNothing() async throws {
        let repo = try ScratchRepo()
        try repo.addCatalogFile("production")
        try repo.addCatalogFile("all")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.errors.count == 1)
        #expect(repo.catalogFiles() == ["all", "production"])
        #expect(try String(contentsOfFile: repo.root + "/catalogs/production", encoding: .utf8) == "old")
    }

    @Test func noPkgsinfoWithForceBuildsAnEmptyCatalog() async throws {
        let repo = try ScratchRepo()
        try repo.addCatalogFile("production")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true, force: true))
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(repo.catalogFiles() == ["all"])
    }

    @Test func noPkgsinfoAndNoCatalogsIsFine() async throws {
        let repo = try ScratchRepo()
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(repo.catalogFiles() == ["all"])
    }

    @Test func noPkgsWhenPkgsinfoNeedThemChangesNothing() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"], installerItem: "Foo.pkg")
        try repo.addCatalogFile("production")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions())
        await maker.makecatalogs()
        #expect(maker.errors.count == 1)
        #expect(repo.catalogFiles() == ["production"])
    }

    @Test func noPkgsWithSkipPkgCheckOrForceBuildsCatalogs() async throws {
        for options in [MakeCatalogOptions(skipPkgCheck: true), MakeCatalogOptions(force: true)] {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Foo", catalogs: ["production"], installerItem: "Foo.pkg")
            var maker = try await CatalogsMaker(repo: repo, options: options)
            await maker.makecatalogs()
            #expect(maker.errors.isEmpty)
            #expect(repo.catalogFiles() == ["all", "production"])
        }
    }

    @Test func aMissingPkgWhenOthersExistIsStillJustAWarning() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"], installerItem: "Foo.pkg")
        try repo.addPkginfo("Bar", catalogs: ["production"], installerItem: "Bar.pkg")
        try Data("x".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/Bar.pkg"))
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions())
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(maker.warnings.contains { $0.contains("missing installer item: Foo.pkg") })
        #expect(repo.catalogFiles() == ["all", "production"])
    }
}

/// Makes the file unreadable, and returns false if that makes no difference (as it doesn't to root)
private func makeUnreadable(_ path: String) -> Bool {
    chmod(path, 0)
    return FileManager.default.contents(atPath: path) == nil
}

struct fileHashTests {
    @Test func hashOfAFile() throws {
        let path = NSTemporaryDirectory() + "hash-" + UUID().uuidString
        try Data("abc".utf8).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(sha256hash(file: path) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aFileThatCantBeOpenedHasNoHash() {
        #expect(sha256hash(file: NSTemporaryDirectory() + "no-such-file-" + UUID().uuidString) == nil)
    }
}

struct makecatalogsHashTests {
    @Test func anUnreadableIconIsLeftOutOfTheHashesWithAWarning() async throws {
        let repo = try ScratchRepo()
        try Data("good".utf8).write(to: URL(fileURLWithPath: repo.root + "/icons/Good.png"))
        let badPath = repo.root + "/icons/Bad.png"
        try Data("bad".utf8).write(to: URL(fileURLWithPath: badPath))
        guard makeUnreadable(badPath) else { return } // (running as root)
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        let hashes = try await readPlist(fromData: repo.get("icons/_icon_hashes.plist")) as? [String: String]
        #expect(hashes == ["Good.png": sha256hash(data: Data("good".utf8))])
        #expect(maker.errors.isEmpty)
        #expect(maker.warnings.contains { $0.contains("icons/Bad.png") })
    }

    @Test func anUnreadableInstallerIsNotReportedAsAHashMismatch() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production"], installerItem: "Foo.pkg", installerHash: "abc")
        let pkgPath = repo.root + "/pkgs/Foo.pkg"
        try Data("pkg".utf8).write(to: URL(fileURLWithPath: pkgPath))
        guard makeUnreadable(pkgPath) else { return } // (running as root)
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(checkHashes: true))
        await maker.makecatalogs()
        #expect(maker.warnings.contains { $0.contains("error reading Foo.pkg to verify hash") })
        #expect(!maker.warnings.contains { $0.contains("does not match") })
        #expect(!maker.warnings.contains { $0.contains("N/A") })
    }
}

struct makecatalogsIconHashTests {
    private let hashesPath = "/icons/_icon_hashes.plist"

    private func writeHashes(_ repo: ScratchRepo, _ hashes: [String: String]) throws {
        try plistToData(hashes).write(to: URL(fileURLWithPath: repo.root + hashesPath))
    }

    private func readHashes(_ repo: ScratchRepo) throws -> [String: String]? {
        guard let data = FileManager.default.contents(atPath: repo.root + hashesPath) else { return nil }
        return try readPlist(fromData: data) as? [String: String]
    }

    private func build(_ repo: ScratchRepo) async throws -> CatalogsMaker {
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        return maker
    }

    @Test func iconsAreHashedAndTheHashesFileIsNotHashed() async throws {
        let repo = try ScratchRepo()
        try Data("one".utf8).write(to: URL(fileURLWithPath: repo.root + "/icons/One.png"))
        try writeHashes(repo, ["Gone.png": "stale", "One.png": "stale"])
        let maker = try await build(repo)
        #expect(maker.errors.isEmpty)
        #expect(try readHashes(repo) == ["One.png": sha256hash(data: Data("one".utf8))])
    }

    @Test func outOfDateHashesAreDeletedWhenThereAreNoIcons() async throws {
        let repo = try ScratchRepo()
        try writeHashes(repo, ["Gone.png": "stale"])
        let maker = try await build(repo)
        #expect(maker.errors.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repo.root + hashesPath))
    }

    @Test func nothingIsCreatedWhenThereAreNoIconsAndNoHashes() async throws {
        let repo = try ScratchRepo()
        // (an item, so the second build isn't stopped for having no pkgsinfo items but some catalogs)
        try repo.addPkginfo("Foo", catalogs: ["production"])
        let maker = try await build(repo)
        #expect(maker.errors.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repo.root + hashesPath))
        // and with no icons directory at all, there still isn't one afterward
        try FileManager.default.removeItem(atPath: repo.root + "/icons")
        let maker2 = try await build(repo)
        #expect(maker2.errors.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repo.root + "/icons"))
    }

    @Test func aListingFailureLeavesTheHashesAloneAndIsAnError() async throws {
        let repo = try ScratchRepo()
        try writeHashes(repo, ["Keep.png": "abc"])
        repo.failListing = ["icons"]
        let maker = try await build(repo)
        #expect(maker.errors.contains { $0.contains("Could not get the list of icons") })
        #expect(try readHashes(repo) == ["Keep.png": "abc"])
    }

    @Test func failingToDeleteOutOfDateHashesIsAnError() async throws {
        let repo = try ScratchRepo()
        try writeHashes(repo, ["Gone.png": "stale"])
        repo.failDeletes = ["icons/_icon_hashes.plist"]
        let maker = try await build(repo)
        #expect(maker.errors.contains { $0.contains("Could not delete out-of-date icons/_icon_hashes.plist") })
    }

    @Test func iconsThatCantBeReadReplaceOutOfDateHashesWithEmptyOnes() async throws {
        let repo = try ScratchRepo()
        let iconPath = repo.root + "/icons/Locked.png"
        try Data("x".utf8).write(to: URL(fileURLWithPath: iconPath))
        try writeHashes(repo, ["Locked.png": "stale", "Gone.png": "stale"])
        guard makeUnreadable(iconPath) else { return } // (running as root)
        let maker = try await build(repo)
        #expect(maker.errors.isEmpty)
        #expect(maker.warnings.contains { $0.contains("icons/Locked.png") })
        #expect(try readHashes(repo) == [:])
    }
}

struct makecatalogsListingErrorTests {
    private func listingError(_ repo: ScratchRepo) async -> MakeCatalogsError? {
        do {
            _ = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions())
            return nil
        } catch {
            return error as? MakeCatalogsError
        }
    }

    @Test func aMunkiErrorFromListingIsReportedWithItsCause() async throws {
        for kind in ["pkgsinfo", "pkgs"] {
            let repo = try ScratchRepo()
            repo.failListing = [kind]
            let error = await listingError(repo)
            #expect(error?.localizedDescription == "Could not list \(kind): could not list \(kind)")
        }
    }

    @Test func anyOtherErrorFromListingIsReportedWithItsCause() async throws {
        for kind in ["pkgsinfo", "pkgs"] {
            let repo = try ScratchRepo()
            repo.failListingOther = [kind]
            let error = await listingError(repo)
            #expect(error != nil, "\(kind)")
            #expect(error?.localizedDescription == "Could not list \(kind): plugin trouble with \(kind)")
        }
    }

    @Test func aFailedListingStopsBeforeAnythingIsChanged() async throws {
        let repo = try ScratchRepo()
        try repo.addCatalogFile("production")
        repo.failListing = ["pkgs"]
        #expect(await listingError(repo) != nil)
        #expect(repo.catalogFiles() == ["production"])
    }

    @Test func theErrorsMessageDoesNotMentionPkginfoFilesForThePkgsListing() async throws {
        let repo = try ScratchRepo()
        repo.failListing = ["pkgs"]
        let message = await listingError(repo)?.localizedDescription ?? ""
        #expect(!message.lowercased().contains("pkginfo"))
    }
}

struct makecatalogsCaseDifferenceTests {
    private func repoWithPkg(pkginfoLocation: String, hash: String) throws -> ScratchRepo {
        let repo = try ScratchRepo()
        try Data("pkg".utf8).write(to: URL(fileURLWithPath: repo.root + "/pkgs/Foo.pkg"))
        try repo.addPkginfo("Foo", catalogs: ["production"], installerItem: pkginfoLocation, installerHash: hash)
        return repo
    }

    @Test func aWrongHashIsFoundEvenWhenTheInstallerNameDiffersInCase() async throws {
        let repo = try repoWithPkg(pkginfoLocation: "foo.pkg", hash: "0000")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(checkHashes: true))
        await maker.makecatalogs()
        #expect(maker.warnings.contains { $0.contains("different case: Foo.pkg") })
        #expect(maker.warnings.contains { $0.contains("does not match actual file hash") })
        // the item is left out, as it would be for any hash mismatch
        let items = try await readPlist(fromData: repo.get("catalogs/all")) as? [PlistDict]
        #expect(items?.isEmpty == true)
    }

    @Test func aRightHashPassesWhenTheInstallerNameDiffersInCase() async throws {
        let repo = try repoWithPkg(pkginfoLocation: "foo.pkg", hash: sha256hash(data: Data("pkg".utf8)))
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(checkHashes: true))
        await maker.makecatalogs()
        #expect(maker.warnings.contains { $0.contains("different case: Foo.pkg") })
        #expect(!maker.warnings.contains { $0.contains("does not match") })
        let items = try await readPlist(fromData: repo.get("catalogs/all")) as? [PlistDict]
        #expect(items?.count == 1)
    }

    @Test func theHashOfAnExactNameStillWorks() async throws {
        let repo = try repoWithPkg(pkginfoLocation: "Foo.pkg", hash: "0000")
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(checkHashes: true))
        await maker.makecatalogs()
        #expect(maker.warnings.contains { $0.contains("does not match actual file hash") })
    }
}

/// Passes everything on to another repo, and calls `onDelete` just before each delete
private final class WatchingRepo: Repo {
    let wrapped: ScratchRepo
    let onDelete: () -> Void

    required init(_: String) throws {
        fatalError("not used")
    }

    init(_ wrapped: ScratchRepo, onDelete: @escaping () -> Void) {
        self.wrapped = wrapped
        self.onDelete = onDelete
    }

    func list(_ kind: String) async throws -> [String] {
        try await wrapped.list(kind)
    }

    func get(_ identifier: String) async throws -> Data {
        try await wrapped.get(identifier)
    }

    func get(_ identifier: String, toFile path: String) async throws {
        try await wrapped.get(identifier, toFile: path)
    }

    func put(_ identifier: String, content: Data) async throws {
        try await wrapped.put(identifier, content: content)
    }

    func put(_ identifier: String, fromFile path: String) async throws {
        try await wrapped.put(identifier, fromFile: path)
    }

    func delete(_ identifier: String) async throws {
        onDelete()
        try await wrapped.delete(identifier)
    }

    func pathFor(_ identifier: String) -> String? {
        wrapped.pathFor(identifier)
    }
}

struct catalogNameTests {
    @Test func ordinaryNamesAreValid() {
        for name in ["production", "testing", "Dev Team", "prod-2", "caf\u{E9}", "a.b", "all"] {
            #expect(isValidCatalogName(name), "\(name)")
        }
    }

    @Test func namesThatCantBeAFileNameInTheCatalogsDirectoryAreNot() {
        for name in ["", " ", "\t\n", "a/b", "/", "../x", "..", ".", ".hidden", "a\u{0}b", "a\nb", "a\u{1B}[0m", "x\u{7F}"] {
            #expect(!isValidCatalogName(name), "\(name.debugDescription)")
        }
    }

    @Test func allIsRecognizedInAnyCase() {
        #expect(isAllCatalogName("all"))
        #expect(isAllCatalogName("All"))
        #expect(isAllCatalogName("ALL"))
        #expect(!isAllCatalogName("allx"))
        #expect(!isAllCatalogName("small"))
    }

    @Test func anIllegalCatalogNameIsWarnedAboutAndNotUsed() async throws {
        // (a unique name, so a file left behind by an earlier run can't be mistaken for one made by this)
        let escapeName = "escape-" + UUID().uuidString
        for badName in ["a/b", "../../" + escapeName, "", ".hidden"] {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Good", catalogs: ["production"])
            try repo.addPkginfo("Mixed", catalogs: ["production", badName])
            var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
            await maker.makecatalogs()
            #expect(maker.errors.isEmpty, "\(badName.debugDescription)")
            let warnings = maker.warnings.filter { $0.contains("illegal catalog name") }
            #expect(warnings.count == 1)
            #expect(warnings.first?.contains("pkgsinfo/Mixed.plist") == true)
            // the item is still in its legal catalog and in "all"; no catalog was made for the bad name
            #expect(repo.catalogFiles() == ["all", "production"])
            for catalogName in ["all", "production"] {
                let items = try await readPlist(fromData: repo.get("catalogs/" + catalogName)) as? [PlistDict]
                #expect(items?.compactMap { $0["name"] as? String }.sorted() == ["Good", "Mixed"])
            }
            #expect(!FileManager.default.fileExists(atPath: repo.root + "/" + escapeName))
            #expect(!FileManager.default.fileExists(atPath: repo.root + "/../" + escapeName))
            #expect(!FileManager.default.fileExists(atPath: repo.root + "/../../" + escapeName))
        }
    }

    @Test func aNameThatIsIllegalTwiceIsWarnedAboutOnce() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production", "a/b", "a/b"])
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.warnings.filter { $0.contains("illegal catalog name") }.count == 1)
    }

    @Test func aPkginfoWithNoLegalCatalogNamesIsInNoCatalog() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Good", catalogs: ["production"])
        try repo.addPkginfo("Bad", catalogs: ["a/b", ".x"])
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(maker.warnings.contains { $0.contains("pkgsinfo/Bad.plist has no legal catalog names") })
        #expect(repo.catalogFiles() == ["all", "production"])
        for catalogName in ["all", "production"] {
            let items = try await readPlist(fromData: repo.get("catalogs/" + catalogName)) as? [PlistDict]
            #expect(items?.compactMap { $0["name"] as? String } == ["Good"])
        }
    }

    @Test func aPkginfoInAllAndAnIllegalNameStaysInAll() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["all", "a/b"])
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        #expect(repo.catalogFiles() == ["all"])
        let items = try await readPlist(fromData: repo.get("catalogs/all")) as? [PlistDict]
        #expect(items?.count == 1)
    }

    @Test func aCatalogNamedAllIsIgnored() async throws {
        for allName in ["all", "All", "ALL"] {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Foo", catalogs: [allName, "production"])
            try repo.addPkginfo("Bar", catalogs: [allName])
            var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
            await maker.makecatalogs()
            #expect(maker.errors.isEmpty)
            #expect(repo.catalogFiles() == ["all", "production"])
            let allItems = try await readPlist(fromData: repo.get("catalogs/all")) as? [PlistDict]
            // each item once
            #expect(allItems?.compactMap { $0["name"] as? String }.sorted() == ["Bar", "Foo"])
        }
    }

    @Test func aCatalogListedTwiceHasTheItemOnce() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Foo", catalogs: ["production", "production"])
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        let items = try await readPlist(fromData: repo.get("catalogs/production")) as? [PlistDict]
        #expect(items?.count == 1)
    }
}

struct malformedPkginfoTests {
    private func writeRaw(_ repo: ScratchRepo, _ name: String, _ plist: Any) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/" + name + ".plist"))
    }

    private func build(_ repo: ScratchRepo) async throws -> CatalogsMaker {
        var maker = try await CatalogsMaker(repo: repo, options: MakeCatalogOptions(skipPkgCheck: true))
        await maker.makecatalogs()
        return maker
    }

    private func namesInCatalog(_ repo: ScratchRepo, _ catalog: String) async throws -> [String] {
        let items = try await readPlist(fromData: repo.get("catalogs/" + catalog)) as? [PlistDict]
        return (items ?? []).compactMap { $0["name"] as? String }.sorted()
    }

    @Test func aPkginfoThatIsNotADictionaryIsAnErrorAndOthersAreStillProcessed() async throws {
        let cases: [(Any, String)] = [(["a", "b"], "an array"), ("text", "a string"), (42, "a number"), (true, "a boolean")]
        for (value, description) in cases {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Good", catalogs: ["production"])
            try writeRaw(repo, "Bad", value)
            let maker = try await build(repo)
            #expect(maker.errors.count == 1, "\(description)")
            #expect(maker.errors.first?.contains("pkgsinfo/Bad.plist is \(description), not a dictionary") == true)
            #expect(!maker.warnings.contains { $0.contains("missing name") })
            #expect(try await namesInCatalog(repo, "all") == ["Good"])
            #expect(try await namesInCatalog(repo, "production") == ["Good"])
        }
    }

    @Test func aMissingNameIsAnErrorAndOthersAreStillProcessed() async throws {
        let repo = try ScratchRepo()
        try repo.addPkginfo("Good", catalogs: ["production"])
        try writeRaw(repo, "NoName", ["version": "1.0", "catalogs": ["production"]])
        let maker = try await build(repo)
        #expect(maker.errors.count == 1)
        #expect(maker.errors.first?.contains("pkgsinfo/NoName.plist is missing the name key") == true)
        #expect(try await namesInCatalog(repo, "all") == ["Good"])
    }

    @Test func aNameThatIsNotAStringOrIsEmptyIsAnErrorAndOthersAreStillProcessed() async throws {
        let badNames: [(Any, String)] = [(5, "a number"), (["x"], "an array"), ([String: String](), "a dictionary"), ("", "an empty name"), ("  \n", "an empty name")]
        for (badName, description) in badNames {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Good", catalogs: ["production"])
            try writeRaw(repo, "BadName", ["name": badName, "catalogs": ["production"]])
            let maker = try await build(repo)
            #expect(maker.errors.count == 1, "\(description)")
            #expect(maker.errors.first?.contains("pkgsinfo/BadName.plist has") == true)
            #expect(maker.errors.first?.contains(description) == true)
            #expect(try await namesInCatalog(repo, "all") == ["Good"])
        }
    }

    @Test func malformedCatalogsAreTreatedAsHavingNoLegalCatalogNames() async throws {
        let badCatalogs: [(Any, String)] = [("production", "a string"), ([1, 2], "an array"), (["production", 3], "an array"), (7, "a number"), ([String: String](), "a dictionary")]
        for (value, description) in badCatalogs {
            let repo = try ScratchRepo()
            try repo.addPkginfo("Good", catalogs: ["production"])
            try writeRaw(repo, "BadCatalogs", ["name": "BadCatalogs", "catalogs": value])
            let maker = try await build(repo)
            #expect(maker.errors.isEmpty, "\(description)")
            #expect(maker.warnings.contains { $0.contains("pkgsinfo/BadCatalogs.plist has catalogs that are \(description), not an array of strings, so it is not in any catalog") })
            #expect(try await namesInCatalog(repo, "all") == ["Good"])
            #expect(repo.catalogFiles() == ["all", "production"])
        }
    }

    @Test func noCatalogsKeyIsStillJustAWarningAndStaysInAll() async throws {
        let repo = try ScratchRepo()
        try writeRaw(repo, "NoCatalogs", ["name": "NoCatalogs"])
        let maker = try await build(repo)
        #expect(maker.errors.isEmpty)
        #expect(maker.warnings.contains { $0.contains("has no catalogs array") })
        #expect(try await namesInCatalog(repo, "all") == ["NoCatalogs"])
    }
}

struct makecatalogsScriptTests {
    private let scriptKeys = [
        "installcheck_script", "uninstallcheck_script", "preinstall_script", "postinstall_script", "preuninstall_script",
        "postuninstall_script", "uninstall_script", "version_script", "blocking_applications_quit_script",
    ]

    /// Runs makecatalogs on a repo with one item, and checks that the item is in the catalog
    private func warnings(for extraKeys: PlistDict, options: MakeCatalogOptions = MakeCatalogOptions()) async throws -> [String] {
        let repo = try ScratchRepo()
        var pkginfo: PlistDict = ["name": "Foo", "version": "1.0", "catalogs": ["production"], "installer_type": "nopkg"]
        pkginfo.merge(extraKeys) { _, new in new }
        try plistToData(pkginfo).write(to: URL(fileURLWithPath: repo.root + "/pkgsinfo/Foo.plist"))
        var maker = try await CatalogsMaker(repo: repo, options: options)
        await maker.makecatalogs()
        #expect(maker.errors.isEmpty)
        #expect(maker.catalogs["production"]?.count == 1)
        return maker.warnings
    }

    @Test func aScriptWithoutAShebangIsAWarningForEveryScriptKey() async throws {
        for key in scriptKeys {
            let warnings = try await warnings(for: [key: "echo hi\n"])
            #expect(warnings == ["WARNING: pkgsinfo/Foo.plist has an invalid \(key): it does not start with #!, so it will not run."])
        }
    }

    @Test func aShebangThatIsNotAtTheVeryStartIsAWarning() async throws {
        for script in ["", "\n#!/bin/sh\n", " #!/bin/sh\n", "#/bin/sh\n"] {
            let warnings = try await warnings(for: ["preinstall_script": script])
            #expect(warnings.count == 1, "\(script.debugDescription)")
            #expect(warnings.first?.contains("does not start with #!") == true)
        }
    }

    @Test func aWindowsLineEndingAfterTheShebangIsAWarning() async throws {
        let warnings = try await warnings(for: ["preinstall_script": "#!/bin/sh\r\necho hi\r\n"])
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("invalid preinstall_script: its #! line has a Windows line ending") == true)
    }

    @Test func aWindowsLineEndingAfterAnInterpreterArgumentIsAWarning() async throws {
        let warnings = try await warnings(for: ["preinstall_script": "#!/usr/bin/env python3\r\nprint('hi')\r\n"])
        #expect(warnings == ["WARNING: pkgsinfo/Foo.plist has an invalid preinstall_script: its #! line has a Windows line ending, so it might not run."])
    }

    @Test func scriptsAreCheckedWhenPkgsAreNot() async throws {
        let warnings = try await warnings(for: ["preinstall_script": "echo hi\n"], options: MakeCatalogOptions(skipPkgCheck: true))
        #expect(warnings.count == 1)
    }

    @Test func goodScriptsAreNotWarnedAbout() async throws {
        // any interpreter is fine, and a carriage return later in the script doesn't stop it from starting
        for script in ["#!/bin/sh\nexit 0\n", "#!/usr/bin/env python3\n", "#! /bin/zsh -f\n", "#!/opt/custom/python", "#!/bin/sh\nprintf 'a\r\n'\n"] {
            let warnings = try await warnings(for: Dictionary(uniqueKeysWithValues: scriptKeys.map { ($0, script) }))
            #expect(warnings.isEmpty, "\(script.debugDescription)")
        }
        #expect(try await warnings(for: [:]).isEmpty)
    }
}
