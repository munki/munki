//
//  appusageTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/19/26.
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

/// A scratch directory holding a database for one test; removed when the test ends
private final class ScratchDatabase {
    let directory: String
    let path: String
    var backupPath: String {
        path + ".corrupt"
    }

    init() throws {
        directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("appusageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        path = (directory as NSString).appendingPathComponent("application_usage.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(atPath: directory)
    }

    func recorder() -> ApplicationUsageRecorder {
        return ApplicationUsageRecorder(databasePath: path)
    }

    /// Runs a query that returns a single integer
    func scalar(_ query: String) throws -> Int {
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: query)
        guard statement.step() == SQL3Status.row else {
            throw SQL3Error("No result for \(query)")
        }
        return Int(statement.int64(column: 0))
    }

    func usageRowCount() throws -> Int {
        return try scalar("SELECT COUNT(*) FROM application_usage")
    }

    func installRequestRowCount() throws -> Int {
        return try scalar("SELECT COUNT(*) FROM install_requests")
    }

    func isIntact() throws -> Bool {
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: "PRAGMA integrity_check")
        return statement.step() == SQL3Status.row && statement.text(column: 0) == "ok"
    }

    /// Fills usage and install request tables with `count` rows each and an extra install request
    func populate(usageRows count: Int) throws {
        let recorder = recorder()
        for index in 0 ..< count {
            try recorder.logApplicationUsage(
                event: "launch",
                appData: ["bundle_id": "com.example.app\(index)", "version": "1.0", "path": "/Applications/App\(index).app"]
            )
        }
        try recorder.logInstallRequest(["event": "install", "name": "Firefox", "version": "1.0"])
    }

    /// Overwrites the last third of the file with junk, leaving the header, schema and
    /// the earliest rows readable but the rest of the data damaged
    func damageData() throws {
        // This helper is tied to SQLite's 4096-byte page size. It reads the size from the file's
        // length, not from the header. If the page size default ever changes, the
        // "too small to damage" check could fire.

        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let pageSize: UInt64 = 4096
        let pages = size / pageSize
        try #require(pages >= 6, "database too small to damage")
        let start = (pages * 2 / 3) * pageSize
        try handle.seek(toOffset: start)
        handle.write(Data(repeating: 0xA5, count: Int(size - start)))
    }

    /// Replaces the file's contents with something that isn't a database
    func replaceWithGarbage() throws {
        try Data(repeating: 0x42, count: 512).write(to: URL(fileURLWithPath: path))
    }
}

struct applicationUsageRecordingTests {
    /// Does a launch event create the expected record?
    @Test func logApplicationUsageCreatesRecord() throws {
        let db = try ScratchDatabase()
        try db.recorder().logApplicationUsage(
            event: "launch",
            appData: ["bundle_id": "com.example.app", "version": "2.0", "path": "/Applications/App.app"]
        )
        #expect(try db.usageRowCount() == 1)
        #expect(try db.scalar("SELECT number_times FROM application_usage WHERE bundle_id = 'com.example.app'") == 1)
    }

    /// Test that a repeated event bumps number_times and doesn't add a row.
    @Test func logApplicationUsageRepeatedEventIncrementsCount() throws {
        let db = try ScratchDatabase()
        let recorder = db.recorder()
        let appData = ["bundle_id": "com.example.app", "version": "2.0", "path": "/Applications/App.app"]
        try recorder.logApplicationUsage(event: "launch", appData: appData)
        try recorder.logApplicationUsage(event: "launch", appData: appData)
        #expect(try db.usageRowCount() == 1)
        #expect(try db.scalar("SELECT number_times FROM application_usage") == 2)
    }

    /// Test that launch and quit are separate records
    @Test func logApplicationUsageDifferentEventsAreSeparateRecords() throws {
        let db = try ScratchDatabase()
        let recorder = db.recorder()
        let appData = ["bundle_id": "com.example.app", "version": "2.0", "path": "/Applications/App.app"]
        try recorder.logApplicationUsage(event: "launch", appData: appData)
        try recorder.logApplicationUsage(event: "quit", appData: appData)
        #expect(try db.usageRowCount() == 2)
    }

    /// Test that a missing bundle_id throws ApplicationUsageError
    @Test func logApplicationUsageWithoutBundleIDThrows() throws {
        let db = try ScratchDatabase()
        #expect(throws: ApplicationUsageError.self) {
            try db.recorder().logApplicationUsage(event: "launch", appData: ["path": "/Applications/App.app"])
        }
    }

    /// Does an install request create the expected record?
    @Test func logInstallRequestCreatesRecord() throws {
        let db = try ScratchDatabase()
        try db.recorder().logInstallRequest(["event": "install", "name": "Firefox", "version": "1.0"])
        #expect(try db.installRequestRowCount() == 1)
    }

    /// Test that a missing name throws ApplicationUsageError/
    @Test func logInstallRequestWithoutNameThrows() throws {
        let db = try ScratchDatabase()
        #expect(throws: ApplicationUsageError.self) {
            try db.recorder().logInstallRequest(["event": "install"])
        }
    }
}

struct applicationUsageRecoveryTests {
    /// Test that the database is rebuilt, the new write lands, integrity_check passes, and some but not all of the old rows survive
    @Test func damagedDataIsRebuiltAndWriteSucceeds() throws {
        // The assertions are loose on purpose. They check more than 1 and fewer than 501 rows, not an
        // exact count. The count depends on SQLite's page layout and could change
        // between versions.

        let db = try ScratchDatabase()
        try db.populate(usageRows: 500)
        try db.damageData()
        #expect(try db.isIntact() == false)

        try db.recorder().logApplicationUsage(
            event: "quit",
            appData: ["bundle_id": "com.example.new", "version": "1.0", "path": "/Applications/New.app"]
        )

        #expect(try db.isIntact())
        // the new record was written to the rebuilt database
        #expect(try db.scalar("SELECT COUNT(*) FROM application_usage WHERE bundle_id = 'com.example.new'") == 1)
        // the first pages survived, so some of the old rows did too
        let rowCount = try db.usageRowCount()
        #expect(rowCount > 1)
        #expect(rowCount < 501)
    }

    /// Test that the .corrupt backup exists after a recovery/rebuild
    @Test func damagedDatabaseIsSavedBeforeRebuilding() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 500)
        try db.damageData()
        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        #expect(FileManager.default.fileExists(atPath: db.backupPath))
    }

    /// Not a database: the file is replaced, the write succeeds, and a backup is kept.
    @Test func fileThatIsNotADatabaseIsReplaced() throws {
        let db = try ScratchDatabase()
        try db.replaceWithGarbage()
        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        #expect(try db.isIntact())
        #expect(try db.installRequestRowCount() == 1)
        #expect(FileManager.default.fileExists(atPath: db.backupPath))
    }

    /// File permissions are preserved on a rebuilt DB
    @Test func damagedDatabaseIsKeptWhenBackupCannotBeSaved() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 500)
        try db.damageData()
        let damagedContents = try Data(contentsOf: URL(fileURLWithPath: db.path))

        // an immutable file in the backup's place can be neither removed nor overwritten
        try Data("old backup".utf8).write(to: URL(fileURLWithPath: db.backupPath))
        try #require(chflags(db.backupPath, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(db.backupPath, 0) }

        #expect(throws: ApplicationUsageError.self) {
            try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        }
        // the damaged database wasn't replaced, and no temporary files were left behind
        #expect(try Data(contentsOf: URL(fileURLWithPath: db.path)) == damagedContents)
        let files = try FileManager.default.contentsOfDirectory(atPath: db.directory).sorted()
        #expect(files == ["application_usage.sqlite", "application_usage.sqlite.corrupt"])
    }

    @Test func rebuiltDatabaseKeepsFilePermissions() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 500)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: db.path)
        try db.damageData()
        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        let attributes = try FileManager.default.attributesOfItem(atPath: db.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
    }

    @Test func rebuildLeavesNoTemporaryFiles() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 500)
        try db.damageData()
        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        let files = try FileManager.default.contentsOfDirectory(atPath: db.directory).sorted()
        #expect(files == ["application_usage.sqlite", "application_usage.sqlite.corrupt"])
    }

    @Test func healthyDatabaseIsNotRebuilt() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 20)
        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        #expect(try db.usageRowCount() == 20)
        #expect(FileManager.default.fileExists(atPath: db.backupPath) == false)
    }

    /// root can write to a read-only file, so this can't fail as root
    @Test(.enabled(if: getuid() != 0))
    func writeFailureOnHealthyDatabaseThrowsWithoutRebuilding() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 20)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: db.path)
        #expect(throws: ApplicationUsageError.self) {
            try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        }
        #expect(FileManager.default.fileExists(atPath: db.backupPath) == false)
        #expect(try db.usageRowCount() == 20)
    }
}

struct applicationUsageLockingTests {
    @Test func writeWaitsForBriefLockOnDatabase() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 5)

        // hold an exclusive lock on the database, and release it shortly after the write starts.
        // The lock is released by a thread of its own, not by a block on a shared queue: when
        // many tests are running those queues can be so busy that the block runs seconds late,
        // after the write has given up waiting.
        let locker = try SQL3Connection(db.path)
        try locker.execute("BEGIN EXCLUSIVE")
        let released = DispatchSemaphore(value: 0)
        let releaser = Thread {
            Thread.sleep(forTimeInterval: 0.3)
            try? locker.execute("COMMIT")
            try? locker.close()
            released.signal()
        }
        // run at our quality of service, since we're going to be waiting on it
        releaser.qualityOfService = Thread.current.qualityOfService
        releaser.start()
        // (and don't leave before it's done with the database, which gets removed when the test ends)
        defer { released.wait() }

        try db.recorder().logInstallRequest(["event": "install", "name": "Chrome", "version": "1.0"])
        #expect(try db.installRequestRowCount() == 2)
        #expect(FileManager.default.fileExists(atPath: db.backupPath) == false)
    }
}

struct appUsageRequestErrorTests {
    let usageRequest: PlistDict = [
        "event": "launch",
        "app_dict": ["bundle_id": "com.example.app", "version": "1.0", "path": "/Applications/App.app"],
    ]
    let installRequest: PlistDict = ["event": "install", "name": "Firefox", "version": "1.0"]

    @Test func validUsageRequestHasNoError() {
        #expect(appUsageRequestError(usageRequest) == nil)
    }

    @Test func validInstallRequestHasNoError() {
        #expect(appUsageRequestError(installRequest) == nil)
    }

    @Test func installRequestWithoutVersionHasNoError() {
        #expect(appUsageRequestError(["event": "remove", "name": "Firefox"]) == nil)
    }

    @Test func missingEventIsAnError() {
        #expect(appUsageRequestError(["app_dict": ["bundle_id": "com.example.app"]]) != nil)
    }

    @Test func emptyEventIsAnError() {
        #expect(appUsageRequestError(["event": "", "name": "Firefox"]) != nil)
    }

    @Test func nonStringEventIsAnError() {
        #expect(appUsageRequestError(["event": 1, "name": "Firefox"]) != nil)
    }

    @Test func usageRequestWithoutAppDictIsAnError() {
        #expect(appUsageRequestError(["event": "launch"]) != nil)
    }

    @Test func usageRequestWithoutBundleIDIsAnError() {
        #expect(appUsageRequestError(["event": "launch", "app_dict": ["path": "/Applications/App.app"]]) != nil)
    }

    @Test func usageRequestWithNonStringAppDictValueIsAnError() {
        #expect(appUsageRequestError(["event": "launch", "app_dict": ["bundle_id": 5]]) != nil)
    }

    @Test func installRequestWithoutNameIsAnError() {
        #expect(appUsageRequestError(["event": "install", "version": "1.0"]) != nil)
    }

    @Test func installRequestWithNonStringValueIsAnError() {
        #expect(appUsageRequestError(["event": "install", "name": "Firefox", "version": 1]) != nil)
    }

    @Test func overlongEventIsAnError() {
        var request = usageRequest
        request["event"] = String(repeating: "x", count: APPUSAGE_MAX_EVENT_LENGTH + 1)
        #expect(appUsageRequestError(request) != nil)
    }

    @Test func overlongBundleIDIsAnError() {
        var request = usageRequest
        request["app_dict"] = ["bundle_id": String(repeating: "x", count: APPUSAGE_MAX_NAME_LENGTH + 1)]
        #expect(appUsageRequestError(request)?.contains("bundle_id") == true)
    }

    @Test func overlongPathIsAnError() {
        var request = usageRequest
        request["app_dict"] = ["bundle_id": "com.example.app", "path": String(repeating: "x", count: APPUSAGE_MAX_PATH_LENGTH + 1)]
        #expect(appUsageRequestError(request)?.contains("path") == true)
    }

    @Test func overlongInstallNameIsAnError() {
        var request = installRequest
        request["name"] = String(repeating: "x", count: APPUSAGE_MAX_NAME_LENGTH + 1)
        #expect(appUsageRequestError(request)?.contains("name") == true)
    }

    @Test func overlongInstallVersionIsAnError() {
        var request = installRequest
        request["version"] = String(repeating: "x", count: APPUSAGE_MAX_VERSION_LENGTH + 1)
        #expect(appUsageRequestError(request)?.contains("version") == true)
    }

    @Test func fieldsAtTheLimitAreAccepted() {
        let request: PlistDict = [
            "event": String(repeating: "e", count: APPUSAGE_MAX_EVENT_LENGTH),
            "app_dict": [
                "bundle_id": String(repeating: "b", count: APPUSAGE_MAX_NAME_LENGTH),
                "version": String(repeating: "v", count: APPUSAGE_MAX_VERSION_LENGTH),
                "path": String(repeating: "p", count: APPUSAGE_MAX_PATH_LENGTH),
            ],
        ]
        #expect(appUsageRequestError(request) == nil)
    }

    @Test func limitsCountBytesNotCharacters() {
        // each emoji is 4 bytes of UTF-8, so this is 65 characters but 260 bytes
        var request = usageRequest
        request["app_dict"] = ["bundle_id": String(repeating: "😀", count: 65)]
        #expect(appUsageRequestError(request) != nil)
    }
}

struct applicationUsageQueryTests {
    private func query(for db: ScratchDatabase) -> ApplicationUsageQuery {
        return ApplicationUsageQuery(logger: MunkiLogger.standard, databasePath: db.path)
    }

    @Test func queryingMissingDatabaseDoesNotCreateIt() throws {
        let db = try ScratchDatabase()
        let usage = query(for: db)
        #expect(usage.daysOfData() == 0)
        #expect(usage.daysSinceLastUsageEvent("activate", bundleID: "com.example.app") == -2)
        #expect(FileManager.default.fileExists(atPath: db.path) == false)
    }

    @Test func queryFindsRecentUsageEvent() throws {
        let db = try ScratchDatabase()
        try db.recorder().logApplicationUsage(
            event: "activate",
            appData: ["bundle_id": "com.example.app", "version": "1.0", "path": "/Applications/App.app"]
        )
        let usage = query(for: db)
        #expect(usage.daysSinceLastUsageEvent("activate", bundleID: "com.example.app") == 0)
    }

    @Test func queryForUnrecordedAppReturnsMinusOne() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 3)
        let usage = query(for: db)
        #expect(usage.daysSinceLastUsageEvent("activate", bundleID: "com.example.other") == -1)
    }

    @Test func queryFindsRecentInstallRequest() throws {
        let db = try ScratchDatabase()
        try db.recorder().logInstallRequest(["event": "install", "name": "Firefox", "version": "1.0"])
        let usage = query(for: db)
        #expect(usage.daysSinceLastInstallEvent("install", itemName: "Firefox") == 0)
    }

    @Test func installQueryBeforeAnyRequestsReturnsMinusOne() throws {
        let db = try ScratchDatabase()
        // the database exists, but only the application_usage table has been created
        try db.populate(usageRows: 3)
        let conn = try SQL3Connection(db.path)
        try conn.execute("DROP TABLE install_requests")
        try conn.close()
        let usage = query(for: db)
        #expect(usage.daysSinceLastInstallEvent("install", itemName: "Firefox") == -1)
    }

    @Test func queryDoesNotModifyDatabase() throws {
        let db = try ScratchDatabase()
        try db.populate(usageRows: 3)
        let before = try Data(contentsOf: URL(fileURLWithPath: db.path))
        let usage = query(for: db)
        _ = usage.daysOfData()
        _ = usage.daysSinceLastUsageEvent("launch", bundleID: "com.example.app0")
        #expect(try Data(contentsOf: URL(fileURLWithPath: db.path)) == before)
    }
}
