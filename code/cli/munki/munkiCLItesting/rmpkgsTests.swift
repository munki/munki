//
//  rmpkgsTests.swift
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

/// A scratch receipt database, set up the way initReceiptDB() sets one up.
/// pkgDBPath() is pointed at it for the life of the object.
private final class ScratchReceiptDB {
    let directory: String
    let path: String

    init() throws {
        directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("rmpkgsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        path = (directory as NSString).appendingPathComponent("b.receiptdb")
        pkgDBPathOverride = path

        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        try conn.execute("PRAGMA journal_mode = WAL;")
        try conn.execute("PRAGMA synchronous = normal;")
        try createReceiptDBTables(conn)
    }

    deinit {
        pkgDBPathOverride = nil
        try? FileManager.default.removeItem(atPath: directory)
    }

    func add(_ pkgid: String, files: [String], ppath: String = "") throws {
        try insertPkgDataIntoPkgDB(
            pkgdata: PkgData(timestamp: 1_700_000_000, pkgid: pkgid, version: "1.0", ppath: ppath, files: files)
        )
    }

    /// Runs a query that returns a single integer
    func count(_ query: String) throws -> Int {
        // (a read-only open of a WAL database fails if its -wal and -shm files don't exist)
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: query)
        guard statement.step() == SQL3Status.row else {
            throw SQL3Error("No result for \(query)")
        }
        return Int(statement.int64(column: 0))
    }

    /// Overwrites everything after the first `keepingPages` pages with junk, so the schema
    /// can still be read but the data can't
    func damageData(keepingPages: Int = 4) throws {
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = UInt64(keepingPages * 4096)
        try #require(size > start, "database too small to damage")
        try handle.seek(toOffset: start)
        handle.write(Data(repeating: 0xA5, count: Int(size - start)))
    }

    /// Adds enough packages, with long ids, that each table needs many pages
    func addManyPackages(count: Int = 120) throws -> [String] {
        var pkgids = [String]()
        for index in 0 ..< count {
            let pkgid = "com.example.package\(index)." + String(repeating: "x", count: 200)
            try add(pkgid, files: ["opt/p\(index)/a", "opt/p\(index)/b"])
            pkgids.append(pkgid)
        }
        return pkgids
    }

    func journalMode() throws -> String {
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: "PRAGMA journal_mode")
        guard statement.step() == SQL3Status.row else {
            throw SQL3Error("No journal mode")
        }
        return statement.text(column: 0)
    }
}

/// These tests share the pkgDBPathOverride global, so they can't run in parallel
@Suite(.serialized)
struct receiptDatabaseTests {
    @Test func insertedPackageCanBeFoundByPkgid() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["usr", "usr/local", "usr/local/a"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        #expect(keys.count == 1)
        #expect(Int(keys[0]) != nil)
    }

    @Test func unknownPackageIsNotFound() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["usr/local/a"])
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.nothere"]).isEmpty)
    }

    @Test func severalPackagesCanBeLookedUpAtOnce() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try db.add("com.example.pkgB", files: ["b"])
        try db.add("com.example.pkgC", files: ["c"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA", "com.example.pkgC"])
        #expect(keys.count == 2)
    }

    @Test func keysAreReturnedAsDecimalStrings() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try db.add("com.example.pkgB", files: ["b"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgB"])
        #expect(keys == ["2"])
    }

    @Test func pathsSharedWithAnotherPackageAreNotRemoved() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["opt", "opt/shared", "opt/onlyA", "opt/onlyA/file"])
        try db.add("com.example.pkgB", files: ["opt", "opt/shared", "opt/onlyB"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        let paths = try getPathsToRemove(pkgKeys: keys)
        #expect(Set(paths) == ["opt/onlyA", "opt/onlyA/file"])
    }

    @Test func allPathsOfAnUnsharedPackageAreRemoved() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a", "dir", "dir/b"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        #expect(try Set(getPathsToRemove(pkgKeys: keys)) == ["a", "dir", "dir/b"])
    }

    @Test func installLocationIsPrependedToPaths() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["bin/tool"], ppath: "usr/local")
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        #expect(try getPathsToRemove(pkgKeys: keys) == ["usr/local/bin/tool"])
    }

    @Test func pathsWithSpacesQuotesAndUnicodeRoundTrip() throws {
        let db = try ScratchReceiptDB()
        let files = ["Applications/My App.app", "Applications/Bob's \"Tool\".app", "Library/Café – 日本語 😀/file"]
        try db.add("com.example.pkgA", files: files)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        #expect(try Set(getPathsToRemove(pkgKeys: keys)) == Set(files))
    }

    @Test func emptyFileEntriesAreSkipped() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a", "", "b"])
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 2)
    }

    @Test func failedPathLookupIsAnErrorAndLeavesNoPartialPackage() throws {
        let db = try ScratchReceiptDB()
        // replace the paths table with a view whose lookups fail when they run, and a trigger
        // that makes inserts into it appear to succeed
        let conn = try SQL3Connection(db.path)
        try conn.execute("DROP TABLE paths")
        // (the failing expression is in the path column because that's the one the lookup compares)
        try conn.execute("CREATE VIEW paths AS SELECT 1 AS path_key, abs(-9223372036854775808) AS path")
        try conn.execute("CREATE TRIGGER paths_insert INSTEAD OF INSERT ON paths BEGIN SELECT 1; END")
        try conn.close()

        // if a failed lookup were treated as "not found", this would quietly succeed
        #expect(throws: MunkiError.self) {
            try db.add("com.example.pkgA", files: ["a1", "a2"])
        }
        // the package row that was inserted first was rolled back
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 0)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 0)
    }

    @Test func pathListedByTwoPackagesIsStoredOnce() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["opt", "opt/a"])
        try db.add("com.example.pkgB", files: ["opt", "opt/b"])
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 3)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 4)
    }

    @Test func largePackageIsStoredInOneTransaction() throws {
        let db = try ScratchReceiptDB()
        let files = (0 ..< 3000).map { "opt/big/file\($0)" }
        try db.add("com.example.big", files: files)
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 3000)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.big"])
        #expect(try getPathsToRemove(pkgKeys: keys).count == 3000)
    }

    @Test func databaseUsesWriteAheadLogging() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try db.journalMode() == "wal")
    }

    @Test func packageIdWithQuotesCanBeLookedUp() throws {
        let db = try ScratchReceiptDB()
        let tricky = "com.example.it\"s Bob's"
        try db.add("com.example.pkgA", files: ["a"])
        try db.add(tricky, files: ["tricky"])
        let keys = try getPkgKeysFromPkgDB(pkgids: [tricky])
        #expect(keys == ["2"])
        #expect(try getPathsToRemove(pkgKeys: keys) == ["tricky"])
    }

    @Test func packageIdCannotInjectSQL() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try db.add("com.example.pkgB", files: ["b"])
        // if this were pasted into the query, it would match every package
        #expect(try getPkgKeysFromPkgDB(pkgids: ["nope\") OR (\"1\"=\"1"]).isEmpty)
        #expect(try getPkgKeysFromPkgDB(pkgids: ["nope') OR ('1'='1"]).isEmpty)
        #expect(try getPkgKeysFromPkgDB(pkgids: ["x\"); DROP TABLE pkgs; --"]).isEmpty)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 2)
    }

    @Test func emptyPackageIdListFindsNothing() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try getPkgKeysFromPkgDB(pkgids: []).isEmpty)
    }

    @Test func emptyKeyListHasNothingToRemove() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try getPathsToRemove(pkgKeys: []).isEmpty)
    }

    @Test func keysThatAreNotNumbersMatchNothing() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try getPathsToRemove(pkgKeys: ["abc", "1 OR 1=1", ""]).isEmpty)
    }

    @Test func nonNumericKeysAreIgnoredAlongsideValidOnes() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try getPathsToRemove(pkgKeys: ["abc", "1"]) == ["a"])
    }

    @Test func manyPackageIdsCanBeLookedUpAtOnce() throws {
        let db = try ScratchReceiptDB()
        for index in 0 ..< 50 {
            try db.add("com.example.pkg\(index)", files: ["f\(index)"])
        }
        let ids = (0 ..< 50).map { "com.example.pkg\($0)" } + ["com.example.missing"]
        let keys = try getPkgKeysFromPkgDB(pkgids: ids)
        #expect(keys.count == 50)
        #expect(try getPathsToRemove(pkgKeys: keys).count == 50)
    }

    @Test func unreadablePackageTableIsAnErrorNotAnEmptyResult() throws {
        let db = try ScratchReceiptDB()
        let pkgids = try db.addManyPackages()
        // sanity check: everything can be found before the damage
        #expect(try getPkgKeysFromPkgDB(pkgids: pkgids).count == pkgids.count)
        try db.damageData()
        #expect(throws: MunkiError.self) {
            _ = try getPkgKeysFromPkgDB(pkgids: pkgids)
        }
    }

    @Test func unreadablePathTablesAreAnErrorNotAnEmptyList() throws {
        let db = try ScratchReceiptDB()
        let pkgids = try db.addManyPackages()
        let keys = try getPkgKeysFromPkgDB(pkgids: pkgids)
        #expect(try getPathsToRemove(pkgKeys: keys).count == pkgids.count * 2)
        try db.damageData()
        #expect(throws: MunkiError.self) {
            _ = try getPathsToRemove(pkgKeys: keys)
        }
    }

    @Test func removingReceiptsForgetsThePackageAndItsOrphanedPaths() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["opt", "opt/shared", "opt/onlyA"])
        try db.add("com.example.pkgB", files: ["opt", "opt/shared", "opt/onlyB"])
        let keysA = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])

        try removePkgReceipts(pkgKeys: keysA, updateApplePkgDB: false)

        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"]).isEmpty)
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgB"]).count == 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        // pkgA's own path is gone; paths pkgB still uses remain
        #expect(try db.count("SELECT COUNT(*) FROM paths WHERE path = 'opt/onlyA'") == 0)
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 3)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 3)
    }

    /// Makes deleting from `table` fail for rows matching `condition`
    private func blockDeletes(from table: String, where condition: String, in db: ScratchReceiptDB) throws {
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        try conn.execute("""
            CREATE TRIGGER block_delete BEFORE DELETE ON \(table)
            WHEN \(condition)
            BEGIN SELECT RAISE(ABORT, 'delete blocked for testing'); END
        """)
    }

    @Test func deletePkgKeyRemovesThePackageAndItsPaths() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1", "a2"])
        try db.add("com.example.pkgB", files: ["b1"])
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        try deletePkgKeyFromDB(connection: conn, pkgKey: 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths WHERE pkg_key = 1") == 0)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths WHERE pkg_key = 2") == 1)
    }

    @Test func deletePkgKeyForUnknownKeyChangesNothing() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1"])
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        try deletePkgKeyFromDB(connection: conn, pkgKey: 99)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 1)
    }

    @Test func deletePkgKeyWorksInsideAnOpenTransaction() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1"])
        try db.add("com.example.pkgB", files: ["b1"])
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        try conn.execute("BEGIN TRANSACTION")
        try deletePkgKeyFromDB(connection: conn, pkgKey: 1)
        try conn.execute("ROLLBACK")
        // the caller's rollback undoes the delete, since it was part of their transaction
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 2)
    }

    @Test func deletePkgKeyThrowsAndKeepsPathsWhenThePackageRowCannotBeDeleted() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1", "a2"])
        try blockDeletes(from: "pkgs", where: "1", in: db)
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        #expect(throws: MunkiError.self) {
            try deletePkgKeyFromDB(connection: conn, pkgKey: 1)
        }
        // the paths deleted before the failure were put back
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 2)
    }

    @Test func deletePkgKeyThrowsWhenThePathRowsCannotBeDeleted() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1"])
        try blockDeletes(from: "pkgs_paths", where: "1", in: db)
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        #expect(throws: MunkiError.self) {
            try deletePkgKeyFromDB(connection: conn, pkgKey: 1)
        }
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths") == 1)
    }

    @Test func connectionIsUsableAfterAFailedDelete() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1"])
        try db.add("com.example.pkgB", files: ["b1"])
        try blockDeletes(from: "pkgs", where: "OLD.pkg_key = 1", in: db)
        let conn = try SQL3Connection(db.path)
        defer { try? conn.close() }
        #expect(throws: MunkiError.self) {
            try deletePkgKeyFromDB(connection: conn, pkgKey: 1)
        }
        // the failed attempt didn't leave a savepoint or transaction open
        try deletePkgKeyFromDB(connection: conn, pkgKey: 2)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
    }

    @Test func removingReceiptsStillRemovesOthersWhenOneFailsAndThenThrows() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.blocked", files: ["x1", "x2"])
        try db.add("com.example.fine", files: ["y1"])
        try blockDeletes(from: "pkgs", where: "OLD.pkgid = 'com.example.blocked'", in: db)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.blocked", "com.example.fine"])

        do {
            try removePkgReceipts(pkgKeys: keys, updateApplePkgDB: false)
            Issue.record("Expected removePkgReceipts to report the failure")
        } catch let error as MunkiError {
            #expect(error.description.contains("com.example.blocked"))
            #expect(!error.description.contains("com.example.fine"))
        }
        // the one that couldn't be removed is intact; the other is gone
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.blocked"]).count == 1)
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.fine"]).isEmpty)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs_paths WHERE pkg_key = 1") == 2)
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 2)
    }

    @Test func packageIsForgottenByAppleEvenWhenOurDatabaseCannotRemoveIt() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.blocked", files: ["x1"])
        try db.add("com.example.fine", files: ["y1"])
        try blockDeletes(from: "pkgs", where: "OLD.pkgid = 'com.example.blocked'", in: db)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.blocked", "com.example.fine"])

        var forgotten = [String]()
        #expect(throws: MunkiError.self) {
            try removePkgReceipts(pkgKeys: keys, updateApplePkgDB: true) { forgotten.append($0) }
        }
        #expect(forgotten == ["com.example.blocked", "com.example.fine"])
    }

    @Test func applesDatabaseIsLeftAloneWhenNotRequested() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        var forgotten = [String]()
        try removePkgReceipts(pkgKeys: keys, updateApplePkgDB: false) { forgotten.append($0) }
        #expect(forgotten.isEmpty)
    }

    @Test func failureToRemoveOrphanedPathsIsReportedAsAnError() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a1"])
        try blockDeletes(from: "paths", where: "1", in: db)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])

        var forgotten = [String]()
        do {
            try removePkgReceipts(pkgKeys: keys, updateApplePkgDB: true) { forgotten.append($0) }
            Issue.record("Expected removePkgReceipts to report the failure")
        } catch let error as MunkiError {
            #expect(error.description.contains("orphaned paths"))
        }
        // the package itself was still removed from both databases
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 0)
        #expect(forgotten == ["com.example.pkgA"])
    }

    @Test func removeReceiptDataLeavesTheDatabaseWhenAllGoesWell() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try db.add("com.example.pkgB", files: ["b"])
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgA"])
        var forgotten = [String]()
        #expect(removeReceiptData(pkgKeys: keys) { forgotten.append($0) })
        #expect(forgotten == ["com.example.pkgA"])
        #expect(FileManager.default.fileExists(atPath: db.path))
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgB"]).count == 1)
    }

    @Test func removeReceiptDataDeletesTheWholeDatabaseAfterAnyProblem() async throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.blocked", files: ["x1"])
        try db.add("com.example.fine", files: ["y1"])
        try blockDeletes(from: "pkgs", where: "OLD.pkgid = 'com.example.blocked'", in: db)
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.blocked", "com.example.fine"])
        // companion files that SQLite may leave next to the database
        for suffix in ["-wal", "-shm", "-journal"] {
            try Data("x".utf8).write(to: URL(fileURLWithPath: db.path + suffix))
        }

        var forgotten = [String]()
        #expect(removeReceiptData(pkgKeys: keys) { forgotten.append($0) } == false)

        // Apple's database was still updated for both packages
        #expect(forgotten == ["com.example.blocked", "com.example.fine"])
        // and our database is gone entirely, so the next run starts over
        for suffix in ["", "-wal", "-shm", "-journal"] {
            #expect(FileManager.default.fileExists(atPath: db.path + suffix) == false)
        }
        #expect(shouldRebuildReceiptDB())

        // ... and a new one can be built in its place
        try await rebuildReceiptDB(at: db.path) { try insertPkgDataIntoPkgDB(
            pkgdata: PkgData(timestamp: 1, pkgid: "com.example.new", version: "1.0", ppath: "", files: ["n"]),
            dbPath: $0
        ) }
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.new"]).count == 1)
    }

    @Test func removeReceiptDBDoesNothingWhenThereIsNoDatabase() throws {
        let db = try ScratchReceiptDB()
        removeReceiptDB()
        removeReceiptDB()
        #expect(FileManager.default.fileExists(atPath: db.path) == false)
    }

    @Test func removingReceiptsIgnoresKeysThatAreNotNumbers() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try removePkgReceipts(pkgKeys: ["not-a-number"], updateApplePkgDB: false)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
    }

    @Test func removingReceiptsForUnknownKeyChangesNothing() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try removePkgReceipts(pkgKeys: ["999"], updateApplePkgDB: false)
        #expect(try db.count("SELECT COUNT(*) FROM pkgs") == 1)
        #expect(try db.count("SELECT COUNT(*) FROM paths") == 1)
    }

    @Test func databaseCanBeReadWhileAnotherConnectionHoldsItOpen() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        // WAL mode allows readers alongside an open connection
        let other = try SQL3Connection(db.path)
        defer { try? other.close() }
        let statement = try SQL3Statement(connection: other, SQLString: "SELECT pkgid FROM pkgs")
        #expect(statement.step() == SQL3Status.row)
        try db.add("com.example.pkgB", files: ["b"])
        #expect(try getPkgKeysFromPkgDB(pkgids: ["com.example.pkgB"]).count == 1)
    }
}

private struct ImportFailure: Error {}

/// Part of receiptDatabaseTests, because these tests also use pkgDBPathOverride and
/// serialization only applies to tests in the same suite
extension receiptDatabaseTests {
    /// A scratch directory with a receipt database path inside it
    private final class Scratch {
        let directory: String
        let path: String

        init() throws {
            directory = (NSTemporaryDirectory() as NSString)
                .appendingPathComponent("rmpkgsRebuildTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            path = (directory as NSString).appendingPathComponent("b.receiptdb")
            pkgDBPathOverride = path
        }

        deinit {
            pkgDBPathOverride = nil
            try? FileManager.default.removeItem(atPath: directory)
        }

        var filesInDirectory: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
        }

        func pkgids() throws -> [String] {
            // (a read-only open of a WAL database fails if its -wal and -shm files don't exist)
            let conn = try SQL3Connection(path)
            defer { try? conn.close() }
            let statement = try SQL3Statement(connection: conn, SQLString: "SELECT pkgid FROM pkgs ORDER BY pkgid")
            var ids = [String]()
            while statement.step() == SQL3Status.row {
                ids.append(statement.text(column: 0))
            }
            return ids
        }
    }

    private func addPkg(_ pkgid: String, to dbPath: String) throws {
        try insertPkgDataIntoPkgDB(
            pkgdata: PkgData(timestamp: 1_700_000_000, pkgid: pkgid, version: "1.0", ppath: "", files: ["opt/\(pkgid)"]),
            dbPath: dbPath
        )
    }

    @Test func successfulRebuildReplacesTheDatabase() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { dbPath in
            try addPkg("com.example.one", to: dbPath)
            try addPkg("com.example.two", to: dbPath)
        }
        // nothing but the database is left in the directory
        // (check before reading it back, since reading a WAL database creates -shm/-wal files)
        #expect(scratch.filesInDirectory == ["b.receiptdb"])
        #expect(try scratch.pkgids() == ["com.example.one", "com.example.two"])
    }

    @Test func successfulRebuildReplacesAnOlderDatabase() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.old", to: $0) }
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.new", to: $0) }
        #expect(try scratch.pkgids() == ["com.example.new"])
    }

    @Test func failedRebuildLeavesNoDatabaseWhenThereWasNone() async throws {
        let scratch = try Scratch()
        await #expect(throws: ImportFailure.self) {
            try await rebuildReceiptDB(at: scratch.path) { dbPath in
                try addPkg("com.example.one", to: dbPath)
                throw ImportFailure()
            }
        }
        // no half-built database that would look up to date
        #expect(scratch.filesInDirectory.isEmpty)
        #expect(shouldRebuildReceiptDB())
    }

    @Test func failedRebuildLeavesNoDatabaseWhenThereWasAnOldOne() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.old", to: $0) }
        await #expect(throws: ImportFailure.self) {
            try await rebuildReceiptDB(at: scratch.path) { dbPath in
                try addPkg("com.example.partial", to: dbPath)
                throw ImportFailure()
            }
        }
        // the out-of-date database was deleted and nothing replaced it, so the next run starts over
        #expect(scratch.filesInDirectory.isEmpty)
        #expect(shouldRebuildReceiptDB())
    }

    @Test func oldDatabaseIsGoneBeforeTheNewOneIsBuilt() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.old", to: $0) }

        var oldDatabaseExistedDuringBuild = true
        var filesDuringBuild = [String]()
        try await rebuildReceiptDB(at: scratch.path) { dbPath in
            oldDatabaseExistedDuringBuild = FileManager.default.fileExists(atPath: scratch.path)
            try addPkg("com.example.new", to: dbPath)
            filesDuringBuild = scratch.filesInDirectory
        }
        // only one database at a time is on disk
        #expect(oldDatabaseExistedDuringBuild == false)
        #expect(filesDuringBuild.allSatisfy { $0.hasPrefix("b.receiptdb.building") })
        #expect(scratch.filesInDirectory == ["b.receiptdb"])
    }

    /// root can remove files from a read-only directory, so this can't fail as root
    @Test(.enabled(if: getuid() != 0))
    func oldDatabaseThatCannotBeRemovedIsAnError() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.old", to: $0) }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scratch.directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.directory) }

        var populateWasCalled = false
        await #expect(throws: MunkiError.self) {
            try await rebuildReceiptDB(at: scratch.path) { _ in populateWasCalled = true }
        }
        #expect(populateWasCalled == false)
    }

    @Test func cancelledRebuildPropagatesCancellationAndCleansUp() async throws {
        let scratch = try Scratch()
        await #expect(throws: UserCancelled.self) {
            try await rebuildReceiptDB(at: scratch.path) { dbPath in
                try addPkg("com.example.one", to: dbPath)
                throw UserCancelled()
            }
        }
        #expect(scratch.filesInDirectory.isEmpty)
    }

    @Test func leftoversFromAnInterruptedRebuildAreCleanedUp() async throws {
        let scratch = try Scratch()
        // pretend an earlier run was killed partway through
        for suffix in ["", "-wal", "-shm"] {
            try Data("junk".utf8).write(to: URL(fileURLWithPath: scratch.path + ".building" + suffix))
        }
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.one", to: $0) }
        #expect(scratch.filesInDirectory == ["b.receiptdb"])
        #expect(try scratch.pkgids() == ["com.example.one"])
    }

    @Test func logFilesOfTheOldDatabaseAreNotCarriedOver() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.old", to: $0) }
        // an old database's write-ahead log must not be replayed into the new database
        try Data("stale".utf8).write(to: URL(fileURLWithPath: scratch.path + "-wal"))
        try Data("stale".utf8).write(to: URL(fileURLWithPath: scratch.path + "-shm"))
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.new", to: $0) }
        #expect(scratch.filesInDirectory == ["b.receiptdb"])
        #expect(try scratch.pkgids() == ["com.example.new"])
    }

    @Test func rebuiltDatabaseIsInWriteAheadLogMode() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { try addPkg("com.example.one", to: $0) }
        let conn = try SQL3Connection(scratch.path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: "PRAGMA journal_mode")
        #expect(statement.step() == SQL3Status.row)
        #expect(statement.text(column: 0) == "wal")
    }

    @Test func rebuiltDatabaseWorksWithTheQueryFunctions() async throws {
        let scratch = try Scratch()
        try await rebuildReceiptDB(at: scratch.path) { dbPath in
            try addPkg("com.example.one", to: dbPath)
            try addPkg("com.example.two", to: dbPath)
        }
        let keys = try getPkgKeysFromPkgDB(pkgids: ["com.example.one"])
        #expect(try getPathsToRemove(pkgKeys: keys) == ["opt/com.example.one"])
    }
}

/// Counts how many fake listings are running at once
private final class ConcurrencyTracker {
    private let lock = NSLock()
    private var running = 0
    private(set) var maxRunning = 0
    private(set) var started = [String]()

    func begin(_ pkgid: String) {
        lock.lock()
        running += 1
        maxRunning = max(maxRunning, running)
        started.append(pkgid)
        lock.unlock()
    }

    func end() {
        lock.lock()
        running -= 1
        lock.unlock()
    }
}

private struct ListingFailure: Error {}

struct forEachFileListTests {
    private func ids(_ count: Int) -> [String] {
        return (0 ..< count).map { "p\($0)" }
    }

    /// A stand-in for getFilesForPkg that takes `milliseconds(pkgid)` to finish
    private func fakeLister(
        tracker: ConcurrencyTracker = ConcurrencyTracker(),
        milliseconds: @escaping (String) -> Int = { _ in 5 }
    ) -> (String) async throws -> [String] {
        return { pkgid in
            tracker.begin(pkgid)
            defer { tracker.end() }
            try await Task.sleep(nanoseconds: UInt64(milliseconds(pkgid)) * 1_000_000)
            return ["file-of-\(pkgid)"]
        }
    }

    @Test func handlerGetsPackagesInOriginalOrderEvenWhenLaterOnesFinishFirst() async throws {
        let pkgids = ids(10)
        // earlier packages take longer, so they finish last
        let lister = fakeLister { pkgid in (10 - (Int(pkgid.dropFirst()) ?? 0)) * 15 }
        var handled = [Int]()
        try await forEachFileList(pkgids: pkgids, maxConcurrent: 10, listFiles: lister) { index, _ in
            handled.append(index)
        }
        #expect(handled == Array(0 ..< 10))
    }

    @Test func eachPackageGetsItsOwnFiles() async throws {
        let pkgids = ids(25)
        var filesByIndex = [Int: [String]]()
        try await forEachFileList(pkgids: pkgids, maxConcurrent: 4, listFiles: fakeLister()) { index, files in
            filesByIndex[index] = files
        }
        #expect(filesByIndex.count == 25)
        for index in 0 ..< 25 {
            #expect(filesByIndex[index] == ["file-of-p\(index)"])
        }
    }

    @Test func neverRunsMoreListingsThanTheLimit() async throws {
        let tracker = ConcurrencyTracker()
        try await forEachFileList(
            pkgids: ids(30), maxConcurrent: 3, listFiles: fakeLister(tracker: tracker) { _ in 20 }
        ) { _, _ in }
        #expect(tracker.maxRunning <= 3)
    }

    @Test func runsSeveralListingsAtTheSameTime() async throws {
        let tracker = ConcurrencyTracker()
        try await forEachFileList(
            pkgids: ids(8), maxConcurrent: 4, listFiles: fakeLister(tracker: tracker) { _ in 50 }
        ) { _, _ in }
        #expect(tracker.maxRunning >= 2)
    }

    @Test func limitOfOneRunsOneAtATime() async throws {
        let tracker = ConcurrencyTracker()
        try await forEachFileList(
            pkgids: ids(6), maxConcurrent: 1, listFiles: fakeLister(tracker: tracker) { _ in 5 }
        ) { _, _ in }
        #expect(tracker.maxRunning == 1)
    }

    @Test func limitBelowOneIsTreatedAsOne() async throws {
        var handled = 0
        try await forEachFileList(pkgids: ids(4), maxConcurrent: 0, listFiles: fakeLister()) { _, _ in
            handled += 1
        }
        #expect(handled == 4)
    }

    @Test func fewerPackagesThanTheLimitWork() async throws {
        var handled = [Int]()
        try await forEachFileList(pkgids: ids(2), maxConcurrent: 6, listFiles: fakeLister()) { index, _ in
            handled.append(index)
        }
        #expect(handled == [0, 1])
    }

    @Test func noPackagesMeansNothingHappens() async throws {
        let tracker = ConcurrencyTracker()
        try await forEachFileList(pkgids: [], listFiles: fakeLister(tracker: tracker)) { _, _ in
            Issue.record("handle should not be called")
        }
        #expect(tracker.started.isEmpty)
    }

    @Test func aFailedListingIsThrown() async throws {
        let failing: (String) async throws -> [String] = { pkgid in
            if pkgid == "p5" {
                throw ListingFailure()
            }
            try await Task.sleep(nanoseconds: 5_000_000)
            return ["file-of-\(pkgid)"]
        }
        await #expect(throws: ListingFailure.self) {
            try await forEachFileList(pkgids: ids(12), maxConcurrent: 3, listFiles: failing) { _, _ in }
        }
    }

    @Test func aFailedHandlerIsThrownAndNothingLaterIsHandled() async throws {
        var handled = [Int]()
        await #expect(throws: UserCancelled.self) {
            try await forEachFileList(pkgids: ids(12), maxConcurrent: 3, listFiles: fakeLister()) { index, _ in
                handled.append(index)
                if index == 2 {
                    throw UserCancelled()
                }
            }
        }
        #expect(handled == [0, 1, 2])
    }
}

extension receiptDatabaseTests {
    @Test func idsThatAreNotInTheDatabaseAreReportedMissing() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        try db.add("com.example.pkgB", files: ["b"])
        let missing = try pkgIdsMissingFromPkgDB(["com.example.pkgA", "com.example.gone", "com.example.pkgB", "com.example.alsogone"])
        #expect(missing == ["com.example.gone", "com.example.alsogone"])
    }

    @Test func nothingIsMissingWhenAllIdsAreInTheDatabase() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try pkgIdsMissingFromPkgDB(["com.example.pkgA"]).isEmpty)
        #expect(try pkgIdsMissingFromPkgDB([]).isEmpty)
    }

    @Test func aMissingIdListedTwiceIsReportedOnce() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try pkgIdsMissingFromPkgDB(["com.example.gone", "com.example.pkgA", "com.example.gone"]) == ["com.example.gone"])
    }

    @Test func idsAreMatchedExactly() throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["a"])
        #expect(try pkgIdsMissingFromPkgDB(["COM.EXAMPLE.PKGA", "com.example.pkg", "com.example.pkgA "]).count == 3)
        // and an id that looks like SQL is just a name that isn't there
        #expect(try pkgIdsMissingFromPkgDB(["x' OR '1'='1"]) == ["x' OR '1'='1"])
    }

    @Test func aMissingIdIsNotAnErrorWhenAnotherIdIsInTheDatabase() async throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["usr/local/a"])
        // (a dry run, so nothing is removed)
        let result = await removePackages(["com.example.pkgA", "com.example.gone"], listFiles: true)
        #expect(result == 0)
    }

    @Test func allIdsMissingIsStillAnError() async throws {
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["usr/local/a"])
        #expect(await removePackages(["com.example.gone"], listFiles: true) == -4)
    }

    @Test func onlyARealRemovalRemovesTheReceiptWhenThereAreNoFilesToRemove() async throws {
        // the packages share their only file, so there's nothing to remove when just one is removed
        let db = try ScratchReceiptDB()
        try db.add("com.example.pkgA", files: ["usr/local/shared"])
        try db.add("com.example.pkgB", files: ["usr/local/shared"])
        for (listFiles, noRemoveReceipts) in [(true, false), (false, true)] {
            _ = await removePackages(["com.example.pkgA"], listFiles: listFiles, noRemoveReceipts: noRemoveReceipts, noUpdateApplePkgDB: true)
            #expect(try pkgIdsMissingFromPkgDB(["com.example.pkgA"]).isEmpty, "listFiles: \(listFiles), noRemoveReceipts: \(noRemoveReceipts)")
        }
        #expect(await removePackages(["com.example.pkgA"], noUpdateApplePkgDB: true) == 0)
        #expect(try pkgIdsMissingFromPkgDB(["com.example.pkgA", "com.example.pkgB"]) == ["com.example.pkgA"])
    }
}
