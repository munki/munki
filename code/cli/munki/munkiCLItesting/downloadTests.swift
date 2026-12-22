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
