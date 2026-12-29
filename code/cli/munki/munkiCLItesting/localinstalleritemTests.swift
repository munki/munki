//
//  localinstalleritemTests.swift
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

/// A repo whose behavior the tests control
private final class FakeRepo: Repo {
    /// What pathFor returns; nil means the repo isn't on the filesystem, so items must be downloaded
    var filesystemPath: String?
    /// What get(_:toFile:) does
    var download: (_ identifier: String, _ path: String) throws -> Void = { _, path in
        try Data("installer contents".utf8).write(to: URL(fileURLWithPath: path))
    }

    private(set) var pathRequests = [String]()
    private(set) var downloads = [(identifier: String, path: String)]()

    required init(_: String) throws {}

    func list(_: String) async throws -> [String] {
        return []
    }

    func get(_: String) async throws -> Data {
        return Data()
    }

    func put(_: String, content _: Data) async throws {}
    func put(_: String, fromFile _: String) async throws {}
    func delete(_: String) async throws {}

    func get(_ identifier: String, toFile path: String) async throws {
        downloads.append((identifier, path))
        try download(identifier, path)
    }

    func pathFor(_ identifier: String) -> String? {
        pathRequests.append(identifier)
        return filesystemPath
    }
}

private struct DownloadFailure: Error {}

/// A file that belongs to a pretend filesystem repo, which must never be deleted
private func makeRepoFile(named name: String = UUID().uuidString) throws -> String {
    let directory = NSTemporaryDirectory() + "localInstallerItemTests-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let path = directory + "/" + name
    try "the repo's own installer".write(toFile: path, atomically: true, encoding: .utf8)
    return path
}

struct getLocalInstallerItemTests {
    let pkginfo: PlistDict = ["name": "Demo", "installer_item_location": "Demo-1.0.dmg"]

    @Test func aRepoOnTheFilesystemGivesItsOwnFile() async throws {
        let repoFile = try makeRepoFile()
        defer { try? FileManager.default.removeItem(atPath: (repoFile as NSString).deletingLastPathComponent) }
        let repo = try FakeRepo("")
        repo.filesystemPath = repoFile
        let item = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        #expect(item?.path == repoFile)
        #expect(item?.isDownload == false)
        #expect(repo.downloads.isEmpty)
        #expect(repo.pathRequests == ["pkgs/Demo-1.0.dmg"])
    }

    @Test func aRepoNotOnTheFilesystemIsDownloadedFrom() async throws {
        let repo = try FakeRepo("")
        let item = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        defer { item?.removeIfDownloaded() }
        let downloaded = try #require(item)
        #expect(downloaded.isDownload)
        #expect(repo.downloads.count == 1)
        #expect(repo.downloads[0].identifier == "pkgs/Demo-1.0.dmg")
        #expect(repo.downloads[0].path == downloaded.path)
        #expect(try String(contentsOfFile: downloaded.path, encoding: .utf8) == "installer contents")
    }

    @Test func theDownloadIsInOurTemporaryDirectory() async throws {
        let repo = try FakeRepo("")
        let item = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        defer { item?.removeIfDownloaded() }
        let tempDirectory = try #require(TempDir.shared.path)
        #expect(try pathResolvesInside(#require(item).path, directory: tempDirectory))
    }

    @Test func aMissingInstallerItemLocationGivesNothing() async throws {
        let repo = try FakeRepo("")
        #expect(await getLocalInstallerItem(repo: repo, pkginfo: ["name": "Demo"]) == nil)
        #expect(repo.pathRequests.isEmpty)
        #expect(repo.downloads.isEmpty)
    }

    @Test func aFailedDownloadGivesNothingAndLeavesNoPartialFile() async throws {
        let repo = try FakeRepo("")
        repo.download = { _, path in
            // part of a (large) download arrived, then it failed
            try Data(repeating: 0x41, count: 4096).write(to: URL(fileURLWithPath: path))
            throw DownloadFailure()
        }
        let item = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        #expect(item == nil)
        let attempted = try #require(repo.downloads.first).path
        #expect(!FileManager.default.fileExists(atPath: attempted))
    }

    @Test func eachDownloadGetsItsOwnFile() async throws {
        let repo = try FakeRepo("")
        let first = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        let second = await getLocalInstallerItem(repo: repo, pkginfo: pkginfo)
        defer { first?.removeIfDownloaded(); second?.removeIfDownloaded() }
        #expect(try #require(first).path != (try #require(second).path))
    }
}

struct removeIfDownloadedTests {
    @Test func aDownloadIsDeleted() async throws {
        let repo = try FakeRepo("")
        let item = try #require(await getLocalInstallerItem(repo: repo, pkginfo: ["installer_item_location": "x.pkg"]))
        #expect(FileManager.default.fileExists(atPath: item.path))
        item.removeIfDownloaded()
        #expect(!FileManager.default.fileExists(atPath: item.path))
    }

    /// The important one: this would delete someone's installer
    @Test func theRepoOwnFileIsNeverDeleted() async throws {
        let repoFile = try makeRepoFile()
        defer { try? FileManager.default.removeItem(atPath: (repoFile as NSString).deletingLastPathComponent) }
        let repo = try FakeRepo("")
        repo.filesystemPath = repoFile
        let item = try #require(await getLocalInstallerItem(repo: repo, pkginfo: ["installer_item_location": "x.pkg"]))
        item.removeIfDownloaded()
        #expect(FileManager.default.fileExists(atPath: repoFile))
        #expect(try String(contentsOfFile: repoFile, encoding: .utf8) == "the repo's own installer")
    }

    @Test func theRepoOwnFileIsNotDeletedEvenIfItIsInOurTemporaryDirectory() throws {
        // a repo file that happens to be in the temp directory is still the repo's
        let tempDirectory = try #require(TempDir.shared.path)
        let path = tempDirectory + "/repo-file-\(UUID().uuidString)"
        try "repo".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        LocalInstallerItem(path: path, isDownload: false).removeIfDownloaded()
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func aFileOutsideOurTemporaryDirectoryIsNotDeletedEvenIfMarkedAsADownload() throws {
        // belt and braces: only things in our own temp directory are ever deleted
        let repoFile = try makeRepoFile()
        defer { try? FileManager.default.removeItem(atPath: (repoFile as NSString).deletingLastPathComponent) }
        LocalInstallerItem(path: repoFile, isDownload: true).removeIfDownloaded()
        #expect(FileManager.default.fileExists(atPath: repoFile))
    }

    @Test func aSymlinkInTheTempDirectoryToARepoFileDoesNotDeleteTheRepoFile() throws {
        let repoFile = try makeRepoFile()
        defer { try? FileManager.default.removeItem(atPath: (repoFile as NSString).deletingLastPathComponent) }
        let tempDirectory = try #require(TempDir.shared.path)
        let link = tempDirectory + "/link-\(UUID().uuidString)"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: repoFile)
        defer { try? FileManager.default.removeItem(atPath: link) }
        // the link resolves to a place outside the temp directory, so it's left alone
        LocalInstallerItem(path: link, isDownload: true).removeIfDownloaded()
        #expect(FileManager.default.fileExists(atPath: repoFile))
    }

    @Test func removingSomethingAlreadyGoneIsHarmless() async throws {
        let repo = try FakeRepo("")
        let item = try #require(await getLocalInstallerItem(repo: repo, pkginfo: ["installer_item_location": "x.pkg"]))
        item.removeIfDownloaded()
        item.removeIfDownloaded()
        #expect(!FileManager.default.fileExists(atPath: item.path))
    }

    @Test func aLargeDownloadIsReallyRemoved() async throws {
        let repo = try FakeRepo("")
        repo.download = { _, path in
            try Data(count: 5_000_000).write(to: URL(fileURLWithPath: path))
        }
        let item = try #require(await getLocalInstallerItem(repo: repo, pkginfo: ["installer_item_location": "big.dmg"]))
        let size = try (FileManager.default.attributesOfItem(atPath: item.path)[.size] as? Int) ?? 0
        #expect(size == 5_000_000)
        item.removeIfDownloaded()
        #expect(!FileManager.default.fileExists(atPath: item.path))
    }
}
