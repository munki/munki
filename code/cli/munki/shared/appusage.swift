//
//  appusage.swift
//  munki
//
//  Created by Greg Neagle on 8/2/24.
//  Copyright 2024-2026 The Munki Project. All rights reserved.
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

let APPUSAGED_LOGFILENAME = "appusaged.log"

/// Returns path to our appusage DB
func appUsageDBPath() -> String {
    return managedInstallsDir(subpath: "application_usage.sqlite")
}

class ApplicationUsageError: MunkiError {}

/// Longest values (in UTF-8 bytes) we'll accept for each field of a request, so a
/// client can't make us store arbitrarily large records.
let APPUSAGE_MAX_EVENT_LENGTH = 32
let APPUSAGE_MAX_NAME_LENGTH = 256 // bundle_id and item name
let APPUSAGE_MAX_VERSION_LENGTH = 128
let APPUSAGE_MAX_PATH_LENGTH = 1024

/// Returns the first field in `values` that is longer than its limit, if any
private func firstOverlongField(_ values: [String: String], limits: [String: Int]) -> String? {
    for (field, limit) in limits.sorted(by: { $0.key < $1.key }) {
        if let value = values[field], value.utf8.count > limit {
            return field
        }
    }
    return nil
}

/// Checks that a request to appusaged has the keys and value types the recorder needs,
/// and that no field is unreasonably long.
/// Returns nil if the request is valid, or a description of the problem.
func appUsageRequestError(_ request: PlistDict) -> String? {
    guard let event = request["event"] as? String, !event.isEmpty else {
        return "Missing or empty 'event'"
    }
    if event.utf8.count > APPUSAGE_MAX_EVENT_LENGTH {
        return "'event' is too long"
    }
    if ["install", "remove"].contains(event) {
        // install/removal requests are a flat dict of strings
        guard let installRequest = request as? [String: String] else {
            return "Install/removal request contains non-string values"
        }
        guard let name = installRequest["name"], !name.isEmpty else {
            return "Missing or empty 'name'"
        }
        if let field = firstOverlongField(
            installRequest, limits: ["name": APPUSAGE_MAX_NAME_LENGTH, "version": APPUSAGE_MAX_VERSION_LENGTH]
        ) {
            return "'\(field)' is too long"
        }
    } else {
        // usage events carry an app_dict of strings; bundle_id is required
        guard let appData = request["app_dict"] as? [String: String] else {
            return "Missing or malformed 'app_dict'"
        }
        guard let bundleID = appData["bundle_id"], !bundleID.isEmpty else {
            return "Missing or empty 'bundle_id' in 'app_dict'"
        }
        if let field = firstOverlongField(
            appData,
            limits: [
                "bundle_id": APPUSAGE_MAX_NAME_LENGTH,
                "version": APPUSAGE_MAX_VERSION_LENGTH,
                "path": APPUSAGE_MAX_PATH_LENGTH,
            ]
        ) {
            return "'\(field)' in 'app_dict' is too long"
        }
    }
    return nil
}

/// Tracks application launches, activations, and quits.
/// Also tracks Munki selfservice install and removal requests.
class ApplicationUsageRecorder {
    var logger = MunkiLogger(logname: APPUSAGED_LOGFILENAME)
    let databasePath: String

    /// - Parameter databasePath: location of the database; defaults to the standard
    ///   application usage database (tests can supply their own)
    init(databasePath: String? = nil) {
        self.databasePath = databasePath ?? appUsageDBPath()
    }

    /// Opens a connection to our database, or to the database at `path` if given
    private func connect(_ path: String = "") throws -> SQL3Connection {
        return try SQL3Connection(path.isEmpty ? databasePath : path)
    }

    private func close(_ conn: SQL3Connection) {
        try? conn.close()
    }

    /// Detect whether a table exists by trying to perform a query against it
    private func detectTable(_ conn: SQL3Connection, detectQuery: String) throws -> Bool {
        do {
            let _ = try SQL3Statement(connection: conn, SQLString: detectQuery)
            // don't even have to run the query: if the table doesn't exist, the
            // statement prepare will throw an exception
            return true
        } catch let error as SQL3Error {
            if error.description.hasPrefix("Could not prepare statement: no such table:") {
                return false
            }
            throw error
        }
    }

    /// Detect whether the application usage table exists
    private func detectApplicationUsageTable(_ conn: SQL3Connection) throws -> Bool {
        let APPLICATION_USAGE_TABLE_DETECT = "SELECT * FROM application_usage LIMIT 1"
        return try detectTable(conn, detectQuery: APPLICATION_USAGE_TABLE_DETECT)
    }

    /// Detect whether the install request table exists
    private func detectInstallRequestTable(_ conn: SQL3Connection) throws -> Bool {
        let INSTALL_REQUEST_TABLE_DETECT = "SELECT * FROM install_requests LIMIT 1"
        return try detectTable(conn, detectQuery: INSTALL_REQUEST_TABLE_DETECT)
    }

    /// Create application usage table when it does not exist
    private func createApplicationUsageTable(_ conn: SQL3Connection) throws {
        try conn.execute("""
            CREATE TABLE application_usage (
                event TEXT,
                bundle_id TEXT,
                app_version TEXT,
                app_path TEXT,
                last_time INTEGER DEFAULT 0,
                number_times INTEGER DEFAULT 0,
                PRIMARY KEY (event, bundle_id)
            )
        """)
    }

    /// Create install request table when it does not exist
    private func createInstallRequestTable(_ conn: SQL3Connection) throws {
        try conn.execute("""
            CREATE TABLE install_requests (
                event TEXT,
                item_name TEXT,
                item_version TEXT,
                last_time INTEGER DEFAULT 0,
                number_times INTEGER DEFAULT 0,
                PRIMARY KEY (event, item_name)
            )
        """)
    }

    /// Insert usage data into application usage table.
    /// Uses an "upsert" statement so one action either creates a new record
    /// or updates an existing record
    private func insertApplicationUsage(_ conn: SQL3Connection, event: String, appData: [String: String]) throws {
        let now = Int(Date().timeIntervalSince1970)
        let bundleID = appData["bundle_id"] ?? "UNKNOWN_APP"
        let appVersion = appData["version"] ?? "0"
        let appPath = appData["path"] ?? ""
        let upsert = try SQL3Statement(
            connection: conn,
            SQLString: """
                INSERT INTO application_usage VALUES (
                    ?, ?, ?, ?, ?, 1
                )
                ON CONFLICT(event, bundle_id) DO UPDATE SET
                    app_version=excluded.app_version,
                    app_path=excluded.app_path,
                    last_time=excluded.last_time,
                    number_times=number_times+1
            """
        )
        try upsert.bindText(event, position: 1)
        try upsert.bindText(bundleID, position: 2)
        try upsert.bindText(appVersion, position: 3)
        try upsert.bindText(appPath, position: 4)
        try upsert.bindInt64(now, position: 5)

        let result = upsert.step()
        if result != SQL3Status.done {
            throw SQL3Error("Unexpected SQL insert/update result: \(result): \(conn.errorMessage())", code: result)
        }
    }

    /// Insert install request into install request table.
    /// Uses an "upsert" statement so one action either creates a new record
    /// or updates an existing record
    private func insertInstallRequest(_ conn: SQL3Connection, request: [String: String]) throws {
        let now = Int(Date().timeIntervalSince1970)
        let event = request["event"] ?? "UNKNOWN_EVENT"
        let name = request["name"] ?? "UNKNOWN_ITEM"
        let version = request["version"] ?? "0"
        let upsert = try SQL3Statement(
            connection: conn,
            SQLString: """
                INSERT INTO install_requests VALUES (
                    ?, ?, ?, ?, 1
                )
                ON CONFLICT (event, item_name) DO UPDATE SET
                    item_version=excluded.item_version,
                    last_time=excluded.last_time,
                    number_times=number_times+1
            """
        )
        try upsert.bindText(event, position: 1)
        try upsert.bindText(name, position: 2)
        try upsert.bindText(version, position: 3)
        try upsert.bindInt64(now, position: 4)

        let result = upsert.step()
        if result != SQL3Status.done {
            throw SQL3Error("Unexpected SQL insert/update result: \(result): \(conn.errorMessage())", code: result)
        }
    }

    /// Returns true if a result code means the database file is damaged
    private func isCorruptionCode(_ code: Int32?) -> Bool {
        return code == SQL3Status.corrupt || code == SQL3Status.notADatabase
    }

    /// Checks the integrity of the database file.
    /// Returns false only if the database is damaged; problems that don't indicate
    /// damage (the file is missing, can't be opened, is locked) return true, since
    /// rebuilding the database wouldn't fix them.
    private func verifyDatabase() -> Bool {
        guard FileManager.default.fileExists(atPath: databasePath),
              let conn = try? connect()
        else {
            return true
        }
        defer { close(conn) }
        do {
            let check = try SQL3Statement(connection: conn, SQLString: "PRAGMA integrity_check")
            // a healthy database returns a single row containing "ok"
            var result = check.step()
            var isOK = true
            while result == SQL3Status.row {
                if check.text(column: 0) != "ok" {
                    isOK = false
                }
                result = check.step()
            }
            if result != SQL3Status.done {
                return !isCorruptionCode(result)
            }
            return isOK
        } catch {
            return !isCorruptionCode((error as? SQL3Error)?.code)
        }
    }

    /// Copies as many rows as can be read from a table in `old` into the same table in `new`.
    /// Every table has TEXT columns followed by last_time and number_times.
    /// Returns the number of rows copied.
    private func copyRows(from old: SQL3Connection, to new: SQL3Connection, table: String, textColumns: [String]) -> Int {
        let columns = textColumns + ["last_time", "number_times"]
        var copied = 0
        do {
            let select = try SQL3Statement(
                connection: old, SQLString: "SELECT \(columns.joined(separator: ", ")) FROM \(table)"
            )
            let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
            let insert = try SQL3Statement(
                connection: new, SQLString: "INSERT OR IGNORE INTO \(table) VALUES (\(placeholders))"
            )
            // keep going until we hit the first row we can't read
            while select.step() == SQL3Status.row {
                // skip rows with an empty bundle_id or item_name
                if select.text(column: 1).isEmpty {
                    continue
                }
                try insert.reset()
                for (index, _) in textColumns.enumerated() {
                    try insert.bindText(select.text(column: Int32(index)), position: Int32(index + 1))
                }
                let count = textColumns.count
                try insert.bindInt64(Int(select.int64(column: Int32(count))), position: Int32(count + 1))
                try insert.bindInt64(Int(select.int64(column: Int32(count + 1))), position: Int32(count + 2))
                if insert.step() == SQL3Status.done {
                    copied += 1
                }
            }
        } catch {
            logger.error("Error recovering rows from \(table): \(error)")
        }
        return copied
    }

    /// Rebuilds a damaged database, keeping whatever rows can still be read.
    /// The damaged file is saved with a .corrupt extension.
    /// Returns the number of rows recovered.
    private func recoverDatabase() throws -> Int {
        let fileManager = FileManager.default
        let dbPath = databasePath
        let tmpPath = dbPath + ".tmp.\(getpid())"
        let backupPath = dbPath + ".corrupt"
        try? fileManager.removeItem(atPath: tmpPath)
        defer { try? fileManager.removeItem(atPath: tmpPath) }

        var recovered = 0
        do {
            let newConn = try connect(tmpPath)
            defer { close(newConn) }
            try createApplicationUsageTable(newConn)
            try createInstallRequestTable(newConn)
            if let oldConn = try? connect() {
                defer { close(oldConn) }
                recovered += copyRows(
                    from: oldConn, to: newConn, table: "application_usage",
                    textColumns: ["event", "bundle_id", "app_version", "app_path"]
                )
                recovered += copyRows(
                    from: oldConn, to: newConn, table: "install_requests",
                    textColumns: ["event", "item_name", "item_version"]
                )
            }
        }

        // the new database should be readable by the same users as the old one
        if let attributes = try? fileManager.attributesOfItem(atPath: dbPath) {
            var newAttributes = [FileAttributeKey: Any]()
            for key in [FileAttributeKey.posixPermissions, .ownerAccountID, .groupOwnerAccountID] {
                newAttributes[key] = attributes[key]
            }
            try? fileManager.setAttributes(newAttributes, ofItemAtPath: tmpPath)
        }
        // keep a copy of the damaged file; if we can't, leave it where it is
        // rather than destroy the only copy of the old data
        try? fileManager.removeItem(atPath: backupPath)
        do {
            try fileManager.copyItem(atPath: dbPath, toPath: backupPath)
        } catch {
            logger.error("Could not save a copy of the damaged database: \(error)")
            throw ApplicationUsageError("Could not save a copy of the damaged database")
        }
        // clear out journal files that belong to the damaged file so they
        // aren't applied to the new database
        for suffix in ["-journal", "-wal", "-shm"] {
            try? fileManager.removeItem(atPath: dbPath + suffix)
        }
        // rename() atomically replaces the old file
        if rename(tmpPath, dbPath) != 0 {
            throw ApplicationUsageError("Could not replace database: \(String(cString: strerror(errno)))")
        }
        return recovered
    }

    /// Runs `work` against the database. If it fails and the database turns out to be
    /// damaged, rebuilds the database and tries once more.
    private func withDatabase(_ work: (SQL3Connection) throws -> Void) throws {
        do {
            let conn = try connect()
            defer { close(conn) }
            try work(conn)
        } catch {
            if verifyDatabase() {
                throw error
            }
            logger.warning("Database is damaged; rebuilding it")
            let recovered = try recoverDatabase()
            logger.warning("Recovered \(recovered) rows")
            let conn = try connect()
            defer { close(conn) }
            try work(conn)
        }
    }

    /// log application usage and add to database
    func logApplicationUsage(event: String, appData: [String: String]) throws {
        guard let bundleId = appData["bundle_id"] else {
            logger.warning("Application object had no bundle_id")
            throw ApplicationUsageError("Application object had no bundle_id")
        }
        let version = appData["version"] ?? "<no version>"
        let path = appData["path"] ?? "<no path>"
        logger.debug(sanitizedForLog("\(event): bundle_id: \(bundleId) version: \(version) path:\(path)"))

        do {
            try withDatabase { conn in
                if try !detectApplicationUsageTable(conn) {
                    try createApplicationUsageTable(conn)
                }
                try insertApplicationUsage(conn, event: event, appData: appData)
            }
        } catch {
            logger.error("Could not add app launch/quit event to database: \(error)")
            throw ApplicationUsageError("Could not record app usage event")
        }
    }

    /// log install requests and add to database
    func logInstallRequest(_ request: [String: String]) throws {
        guard let event = request["event"],
              let name = request["name"]
        else {
            logger.warning("Request dict is missing event or name")
            throw ApplicationUsageError("Request is missing event or name")
        }
        let version = request["version"] ?? "<no_version>"
        logger.debug(sanitizedForLog("\(event): name: \(name) version: \(version)"))

        do {
            try withDatabase { conn in
                if try !detectInstallRequestTable(conn) {
                    try createInstallRequestTable(conn)
                }
                try insertInstallRequest(conn, request: request)
            }
        } catch {
            logger.error("Could not add install/remove event to database: \(error)")
            throw ApplicationUsageError("Could not record install/remove request")
        }
    }
}

/// A class to query our application usage db to determine the last time
/// an application was activated
class ApplicationUsageQuery {
    let db: String
    let dayInSeconds = 24 * 60 * 60
    var conn: SQL3Connection?
    var logger: MunkiLogger

    /// open a read-only connection to DB
    /// - Parameter databasePath: location of the database; defaults to the standard
    ///   application usage database (tests can supply their own)
    init(logger: MunkiLogger, databasePath: String? = nil) {
        self.logger = logger
        db = databasePath ?? appUsageDBPath()
        guard FileManager.default.fileExists(atPath: db) else {
            // nothing has been recorded yet. We only query, so don't create the database
            logger.debug("No application usage database at \(db)")
            conn = nil
            return
        }
        do {
            try conn = SQL3Connection(db, readOnly: true)
        } catch {
            logger.error("Error connecting to \(db): \(error)")
            conn = nil
        }
    }

    /// close connection to DB
    deinit {
        if let conn {
            try? conn.close()
        }
    }

    /// Returns true if the error is sqlite3 reporting that a table does not exist.
    /// Both tables in this database are created lazily by ApplicationUsageRecorder:
    /// application_usage the first time an app launch or quit is recorded, and
    /// install_requests the first time the user makes a self-service install or
    /// removal request. A table that has not been created yet means "nothing has
    /// been recorded", not "the database is broken".
    func isMissingTableError(_ error: Error) -> Bool {
        guard let sqlError = error as? SQL3Error else { return false }
        return sqlError.description.hasPrefix("Could not prepare statement: no such table:")
    }

    /// Log a failed query. A table that does not exist yet is an expected state
    /// and not worth an error-level message.
    /// SQL3Error does not adopt LocalizedError, so localizedDescription would
    /// discard the message sqlite3 gave us; interpolate the error instead.
    func logQueryFailure(_ error: Error) {
        if isMissingTableError(error) {
            logger.debug("No data yet in \(db): \(error)")
        } else {
            logger.error("Error querying \(db): \(error)")
        }
    }

    /// Return how many days of data we have on file
    func daysOfData() -> Int {
        guard let connection = conn else { return 0 }
        let oldestRecordQuery = "SELECT last_time FROM application_usage ORDER BY last_time ASC LIMIT 1"
        do {
            let query = try SQL3Statement(
                connection: connection, SQLString: oldestRecordQuery
            )
            if query.step() == SQL3Status.row {
                let lastTime = Int(query.int64(column: 0))
                let now = Int(Date().timeIntervalSince1970)
                let timeDiff = now - lastTime
                return Int(timeDiff / dayInSeconds)
            }
        } catch {
            logQueryFailure(error)
        }
        return 0
    }

    /// Perform db query and return the number of days since the last event
    /// occurred for bundle_id.
    /// Returns -2 if database is missing or broken, which includes the
    /// application_usage table not existing yet -- no usage has been recorded
    /// at all, so we report "no data" rather than "not used recently";
    /// Returns -1 if there is no event record for the bundle_id
    /// Returns int number of days since last event otherwise
    func daysSinceLastUsageEvent(_ event: String, bundleID: String) -> Int {
        guard let connection = conn else { return -2 }
        let usageQuery = "SELECT last_time FROM application_usage WHERE event=? AND bundle_id=?"
        do {
            let query = try SQL3Statement(connection: connection)
            try query.prepare(usageQuery)
            try query.bindText(event, position: 1)
            try query.bindText(bundleID, position: 2)
            if query.step() == SQL3Status.row {
                let lastTime = Int(query.int64(column: 0))
                let now = Int(Date().timeIntervalSince1970)
                let timeDiff = now - lastTime
                return Int(timeDiff / dayInSeconds)
            } else {
                // no data for that event and bundleID
                return -1
            }
        } catch {
            logQueryFailure(error)
            return -2
        }
    }

    /// Perform db query and return the number of days since the last
    /// install request occurred for itemName..
    /// Returns -2 if database is missing or broken;
    /// Returns -1 if there are no matching records for the itemName, which
    /// includes the install_requests table not existing yet -- it is created
    /// the first time the user makes a self-service request, so its absence
    /// means no install requests have ever been made;
    /// Returns int number of days since last event otherwise
    func daysSinceLastInstallEvent(_ event: String, itemName: String) -> Int {
        guard let connection = conn else { return -2 }
        let usageQuery = "SELECT last_time FROM install_requests WHERE event=? AND item_name=?"
        do {
            let query = try SQL3Statement(connection: connection)
            try query.prepare(usageQuery)
            try query.bindText(event, position: 1)
            try query.bindText(itemName, position: 2)
            if query.step() == SQL3Status.row {
                let lastTime = Int(query.int64(column: 0))
                let now = Int(Date().timeIntervalSince1970)
                let timeDiff = now - lastTime
                return Int(timeDiff / dayInSeconds)
            } else {
                // no data for that itemName
                return -1
            }
        } catch {
            logQueryFailure(error)
            return isMissingTableError(error) ? -1 : -2
        }
    }
}
