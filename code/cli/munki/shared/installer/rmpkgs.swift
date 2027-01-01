//
//  rmpkgs.swift
//  munki
//
//  Created by Greg Neagle on 7/17/24.
//  Copyright 2024-2027 The Munki Project. All rights reserved.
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

private let display = DisplayAndLog(logname: "removepackages.log")

/*
 #################################################################
 # our package db schema -- a subset of Apple's schema in Leopard
 #
 # 2024-07-17 Notes:
 #     This could almost certainly be further simplified, as the only
 #     used/useful things currently stored in the pkgs_paths table
 #     are pkg_key and path_key -- uid, gid, and perms are unused.
 #     The pkgs table could probably also be simplified; for our needs
 #     we don't need timestamp, owner, version, replaces, or even
 #     (I think) pkgname
 #     Our needs are really limited to finding all the paths that a
 #     given pkgid installs that are not installed by any other pkgid.
 #
 # CREATE TABLE paths (path_key INTEGER PRIMARY KEY AUTOINCREMENT,
 #                     path VARCHAR NOT NULL UNIQUE )
 # CREATE TABLE pkgs (pkg_key INTEGER PRIMARY KEY AUTOINCREMENT,
 #                    timestamp INTEGER NOT NULL,
 #                    owner INTEGER NOT NULL,
 #                    pkgid VARCHAR NOT NULL,
 #                    vers VARCHAR NOT NULL,
 #                    ppath VARCHAR NOT NULL,
 #                    pkgname VARCHAR NOT NULL,
 #                    replaces INTEGER )
 # CREATE TABLE pkgs_paths (pkg_key INTEGER NOT NULL,
 #                          path_key INTEGER NOT NULL,
 #                          uid INTEGER,
 #                          gid INTEGER,
 #                          perms INTEGER )
 #################################################################
 */

/// If set, the package DB is kept here instead of in the Managed Installs directory.
/// Only tests should set this.
var pkgDBPathOverride: String?

/// Returns path to our package DB
func pkgDBPath() -> String {
    return pkgDBPathOverride ?? managedInstallsDir(subpath: "b.receiptdb")
}

/// Checks to see if our internal package (receipt) DB should be rebuilt.
func shouldRebuildReceiptDB() -> Bool {
    let dbPath = pkgDBPath()
    let filemanager = FileManager.default
    if !filemanager.fileExists(atPath: dbPath) {
        return true
    }
    // has anything been installed since we built our database?
    let installHistoryPath = "/Library/Receipts/InstallHistory.plist"
    if filemanager.fileExists(atPath: installHistoryPath) {
        var installHistoryModDate = Date()
        var pkgDBModDate = Date.distantPast
        if let attributes = try? filemanager.attributesOfItem(atPath: installHistoryPath) {
            installHistoryModDate = (attributes as NSDictionary).fileModificationDate() ?? Date()
        }
        if let attributes = try? filemanager.attributesOfItem(atPath: dbPath) {
            pkgDBModDate = (attributes as NSDictionary).fileModificationDate() ?? Date.distantPast
        }
        return installHistoryModDate > pkgDBModDate
    }
    // /Library/Receipts/InstallHistory.plist doesn't exist!
    // better just rebuild the db since we don't know how accurate it is
    return true
}

/// Creates the tables needed for our internal package database.
func createReceiptDBTables(_ conn: SQL3Connection) throws {
    try conn.execute("""
    CREATE TABLE paths
        (path_key INTEGER PRIMARY KEY AUTOINCREMENT,
         path VARCHAR NOT NULL UNIQUE )
    """)
    try conn.execute("""
    CREATE TABLE pkgs
        (pkg_key INTEGER PRIMARY KEY AUTOINCREMENT,
         timestamp INTEGER NOT NULL,
         owner INTEGER NOT NULL,
         pkgid VARCHAR NOT NULL,
         vers VARCHAR NOT NULL,
         ppath VARCHAR NOT NULL,
         pkgname VARCHAR NOT NULL,
         replaces INTEGER )
    """)
    try conn.execute("""
    CREATE TABLE pkgs_paths
        (pkg_key INTEGER NOT NULL,
         path_key INTEGER NOT NULL,
         uid INTEGER,
         gid INTEGER,
         perms INTEGER )
    """)
}

struct PkgData {
    var timestamp: Int = 0
    var owner: Int = 0
    var pkgid: String
    var version: String
    var ppath: String
    var files: [String] = []
}

/// Inserts a pkg row into the db, returns rowid
/// (which should be an alias for the integer primary key "pkg_key")
func insertPkgDataIntoPkgDB(pkgdata: PkgData, dbPath: String = pkgDBPath()) throws {
    let connection = try SQL3Connection(dbPath)
    try connection.execute("PRAGMA journal_mode = WAL;")
    try connection.execute("PRAGMA synchronous = normal;")
    try connection.execute("BEGIN TRANSACTION")
    let statementString = "INSERT INTO pkgs (timestamp, owner, pkgid, vers, ppath, pkgname) values (?, ?, ?, ?, ?, ?)"
    let statement = try SQL3Statement(connection: connection)
    try statement.prepare(statementString)
    try statement.bindInt64(pkgdata.timestamp, position: 1)
    try statement.bindInt64(pkgdata.owner, position: 2)
    try statement.bindText(pkgdata.pkgid, position: 3)
    try statement.bindText(pkgdata.version, position: 4)
    try statement.bindText(pkgdata.ppath, position: 5)
    try statement.bindText(pkgdata.pkgid, position: 6)
    if statement.step() != SQL3Status.done {
        throw MunkiError("Could not insert pkg data into db: \(connection.errorMessage())")
    }
    let pkgKey = connection.lastrowid()
    try statement.finalize()
    try insertFileInfoIntoPkgDB(connection: connection, pkgKey: pkgKey, pkgdata: pkgdata)
    try connection.execute("END TRANSACTION")
    try connection.close()
}

/// Inserts info into paths and pkg_paths tables
func insertFileInfoIntoPkgDB(
    connection: SQL3Connection, pkgKey: Int64, pkgdata: PkgData
) throws {
    let pathsQuery = try SQL3Statement(
        connection: connection,
        SQLString: "SELECT path_key FROM paths WHERE path = ?"
    )
    let pathsInsert = try SQL3Statement(
        connection: connection,
        SQLString: "INSERT INTO paths (path) values (?)"
    )
    let pkgsPathsInsert = try SQL3Statement(
        connection: connection,
        SQLString: "INSERT INTO pkgs_paths (pkg_key, path_key, uid, gid, perms) values (?, ?, ?, ?, ?)"
    )
    let perms = "0000"
    let uid = 0
    let gid = 0
    for file in pkgdata.files {
        if file.isEmpty {
            continue
        }
        var path = file
        if !pkgdata.ppath.isEmpty {
            // prepend ppath
            path = (pkgdata.ppath as NSString).appendingPathComponent(path)
        }
        var pathKey = Int64(0)
        try pathsQuery.reset()
        try pathsQuery.bindText(path, position: 1)
        let lookupResult = pathsQuery.step()
        if lookupResult == SQL3Status.row {
            // we found it
            pathKey = pathsQuery.int64(column: 0)
        } else if lookupResult == SQL3Status.done {
            // not there; need to insert the path
            try pathsInsert.reset()
            try pathsInsert.bindText(path, position: 1)
            if pathsInsert.step() != SQL3Status.done {
                throw MunkiError("Could not insert path data into db: \(connection.errorMessage())")
            }
            pathKey = connection.lastrowid()
        } else {
            // a failed lookup is not the same as "not found"
            throw MunkiError("Could not look up path in db: \(connection.errorMessage())")
        }
        // now insert into pkgs_paths table
        try pkgsPathsInsert.reset()
        try pkgsPathsInsert.bindInt64(Int(pkgKey), position: 1)
        try pkgsPathsInsert.bindInt64(Int(pathKey), position: 2)
        try pkgsPathsInsert.bindInt64(uid, position: 3)
        try pkgsPathsInsert.bindInt64(gid, position: 4)
        try pkgsPathsInsert.bindText(perms, position: 5)
        if pkgsPathsInsert.step() != SQL3Status.done {
            throw MunkiError("Could not insert pkgs_path data into db: \(connection.errorMessage())")
        }
    }
}

/// Given a plist generated by `pkgutil --pkg-info-plist`,
/// returns a PkgData structure
func getPkgMetaData(_ pkg: PlistDict) throws -> PkgData {
    var timestamp = 0
    var version = "0"
    var ppath = ""

    guard let pkgid = pkg["pkgid"] as? String else {
        // something terribly wrong
        throw MunkiError("Could not parse expected info data from pkgutil")
    }
    if let pkgVersion = pkg["pkg-version"] as? String {
        version = pkgVersion
    }
    if let installTime = pkg["install-time"] as? Int {
        timestamp = installTime
    }
    if let installLocation = pkg["install-location"] as? String {
        ppath = installLocation
        if ppath.hasPrefix("./") {
            ppath.removeFirst(2)
        }
        if ppath.hasSuffix("/") {
            ppath.removeLast()
        }
    }
    return PkgData(
        timestamp: timestamp, pkgid: pkgid, version: version, ppath: ppath
    )
}

/// Uses lsbom to get a list of files for pkgid
func getBomFilesForPkg(_ pkgid: String) -> [String]? {
    let bomPath = "/private/var/db/receipts/\(pkgid).bom"
    if !pathExists(bomPath) {
        return nil
    }
    let result = runCLI(
        "/usr/bin/lsbom", arguments: ["-s", bomPath]
    )
    // if we may not have got the whole list, don't trust it; the caller will fall back to pkgutil
    if result.exitcode != 0 || !result.outputComplete {
        return nil
    }
    var filelist = result.output.components(separatedBy: "\n").filter { !$0.isEmpty && $0 != "." }
    for i in 0 ..< filelist.count {
        if filelist[i].hasPrefix("./") {
            filelist[i].removeFirst(2)
        }
    }
    return filelist
}

/// Returns a list of files installed by pkg
func getFilesForPkg(_ pkgid: String) async throws -> [String] {
    if !pkgid.hasPrefix("com.apple."),
       // try to use lsbom to get the list of files
       // (this is faster than using pkgutil)
       let bomFileList = getBomFilesForPkg(pkgid)
    {
        return bomFileList
    }
    // use pkgutil to get the list of files
    let result = try await runCliAsync("/usr/sbin/pkgutil", arguments: ["--files", pkgid], timeout: 10)
    if result.exitcode != 0 {
        throw MunkiError(
            "Error calling pkgutil to get list of files for \(pkgid): \(result.error)"
        )
    }
    // A truncated list would make this package look like it owns fewer files than it does
    if !result.outputComplete {
        throw MunkiError("Could not read the complete list of files for \(pkgid) from pkgutil")
    }
    return result.output.components(separatedBy: "\n").filter { !$0.isEmpty }
}

/// How many packages' file lists we ask for at the same time
let MAX_CONCURRENT_FILE_LISTINGS = 6

/// Gets the list of files for each package, a few packages at a time, because most of the
/// time is spent waiting on lsbom and pkgutil. `handle` is called, one package at a time, with
/// each package's index and files, in the order of `pkgids` (no matter which finishes first).
/// If listing any package fails, or `handle` throws, the error is thrown and the
/// listings still running are cancelled.
func forEachFileList(
    pkgids: [String],
    maxConcurrent: Int = MAX_CONCURRENT_FILE_LISTINGS,
    listFiles: @escaping (String) async throws -> [String] = getFilesForPkg,
    handle: (Int, [String]) async throws -> Void
) async throws {
    if pkgids.isEmpty {
        return
    }
    let limit = max(1, maxConcurrent)
    try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
        var nextToStart = 0
        func startNext() {
            let index = nextToStart
            nextToStart += 1
            let pkgid = pkgids[index]
            group.addTask { try await (index, listFiles(pkgid)) }
        }
        while nextToStart < min(limit, pkgids.count) {
            startNext()
        }
        // lists that have arrived but aren't next in line yet
        var waiting = [Int: [String]]()
        var nextToHandle = 0
        for try await (index, files) in group {
            waiting[index] = files
            if nextToStart < pkgids.count {
                startNext()
            }
            while let ready = waiting.removeValue(forKey: nextToHandle) {
                try await handle(nextToHandle, ready)
                nextToHandle += 1
            }
        }
    }
}

/// Imports package data from pkgutil into the package database at `dbPath`.
///
/// This deliberately fails closed: if any one package can't be imported (for example, pkgutil
/// can't list its files), the whole import fails, and so does removePackages(). We don't skip
/// the package and carry on, because getPathsToRemove() treats a path as removable when no
/// other package in the database lists it. A database missing a package could therefore get
/// files that package also installed deleted out from under it. The error names the package
/// that couldn't be imported, so the problem can be found and fixed.
func importFromPkgutil(dbPath: String = pkgDBPath()) async throws {
    var pkglist = [PlistDict]()
    // get info plists about all installed pkgs
    let results = await runCliAsync(
        "/usr/sbin/pkgutil", arguments: ["--regexp", "--pkg-info-plist", ".*"]
    )
    if results.exitcode != 0 {
        throw MunkiError("Error calling pkgutil to get info plists for all packages: \(results.error)")
    }
    // output is multiple XML-formatted plists, concatenated
    // iterate through the output, processing each plist
    var out = results.output
    while !out.isEmpty {
        let (pliststr, tempOut) = parseFirstPlist(fromString: out)
        out = tempOut
        if pliststr.isEmpty {
            break
        }
        if let plist = try? readPlist(fromString: pliststr) as? PlistDict,
           plist["pkgid"] as? String != nil,
           plist["pkg-version"] as? String != nil
        {
            pkglist.append(plist)
        }
    }
    // import each package into the receipt database. Getting the files for several packages
    // at once is much faster; the database is written to one package at a time, in order.
    let pkgMetaData = try pkglist.map { try getPkgMetaData($0) }
    let pkgCount = pkgMetaData.count
    var current = 0
    displayPercentDone(current: current, maximum: pkgCount)
    try await forEachFileList(pkgids: pkgMetaData.map(\.pkgid)) { index, files in
        if stopRequested() {
            throw UserCancelled()
        }
        current += 1
        var pkgdata = pkgMetaData[index]
        pkgdata.files = files
        display.detail("Importing \(pkgdata.pkgid)...")
        try insertPkgDataIntoPkgDB(pkgdata: pkgdata, dbPath: dbPath)
        displayPercentDone(current: current, maximum: pkgCount)
    }
}

/// Builds or rebuilds our internal package database.
func initReceiptDB(forcerebuild: Bool = false) async throws {
    if !shouldRebuildReceiptDB(), !forcerebuild {
        // we'll use existing db
        return
    }

    display.minorStatus("Gathering information on installed packages")
    try await rebuildReceiptDB(at: pkgDBPath()) { try await importFromPkgutil(dbPath: $0) }
}

/// Builds a new receipt database at `path`, replacing any existing (out-of-date or damaged) one.
///
/// Any existing database is deleted first, so we never need room for two copies. The new
/// database is then built in a temporary file next to `path`; `populate` is given that file's
/// path and fills it in. Only when it is complete is it renamed into place. If `populate` fails
/// or is cancelled, or we are interrupted, no database is left at `path` (and no partial one),
/// so the next call builds from scratch. That matters because shouldRebuildReceiptDB() trusts a
/// database that is newer than the install history, and a half-built one would look new.
/// Trusting a database that's missing packages would mean treating files as unshared when
/// another (unimported) package also installed them.
///
/// Note: this doesn't guard against two rebuilds running at the same time. Both would use the
/// same temporary file, and the second would delete the first's work in progress. That's not a
/// concern today: managedsoftwareupdate calls removePackages() in-process, one item at a time,
/// and it's unlikely that an admin runs the removepackages tool at the same moment.
/// If concurrent use ever becomes realistic, a lock file would be needed.
func rebuildReceiptDB(at path: String, populate: (String) async throws -> Void) async throws {
    let filemanager = FileManager.default
    let tmpPath = path + ".building"
    func removeFiles(at basePath: String, suffixes: [String]) {
        for suffix in suffixes {
            try? filemanager.removeItem(atPath: basePath + suffix)
        }
    }
    // leftovers from an earlier attempt that didn't finish
    removeFiles(at: tmpPath, suffixes: ["", "-wal", "-shm", "-journal"])
    defer { removeFiles(at: tmpPath, suffixes: ["", "-wal", "-shm", "-journal"]) }

    // Remove the old database first. The log files go too, so they can't be applied to the new one.
    removeFiles(at: path, suffixes: ["-wal", "-shm", "-journal"])
    if filemanager.fileExists(atPath: path) {
        do {
            try filemanager.removeItem(atPath: path)
        } catch {
            throw MunkiError("Could not remove out-of-date receipt database: \(error)")
        }
    }

    let conn = try SQL3Connection(tmpPath)
    try conn.execute("PRAGMA journal_mode = WAL;")
    try conn.execute("PRAGMA synchronous = normal;")
    try createReceiptDBTables(conn)
    try conn.close()

    try await populate(tmpPath)

    // make sure everything is in the main database file, not just the write-ahead log
    let checkpointConn = try SQL3Connection(tmpPath)
    try checkpointConn.execute("PRAGMA wal_checkpoint(TRUNCATE);")
    try checkpointConn.close()

    // the new database only ever appears at `path` complete
    if rename(tmpPath, path) != 0 {
        throw MunkiError("Could not move new receipt database into place: \(String(cString: strerror(errno)))")
    }
}

/// Returns the placeholders for a list of `count` values to be used in a SQL "IN" clause,
/// like "(?1, ?2, ?3)". The values are bound to the statement by position, starting at 1,
/// so they never have to be quoted or escaped, and the same list can be used more than once
/// in a query without binding the values again.
func placeholderList(count: Int) -> String {
    return "(" + (0 ..< count).map { "?\($0 + 1)" }.joined(separator: ", ") + ")"
}

/// Returns the text in the first column of every row the statement returns.
/// Throws if reading stops because of an error instead of because there are no more rows;
/// a partial list could be mistaken for the complete answer.
private func firstColumnOfEveryRow(of query: SQL3Statement, connection: SQL3Connection) throws -> [String] {
    var values = [String]()
    while true {
        let result = query.step()
        if result == SQL3Status.row {
            values.append(query.text(column: 0))
        } else if result == SQL3Status.done {
            return values
        } else {
            throw MunkiError("Error reading from internal database: \(connection.errorMessage())")
        }
    }
}

/// Given a list of package ids, returns
/// a list of pkg_keys from the pkgs table in our database.
func getPkgKeysFromPkgDB(pkgids: [String]) throws -> [String] {
    let sqlString = "SELECT pkg_key FROM pkgs WHERE pkgid IN " + placeholderList(count: pkgids.count)
    let connection = try SQL3Connection(pkgDBPath())
    let query = try SQL3Statement(connection: connection, SQLString: sqlString)
    for (index, pkgid) in pkgids.enumerated() {
        try query.bindText(pkgid, position: Int32(index + 1))
    }
    return try firstColumnOfEveryRow(of: query, connection: connection)
}

/// Returns the package ids, from `pkgids`, that aren't in our database, each one once and in the
/// order given. (A package can be missing because it was already removed, or never installed.)
func pkgIdsMissingFromPkgDB(_ pkgids: [String]) throws -> [String] {
    if pkgids.isEmpty {
        return []
    }
    let sqlString = "SELECT pkgid FROM pkgs WHERE pkgid IN " + placeholderList(count: pkgids.count)
    let connection = try SQL3Connection(pkgDBPath())
    let query = try SQL3Statement(connection: connection, SQLString: sqlString)
    for (index, pkgid) in pkgids.enumerated() {
        try query.bindText(pkgid, position: Int32(index + 1))
    }
    let knownPkgIds = try Set(firstColumnOfEveryRow(of: query, connection: connection))
    var seen = Set<String>()
    return pkgids.filter { !knownPkgIds.contains($0) && seen.insert($0).inserted }
}

/// Queries our database for paths to remove.
func getPathsToRemove(pkgKeys: [String]) throws -> [String] {
    // keys that aren't numbers can't match anything in the database
    let numericKeys = pkgKeys.compactMap { Int($0) }
    let keyList = placeholderList(count: numericKeys.count)
    let selectedPkgs = "SELECT DISTINCT path_key FROM pkgs_paths WHERE pkg_key IN " + keyList
    let otherPkgs = "SELECT DISTINCT path_key FROM pkgs_paths WHERE pkg_key NOT IN " + keyList
    let combinedQuerySQL = """
        SELECT path FROM paths WHERE (
            path_key IN (\(selectedPkgs)) AND path_key NOT IN (\(otherPkgs)))
    """

    let connection = try SQL3Connection(pkgDBPath())
    let query = try SQL3Statement(connection: connection, SQLString: combinedQuerySQL)
    for (index, key) in numericKeys.enumerated() {
        try query.bindInt64(key, position: Int32(index + 1))
    }
    return try firstColumnOfEveryRow(of: query, connection: connection)
}

/// Deletes the rows with the given pkg_key from one of our tables
private func deleteRows(from table: String, pkgKey: Int, connection: SQL3Connection) throws {
    let statement = try SQL3Statement(
        connection: connection,
        SQLString: "DELETE FROM \(table) WHERE pkg_key = ?"
    )
    try statement.bindInt64(pkgKey, position: 1)
    if statement.step() != SQL3Status.done {
        throw MunkiError("Could not delete pkg_key \(pkgKey) from \(table): \(connection.errorMessage())")
    }
}

/// Removes a package's data from the pkgs_paths and pkgs tables.
/// Either both are removed or, if there's an error, neither is.
func deletePkgKeyFromDB(connection: SQL3Connection, pkgKey: Int) throws {
    // a savepoint (unlike BEGIN) is safe even if the caller already has a transaction open
    try connection.execute("SAVEPOINT delete_pkg_key")
    do {
        try deleteRows(from: "pkgs_paths", pkgKey: pkgKey, connection: connection)
        try deleteRows(from: "pkgs", pkgKey: pkgKey, connection: connection)
    } catch {
        try? connection.execute("ROLLBACK TO delete_pkg_key")
        try? connection.execute("RELEASE delete_pkg_key")
        throw error
    }
    try connection.execute("RELEASE delete_pkg_key")
}

/// Removes info about pkgid from Apple's pkgutil database
func forgetPkgFromAppleDB(_ pkgid: String) {
    let result = runCLI("/usr/sbin/pkgutil", arguments: ["--forget", pkgid])
    if result.exitcode == 0 {
        if !result.output.isEmpty {
            display.detail(result.output)
        }
    } else {
        display.warning("pkgutil --forget for \(pkgid) returned an error: \(result.error)")
    }
}

/// Removes receipt data from our internal package database,
/// and optionally Apple's package database.
/// Every package is also removed from Apple's database, even if we can't remove it from ours.
/// If anything can't be removed from our database, the other work is still done,
/// and an error listing the problems is thrown at the end.
/// - Parameter forget: removes a package from Apple's database; tests can replace this
func removePkgReceipts(
    pkgKeys: [String],
    updateApplePkgDB: Bool = true,
    forget: (String) -> Void = forgetPkgFromAppleDB
) throws {
    let taskCount = pkgKeys.count

    display.minorStatus("Removing receipt info")
    displayPercentDone(current: 0, maximum: taskCount)
    var taskIndex = 0
    var failures = [String]()
    let connection = try SQL3Connection(pkgDBPath())

    for pkgKey in pkgKeys {
        taskIndex += 1
        defer { displayPercentDone(current: taskIndex, maximum: taskCount) }
        guard let intPkgKey = Int(pkgKey) else {
            continue
        }
        let query = try SQL3Statement(
            connection: connection,
            SQLString: "SELECT pkgid FROM pkgs WHERE pkg_key = ?"
        )
        try query.bindInt64(intPkgKey, position: 1)
        let queryResult = query.step()
        if queryResult == SQL3Status.row {
            let pkgid = query.text(column: 0)
            display.detail("Removing package data from internal database...")
            do {
                try deletePkgKeyFromDB(connection: connection, pkgKey: intPkgKey)
            } catch {
                display.error("Could not remove receipt data for \(pkgid) from internal database: \(error)")
                failures.append(pkgid)
            }
            // The package is gone, so forget it even if we couldn't update our own database
            if updateApplePkgDB {
                forget(pkgid)
            }
        } else if queryResult != SQL3Status.done {
            display.error("Could not look up pkg_key \(pkgKey) in internal database: \(connection.errorMessage())")
            failures.append("pkg_key \(pkgKey)")
        }
    }
    // now remove orphaned paths from DB
    let statement = try SQL3Statement(
        connection: connection,
        SQLString: "DELETE FROM paths WHERE path_key NOT IN (SELECT DISTINCT path_key FROM pkgs_paths)"
    )
    if statement.step() != SQL3Status.done {
        display.error("Could not remove orphaned paths from internal database: \(connection.errorMessage())")
        failures.append("orphaned paths")
    }
    displayPercentDone(current: taskCount, maximum: taskCount)
    if !failures.isEmpty {
        throw MunkiError("Could not remove receipt data for: \(failures.joined(separator: ", "))")
    }
}

/// Deletes our internal package database and its log files.
/// shouldRebuildReceiptDB() is true when the database is missing, so the next call to
/// removePackages builds a new one.
func removeReceiptDB() {
    let filemanager = FileManager.default
    let dbPath = pkgDBPath()
    for suffix in ["", "-wal", "-shm", "-journal"] {
        let path = dbPath + suffix
        if filemanager.fileExists(atPath: path) {
            do {
                try filemanager.removeItem(atPath: path)
            } catch {
                display.warning("Could not remove \(path): \(error)")
            }
        }
    }
}

/// Removes receipt data for the packages from our internal package database, and optionally
/// from Apple's. If there are any problems with our database, we can't trust what is left in
/// it, so it is deleted and will be rebuilt the next time it's needed.
/// Returns true if all the receipt data was removed without problems.
@discardableResult
func removeReceiptData(
    pkgKeys: [String],
    updateApplePkgDB: Bool = true,
    forget: (String) -> Void = forgetPkgFromAppleDB
) -> Bool {
    do {
        try removePkgReceipts(pkgKeys: pkgKeys, updateApplePkgDB: updateApplePkgDB, forget: forget)
        return true
    } catch {
        display.error("Failed to remove pkg receipts: \(error)")
        display.warning("Discarding the internal package database; it will be rebuilt when it's next needed.")
        removeReceiptDB()
        return false
    }
}

/// Check the path to see if it's inside a bundle.
func pathIsInsideBundle(_ path: String) -> Bool {
    var currentPath = path
    while currentPath.count > 1 {
        if pathIsBundle(currentPath) {
            return true
        }
        // chop off last item in path
        currentPath = (currentPath as NSString).deletingLastPathComponent
    }
    // if we get here, we didn't find a bundle path
    return false
}

/// Attempts to remove all the paths in the pathsToRemove list
func removeFilesystemItems(pathsToRemove: [String], forceDeleteBundles: Bool) {
    var removalErrors = [String]()
    let itemCount = pathsToRemove.count
    display.majorStatus("Removing \(itemCount) filesystem items")
    let filemanager = FileManager.default

    func removeItemOrRecordError(_ item: String) {
        do {
            try filemanager.removeItem(atPath: item)
        } catch {
            let msg = "Couldn't remove item \(item): \(error)"
            display.error(msg)
            removalErrors.append(msg)
        }
    }

    var itemIndex = 0
    displayPercentDone(current: itemIndex, maximum: itemCount)
    for item in pathsToRemove.sorted().reversed() {
        itemIndex += 1
        if itemIndex % 100 == 0 {
            displayPercentDone(current: itemIndex, maximum: itemCount)
        }
        let pathToRemove = "/" + item
        // Check existence without following symlinks
        guard let filetype = fileType(pathToRemove) else {
            display.debug("\(pathToRemove) does not exist")
            continue
        }
        if filetype == .typeRegular || filetype == .typeSymbolicLink {
            display.detail("Removing: \(pathToRemove)")
            removeItemOrRecordError(pathToRemove)
            continue
        }
        if filetype != .typeDirectory {
            // filetype we don't know how to handle
            let msg = "Couldn't remove item \(item): unsupported filesystem type"
            display.error(msg)
            removalErrors.append(msg)
            continue
        }
        // it must be a directory
        var dirContents = [String]()
        do {
            dirContents = try filemanager.contentsOfDirectory(atPath: pathToRemove)
        } catch {
            let msg = "Couldn't get contents of directory \(item): \(error)"
            display.error(msg)
            removalErrors.append(msg)
            continue
        }
        if dirContents.isEmpty || dirContents == [".DS_Store"] {
            // directory is empty, so remove it
            // If there's only a .DS_Store file we'll consider it empty
            removeItemOrRecordError(pathToRemove)
            continue
        }
        // the directory is marked for deletion but isn't empty.
        // if so directed, if it's a bundle (like .app), we should
        // remove it anyway - no use having a broken bundle hanging
        // around
        if forceDeleteBundles, pathIsBundle(pathToRemove) {
            removeItemOrRecordError(pathToRemove)
        } else {
            // if this path is inside a bundle, and we've been
            // directed to force remove bundles,
            // we don't need to warn because it's going to be
            // removed with the bundle.
            // Otherwise, we should warn about non-empty
            // directories.
            if !forceDeleteBundles || !pathIsInsideBundle(pathToRemove) {
                let msg = "Did not remove \(pathToRemove) because it is not empty."
                display.error(msg)
                removalErrors.append(msg)
            }
        }
    }
    if !removalErrors.isEmpty {
        display.info("---------------------------------------------------")
        display.info("There were problems removing some filesystem items.")
        display.info("---------------------------------------------------")
        display.info(removalErrors.joined(separator: "\n"))
    }
}

/// Our main function, called to remove items based on receipt info.
/// if listFiles is true, this is a dry run
func removePackages(
    _ pkgids: [String],
    forceDeleteBundles: Bool = false,
    listFiles: Bool = false,
    rebuildPkgDB: Bool = false,
    noRemoveReceipts: Bool = false,
    noUpdateApplePkgDB: Bool = false
) async -> Int {
    if pkgids.isEmpty {
        display.error("You must specify at least one package to remove!")
        return -2
    }

    let MAX_LOGFILE_SIZE = 1_000_000
    // rotate our removepackages log if it's getting too big
    display.rotate(ifLargerThan: MAX_LOGFILE_SIZE)

    do {
        try await initReceiptDB(forcerebuild: rebuildPkgDB)
    } catch _ as UserCancelled {
        return -128
    } catch {
        display.error("Could not initialize receipt database: \(error)")
        return -3
    }
    var pkgKeys = [String]()
    do {
        pkgKeys = try getPkgKeysFromPkgDB(pkgids: pkgids)
        // not an error: the package may have been removed already
        for missingPkgId in try pkgIdsMissingFromPkgDB(pkgids) {
            display.warning("There is no receipt for \(missingPkgId) in the package database; it may already be removed.")
        }
        if pkgKeys.isEmpty {
            throw MunkiError("No matching pkgs found in database for \(pkgids)")
        }
    } catch {
        display.error("Error retrieving pkg keys: \(error)")
        return -4
    }
    if stopRequested() {
        return -128
    }
    var pathsToRemove = [String]()
    do {
        display.minorStatus("Determining which filesystem items to remove")
        if display.munkistatusoutput {
            munkiStatusPercent(-1)
        }
        pathsToRemove = try getPathsToRemove(pkgKeys: pkgKeys)
    } catch {
        display.error("Error getting paths to remove: \(error)")
        return -4
    }
    if pathsToRemove.isEmpty {
        display.minorStatus("Nothing to remove.")
    } else if listFiles {
        // only print the paths to be removed; don't actually remove them
        print("The following filesystem items would be removed:")
        for path in pathsToRemove.sorted() {
            print("    /" + path)
        }
    } else {
        if display.munkistatusoutput {
            munkiStatusDisableStopButton()
        }
        removeFilesystemItems(
            pathsToRemove: pathsToRemove, forceDeleteBundles: forceDeleteBundles
        )
    }
    // remove receipts even if there were no files to remove (all shared with other packages, or an empty payload)
    if !listFiles {
        if !noRemoveReceipts {
            removeReceiptData(pkgKeys: pkgKeys, updateApplePkgDB: !noUpdateApplePkgDB)
        }
        if display.munkistatusoutput {
            munkiStatusEnableStopButton()
        }
        display.minorStatus("Package removal finished.")
    }
    return 0
}
