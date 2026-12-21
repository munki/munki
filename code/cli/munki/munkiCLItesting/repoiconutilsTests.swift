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

    func get(_: String) async throws -> Data { return Data() }
    func get(_: String, toFile _: String) async throws {}
    func put(_: String, content _: Data) async throws {}
    func put(_: String, fromFile _: String) async throws {}
    func delete(_: String) async throws {}
    func pathFor(_: String) -> String? { return nil }
}

private struct NetworkDown: Error, LocalizedError {
    var errorDescription: String? { "the network is down" }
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

    // This used to be `try? ... ?? []`, which quietly treated a failure as "no icons"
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

    // MARK: --force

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
