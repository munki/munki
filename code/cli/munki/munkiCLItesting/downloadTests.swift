//
//  downloadTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 1/18/26.
//

import Testing

struct downloadTests {
    @Test func getDownloadCachePathTests() {
        #expect(
            getDownloadCachePath("http://munki.local/repo/pkgs/bar.pkg") == managedInstallsDir(subpath: "Cache/bar.pkg")
        )
    }
}

struct itemsToPrecacheTests {
    private func item(_ name: String, precache: Bool? = true, installed: Bool? = nil, needsUpdate: Bool? = nil) -> PlistDict {
        var item: PlistDict = ["name": name]
        item["precache"] = precache
        item["installed"] = installed
        item["needs_update"] = needsUpdate
        return item
    }

    private func names(_ items: [PlistDict]) -> [String] {
        return items.compactMap { $0["name"] as? String }
    }

    @Test func anItemThatIsNotInstalledIsPrecached() {
        let info: PlistDict = ["optional_installs": [item("A", installed: false, needsUpdate: false)]]
        #expect(names(itemsToPrecache(info)) == ["A"])
    }

    @Test func anInstalledItemThatNeedsAnUpdateIsPrecached() {
        let info: PlistDict = ["optional_installs": [item("A", installed: true, needsUpdate: true)]]
        #expect(names(itemsToPrecache(info)) == ["A"])
    }

    @Test func anInstalledItemThatIsUpToDateIsNotPrecached() {
        let info: PlistDict = ["optional_installs": [item("A", installed: true, needsUpdate: false)]]
        #expect(itemsToPrecache(info).isEmpty)
    }

    @Test func missingInstalledAndNeedsUpdateKeysCountAsNotInstalled() {
        let info: PlistDict = ["optional_installs": [item("A")]]
        #expect(names(itemsToPrecache(info)) == ["A"])
    }

    @Test func itemsNotMarkedForPrecachingAreNotPrecached() {
        let info: PlistDict = ["optional_installs": [
            item("A", precache: nil, installed: false),
            item("B", precache: false, installed: false),
            item("C", installed: false),
        ]]
        #expect(names(itemsToPrecache(info)) == ["C"])
    }

    @Test func theResultKeepsTheOrderOfTheOptionalInstalls() {
        let info: PlistDict = ["optional_installs": [
            item("Z", installed: false),
            item("Skip", installed: true, needsUpdate: false),
            item("M", installed: true, needsUpdate: true),
            item("A", installed: false),
        ]]
        #expect(names(itemsToPrecache(info)) == ["Z", "M", "A"])
    }

    @Test func noOptionalInstallsMeansNothingToPrecache() {
        #expect(itemsToPrecache([:]).isEmpty)
        #expect(itemsToPrecache(["optional_installs": [PlistDict]()]).isEmpty)
    }
}

struct discardPrecachedItemsTests {
    /// Makes a cache directory holding files of the given sizes in KB, and removes it afterward
    private func withCache(_ sizes: [String: Int], _ body: (String) throws -> Void) throws {
        let dir = NSTemporaryDirectory() + "cache-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for (name, kb) in sizes {
            try Data(count: kb * 1024).write(to: URL(fileURLWithPath: dir + "/" + name))
        }
        try body(dir)
    }

    private func precacheItem(_ name: String, installed: Bool = false) -> PlistDict {
        return ["name": name, "precache": true, "installed": installed, "needs_update": false,
                "installer_item_location": "apps/\(name).dmg"]
    }

    private func files(_ dir: String) -> [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    @Test func theSmallestItemsAreDiscardedFirst() throws {
        try withCache(["A.dmg": 100, "B.dmg": 50, "C.dmg": 30]) { dir in
            let info: PlistDict = ["optional_installs": [precacheItem("A"), precacheItem("B"), precacheItem("C")]]
            discardPrecachedItems(60, installInfo: info, cacheDir: dir)
            // C (30) is not enough, so B (50) goes too; A stays
            #expect(files(dir) == ["A.dmg"])
        }
    }

    @Test func anItemWeKeepIsNeverDiscarded() throws {
        try withCache(["A.dmg": 100, "B.dmg": 50]) { dir in
            let info: PlistDict = ["optional_installs": [precacheItem("A"), precacheItem("B")]]
            // B is the smallest, so it would go first, but we are going to install it
            discardPrecachedItems(40, installInfo: info, cacheDir: dir, keeping: ["B.dmg"])
            #expect(files(dir) == ["B.dmg"])
        }
    }

    @Test func nothingIsDiscardedIfWhatCanBeFreedIsNotEnough() throws {
        try withCache(["A.dmg": 100, "B.dmg": 50]) { dir in
            let info: PlistDict = ["optional_installs": [precacheItem("A"), precacheItem("B")]]
            // without A (which we keep), only 50KB could be freed
            discardPrecachedItems(120, installInfo: info, cacheDir: dir, keeping: ["A.dmg"])
            #expect(files(dir) == ["A.dmg", "B.dmg"])
        }
    }

    @Test func keepingEverythingDiscardsNothing() throws {
        try withCache(["A.dmg": 100, "B.dmg": 50]) { dir in
            let info: PlistDict = ["optional_installs": [precacheItem("A"), precacheItem("B")]]
            discardPrecachedItems(10, installInfo: info, cacheDir: dir, keeping: ["A.dmg", "B.dmg"])
            #expect(files(dir) == ["A.dmg", "B.dmg"])
        }
    }

    @Test func onlyPrecachedNotYetInstalledItemsAreDiscarded() throws {
        try withCache(["A.dmg": 100, "Installed.dmg": 10, "Other.dmg": 10]) { dir in
            let info: PlistDict = ["optional_installs": [precacheItem("A"), precacheItem("Installed", installed: true)]]
            discardPrecachedItems(50, installInfo: info, cacheDir: dir)
            // Installed is up to date, so it's not a precached item, and Other isn't listed at all
            #expect(files(dir) == ["Installed.dmg", "Other.dmg"])
        }
    }
}

struct downloadCacheItemsToKeepTests {
    @Test func itemsStillNeededAreKept() {
        let info: PlistDict = [
            "managed_installs": [["name": "A", "installer_item": "A.pkg"]],
            "removals": [["name": "B", "uninstaller_item": "B.pkg"], ["name": "C"]],
            "optional_installs": [
                ["name": "D", "precache": true, "installer_item_location": "apps/D.pkg"],
                ["name": "E", "installer_item_location": "apps/E.pkg"],
            ],
        ]
        #expect(downloadCacheItemsToKeep(info) == ["A.pkg", "B.pkg", "D.pkg"])
    }

    /// An item that failed to download has a partial_installer_item, and no installer_item
    @Test func partialDownloadsOfProblemItemsAreKept() {
        let info: PlistDict = ["problem_items": [
            ["name": "A", "partial_installer_item": "A.pkg"],
            ["name": "B", "note": "Integrity check failed"],
        ]]
        #expect(downloadCacheItemsToKeep(info) == ["A.pkg"])
    }
}

struct iconsForItemsTests {
    @Test func onlyNewAndChangedIconsAreNeeded() throws {
        let dir = NSTemporaryDirectory() + "icons-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let hash = String(repeating: "a", count: 64)
        for name in ["Same.png", "Changed.png"] {
            try Data().write(to: URL(fileURLWithPath: dir + "/" + name))
            try #require(storeCachedChecksum(toPath: dir + "/" + name, hash: hash) == hash)
        }
        let items: [PlistDict] = [
            ["name": "Same"], ["name": "Changed"], ["name": "New", "display_name": "New App"],
            ["name": "Shared", "icon_name": "New.png"], ["name": "NotInRepo"],
        ]
        let hashes = ["Same.png": hash, "Changed.png": "different", "New.png": "new"]
        let icons = iconsForItems(items, iconHashes: hashes, iconsDir: dir)
        #expect(icons.needed == [
            NeededIcon(name: "Changed.png", itemName: "Changed"), NeededIcon(name: "New.png", itemName: "New App"),
        ])
        #expect(icons.all == ["Same.png", "Changed.png", "New.png", "New.png", "NotInRepo.png"])
        // without icon hashes we can't tell which icons the repo has, so we try them all
        #expect(iconsForItems(items, iconHashes: [:], iconsDir: dir).needed.count == 4)
    }
}

/// The progress bar's value is global, so the last two run in their own processes
struct iconProgressTests {
    @Test func aPercentageIsWorthShowingIfEnoughTimeIsLeft() {
        // too soon to tell
        #expect(!shouldShowIconProgress(elapsed: 0.4, finished: 1, total: 100))
        // 2 seconds left, then 1.5
        #expect(shouldShowIconProgress(elapsed: 0.5, finished: 1, total: 5))
        #expect(!shouldShowIconProgress(elapsed: 0.5, finished: 1, total: 4))
    }

    /// "Downloads" 5 icons, the last of which fails, and returns the progress bar's values
    private static func percentsForIcons(showProgress: Bool) -> [Int] {
        let icons = ["A", "B", "C", "D", "E"].map { NeededIcon(name: $0, itemName: $0) }
        let recorder = ProgressRecorder(startingAt: -1)
        downloadNeededIcons(icons, showProgress: showProgress) { icon in
            if icon.name == "A" {
                // so it looks like the other 4 will take 2.4 seconds
                Thread.sleep(forTimeInterval: 0.6)
            }
            if icon.name == "E" {
                throw FetchError.fileSystem("Failed on purpose")
            }
        }
        return recorder.percents
    }

    @Test func slowIconsShowAPercentageAndThenAreIndeterminate() async {
        await #expect(processExitsWith: .success) {
            #expect(iconProgressTests.percentsForIcons(showProgress: true) == [-1, 20, 40, 60, 80, 100, -1])
        }
    }

    @Test func slowIconsStayIndeterminateWithoutIconHashes() async {
        await #expect(processExitsWith: .success) {
            #expect(iconProgressTests.percentsForIcons(showProgress: false) == [-1])
        }
    }
}
