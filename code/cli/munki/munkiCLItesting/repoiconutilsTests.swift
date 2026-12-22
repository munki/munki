//
//  repoiconutilsTests.swift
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

/// A repo whose list() succeeds or fails as the test says
private final class ListingRepo: Repo {
    var listing: Result<[String], Error> = .success([])
    private(set) var listedKinds = [String]()

    required init(_: String) throws {}

    func list(_ kind: String) async throws -> [String] {
        listedKinds.append(kind)
        return try listing.get()
    }

    /// What get() returns (for catalogs/all)
    var catalog: Result<Data, Error> = .success(Data())
    private(set) var gotIdentifiers = [String]()

    func get(_ identifier: String) async throws -> Data {
        gotIdentifiers.append(identifier)
        return try catalog.get()
    }

    func get(_: String, toFile _: String) async throws {}
    func put(_: String, content _: Data) async throws {}
    func put(_: String, fromFile _: String) async throws {}
    func delete(_: String) async throws {}
    func pathFor(_: String) -> String? {
        return nil
    }
}

private struct NetworkDown: Error, LocalizedError {
    var errorDescription: String? {
        "the network is down"
    }
}

struct existingIconsToKeepTests {
    @Test func theIconsInTheRepoAreKept() async throws {
        let repo = try ListingRepo("")
        repo.listing = .success(["Firefox.png", "Chrome.png", "sub/Other.png"])
        let keep = try await existingIconsToKeep(repo: repo, force: false)
        #expect(keep == ["Firefox.png", "Chrome.png", "sub/Other.png"])
    }

    @Test func theRepoIsAskedAboutIcons() async throws {
        let repo = try ListingRepo("")
        _ = try await existingIconsToKeep(repo: repo, force: false)
        #expect(repo.listedKinds == ["icons"])
    }

    @Test func aRepoWithNoIconsYetKeepsNothingAndIsNotAnError() async throws {
        let repo = try ListingRepo("")
        repo.listing = .success([])
        #expect(try await existingIconsToKeep(repo: repo, force: false).isEmpty)
    }

    @Test func repeatedNamesCountOnce() async throws {
        let repo = try ListingRepo("")
        repo.listing = .success(["A.png", "A.png", "B.png"])
        #expect(try await existingIconsToKeep(repo: repo, force: false) == ["A.png", "B.png"])
    }

    /// This used to be `try? ... ?? []`, which quietly treated a failure as "no icons"
    @Test func aFailureToListTheIconsIsAnErrorAndNotAnEmptyList() async throws {
        let repo = try ListingRepo("")
        repo.listing = .failure(NetworkDown())
        await #expect(throws: MunkiError.self) {
            _ = try await existingIconsToKeep(repo: repo, force: false)
        }
    }

    @Test func theErrorSaysWhatWentWrongAndWhatToDo() async throws {
        let repo = try ListingRepo("")
        repo.listing = .failure(NetworkDown())
        do {
            _ = try await existingIconsToKeep(repo: repo, force: false)
            Issue.record("Expected an error")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("the network is down"))
            #expect(message.contains("--force"))
            #expect(message.contains("no existing icons are replaced"))
        }
    }

    // MARK: - -force

    @Test func forceKeepsNothing() async throws {
        let repo = try ListingRepo("")
        repo.listing = .success(["Firefox.png"])
        #expect(try await existingIconsToKeep(repo: repo, force: true).isEmpty)
    }

    @Test func forceDoesNotEvenAskTheRepo() async throws {
        let repo = try ListingRepo("")
        _ = try await existingIconsToKeep(repo: repo, force: true)
        #expect(repo.listedKinds.isEmpty)
    }

    @Test func forceWorksWhenTheRepoCannotListIcons() async throws {
        let repo = try ListingRepo("")
        repo.listing = .failure(NetworkDown())
        #expect(try await existingIconsToKeep(repo: repo, force: true).isEmpty)
    }
}

// MARK: the icon name clients look for

struct pathExtensionLikePythonTests {
    @Test func ordinaryExtensions() {
        #expect(pathExtensionLikePython("Foo.png") == ".png")
        #expect(pathExtensionLikePython("Foo.tar.gz") == ".gz")
        #expect(pathExtensionLikePython("a/b/Foo.icns") == ".icns")
    }

    @Test func noExtension() {
        #expect(pathExtensionLikePython("Foo") == "")
        #expect(pathExtensionLikePython("") == "")
        #expect(pathExtensionLikePython("dir/") == "")
    }

    @Test func dotsAtTheStartOfTheFileNameDoNotStartAnExtension() {
        #expect(pathExtensionLikePython(".hidden") == "")
        #expect(pathExtensionLikePython(".png") == "")
        #expect(pathExtensionLikePython("..png") == "")
        #expect(pathExtensionLikePython("...") == "")
        #expect(pathExtensionLikePython("dir/.hidden") == "")
        #expect(pathExtensionLikePython(".hidden.png") == ".png")
    }

    @Test func aTrailingDotIsAnExtensionOfJustTheDot() {
        #expect(pathExtensionLikePython("Foo.") == ".")
        #expect(pathExtensionLikePython("Foo..") == ".")
    }

    @Test func onlyTheLastComponentCounts() {
        #expect(pathExtensionLikePython("a.b/Foo") == "")
        #expect(pathExtensionLikePython("a.png/Foo") == "")
        #expect(pathExtensionLikePython(".dir/Foo") == "")
        #expect(pathExtensionLikePython("a.b/Foo.c") == ".c")
    }
}

struct clientIconNameTests {
    /// (name, icon_name or nil) -> the name the client uses. These expected values were produced
    /// by running the client's own Python (os.path.splitext, updatecheck/download.py) on each input.
    static let clientRuleCases: [(name: String, iconName: String?, expected: String)] = [
        ("Firefox", nil, "Firefox.png"),
        ("Firefox", "", "Firefox.png"),
        ("Firefox", "Firefox", "Firefox.png"),
        ("Firefox", "Mozilla.png", "Mozilla.png"),
        ("Firefox", "Mozilla", "Mozilla.png"),
        ("Node.js", nil, "Node.js.png"),
        ("Office 2021.1", nil, "Office 2021.1.png"),
        ("Firefox 120.0", nil, "Firefox 120.0.png"),
        ("Foo.app", nil, "Foo.app.png"),
        ("X", "Foo.icns", "Foo.icns"),
        ("X", "Foo.jpg", "Foo.jpg"),
        ("X", "Foo.jpeg", "Foo.jpeg"),
        ("X", "Foo.gif", "Foo.gif"),
        ("X", "Foo.bmp", "Foo.bmp"),
        ("X", "Foo.psd", "Foo.psd"),
        ("X", "Foo.tga", "Foo.tga"),
        ("X", "Foo.tif", "Foo.tif"),
        ("X", "Foo.tiff", "Foo.tiff"),
        ("X", "Foo.yuv", "Foo.yuv"),
        ("X", "Foo.PNG", "Foo.PNG.png"),
        ("X", "Foo.Png", "Foo.Png.png"),
        ("X", "Foo.JPG", "Foo.JPG.png"),
        ("X", ".hidden", ".hidden.png"),
        ("X", ".png", ".png.png"),
        ("X", "..png", "..png.png"),
        ("X", "...", "....png"),
        ("X", "Foo.", "Foo..png"),
        ("X", "Foo..", "Foo...png"),
        ("X", "a.b.c", "a.b.c.png"),
        ("X", "a.b.png", "a.b.png"),
        ("X", "apps/Foo", "apps/Foo.png"),
        ("X", "a.b/Foo", "a.b/Foo.png"),
        ("X", "a.b/Foo.png", "a.b/Foo.png"),
        ("X", "a.png/Foo", "a.png/Foo.png"),
        ("X", "dir/.hidden", "dir/.hidden.png"),
        ("X", "dir/.png", "dir/.png.png"),
        ("X", ".dir/Foo", ".dir/Foo.png"),
        ("X", "Foo Bar (1).png", "Foo Bar (1).png"),
        ("X", "Ünïcode.png", "Ünïcode.png"),
        ("X", "Ünïcode", "Ünïcode.png"),
    ]

    @Test func matchesTheClientsOwnRuleForEveryCase() {
        for testCase in Self.clientRuleCases {
            var item: PlistDict = ["name": testCase.name]
            if let iconName = testCase.iconName {
                item["icon_name"] = iconName
            }
            #expect(
                clientIconName(for: item) == testCase.expected,
                "name \(testCase.name.debugDescription), icon_name \((testCase.iconName ?? "<none>").debugDescription)"
            )
        }
    }

    /// These are the ones the old check got wrong: it only added ".png" if there was no extension
    @Test func namesWithDotsGetPngAddedLikeTheClientDoes() {
        #expect(clientIconName(for: ["name": "Node.js"]) == "Node.js.png")
        #expect(clientIconName(for: ["name": "Office 2021.1"]) == "Office 2021.1.png")
    }

    @Test func aMissingNameIsUnknown() {
        #expect(clientIconName(for: [:]) == "UNKNOWN.png")
        #expect(clientIconName(for: ["name": ""]) == "UNKNOWN.png")
    }

    @Test func anIconNameThatIsNotAStringIsIgnored() {
        #expect(clientIconName(for: ["name": "Foo", "icon_name": 5]) == "Foo.png")
    }

    @Test func theNameOfAnIconInTheRepoListIsFoundByTheSameRule() async throws {
        // what FileRepo.list("icons") returns for icons/Node.js.png and icons/apps/Foo.png
        let repo = try ListingRepo("")
        repo.listing = .success(["Node.js.png", "apps/Foo.png"])
        let keep = try await existingIconsToKeep(repo: repo, force: false)
        #expect(keep.contains(clientIconName(for: ["name": "Node.js"])))
        #expect(keep.contains(clientIconName(for: ["name": "X", "icon_name": "apps/Foo"])))
        #expect(!keep.contains(clientIconName(for: ["name": "Other"])))
    }
}

// MARK: reading the catalog

struct findItemsToCheckTests {
    private func catalogData(_ items: [PlistDict]) throws -> Data {
        return try PropertyListSerialization.data(fromPropertyList: items, format: .xml, options: 0)
    }

    private func repo(with items: [PlistDict]) throws -> ListingRepo {
        let repo = try ListingRepo("")
        repo.catalog = try .success(catalogData(items))
        return repo
    }

    /// names and versions of what was found, so tests don't depend on the order
    private func summary(_ items: [PlistDict]) -> [String] {
        return items.map { "\($0["name"] as? String ?? "?") \($0["version"] as? String ?? "?")" }.sorted()
    }

    @Test func readsTheCatalogsAllList() async throws {
        let repo = try repo(with: [])
        _ = try await findItemsToCheck(repo)
        #expect(repo.gotIdentifiers == ["catalogs/all"])
    }

    @Test func returnsEachItem() async throws {
        let repo = try repo(with: [["name": "A", "version": "1"], ["name": "B", "version": "2"]])
        #expect(try await summary(findItemsToCheck(repo)) == ["A 1", "B 2"])
    }

    @Test func keepsOnlyTheLatestVersionOfEachItem() async throws {
        let repo = try repo(with: [
            ["name": "A", "version": "1.9"],
            ["name": "A", "version": "1.10"],
            ["name": "A", "version": "1.2"],
            ["name": "B", "version": "3"],
        ])
        #expect(try await summary(findItemsToCheck(repo)) == ["A 1.10", "B 3"])
    }

    @Test func theOrderInTheCatalogDoesNotMatterForWhichVersionIsKept() async throws {
        let forward = try repo(with: [["name": "A", "version": "1.0"], ["name": "A", "version": "2.0"]])
        let backward = try repo(with: [["name": "A", "version": "2.0"], ["name": "A", "version": "1.0"]])
        #expect(try await summary(findItemsToCheck(forward)) == ["A 2.0"])
        #expect(try await summary(findItemsToCheck(backward)) == ["A 2.0"])
    }

    @Test func canBeLimitedToTheNamedItems() async throws {
        let repo = try repo(with: [
            ["name": "A", "version": "1"], ["name": "B", "version": "1"], ["name": "C", "version": "1"],
        ])
        #expect(try await summary(findItemsToCheck(repo, items: ["A", "C"])) == ["A 1", "C 1"])
    }

    @Test func namesThatAreNotInTheCatalogFindNothingAndAreNotAnError() async throws {
        let repo = try repo(with: [["name": "A", "version": "1"]])
        #expect(try await findItemsToCheck(repo, items: ["Missing"]).isEmpty)
    }

    @Test func anEmptyCatalogIsNotAnError() async throws {
        let repo = try repo(with: [])
        #expect(try await findItemsToCheck(repo).isEmpty)
    }

    @Test func itemsWithNoNameAreGroupedTogether() async throws {
        let repo = try repo(with: [["version": "1"], ["version": "2"]])
        #expect(try await findItemsToCheck(repo).count == 1)
    }

    // MARK: a catalog we can't use is an error, not an empty list

    @Test func aCatalogThatCannotBeFetchedIsAnError() async throws {
        let repo = try ListingRepo("")
        repo.catalog = .failure(NetworkDown())
        await #expect(throws: MunkiError.self) {
            _ = try await findItemsToCheck(repo)
        }
    }

    @Test func theErrorSaysWhatFailedAndWhy() async throws {
        let repo = try ListingRepo("")
        repo.catalog = .failure(NetworkDown())
        do {
            _ = try await findItemsToCheck(repo)
            Issue.record("Expected an error")
        } catch {
            #expect(error.localizedDescription.contains("catalog"))
            #expect(error.localizedDescription.contains("the network is down"))
        }
    }

    @Test func dataThatIsNotAPlistIsAnError() async throws {
        let repo = try ListingRepo("")
        repo.catalog = .success(Data("this is not a plist".utf8))
        await #expect(throws: MunkiError.self) {
            _ = try await findItemsToCheck(repo)
        }
    }

    @Test func emptyDataIsAnError() async throws {
        let repo = try ListingRepo("")
        repo.catalog = .success(Data())
        await #expect(throws: MunkiError.self) {
            _ = try await findItemsToCheck(repo)
        }
    }

    @Test func aPlistThatIsNotAListIsAnErrorAndNotAnEmptyList() async throws {
        let repo = try ListingRepo("")
        repo.catalog = try .success(PropertyListSerialization.data(fromPropertyList: ["name": "A"], format: .xml, options: 0))
        do {
            _ = try await findItemsToCheck(repo)
            Issue.record("Expected an error")
        } catch {
            #expect(error.localizedDescription.contains("not a list of items"))
        }
    }

    @Test func aListThatIsNotOfItemsIsAnError() async throws {
        let repo = try ListingRepo("")
        repo.catalog = try .success(PropertyListSerialization.data(fromPropertyList: ["A", "B"], format: .xml, options: 0))
        await #expect(throws: MunkiError.self) {
            _ = try await findItemsToCheck(repo)
        }
    }
}
