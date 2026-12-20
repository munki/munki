//
//  sqlite3Tests.swift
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

struct sqlite3ConnectionTests {
    /// Makes a database containing a table with a few rows; returns its path
    private func makeDatabase() throws -> (directory: String, path: String) {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("test.sqlite")
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        try conn.execute("CREATE TABLE items (name TEXT)")
        try conn.execute("INSERT INTO items VALUES ('one'), ('two'), ('three')")
        return (directory, path)
    }

    @Test func closeSucceedsAndReleasesConnection() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection(path)
        try conn.close()
        #expect(conn.db == nil)
        // closing again is harmless
        try conn.close()
    }

    @Test func closeWithUnfinalizedStatementDoesNotThrow() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection(path)
        let statement = try SQL3Statement(connection: conn, SQLString: "SELECT name FROM items")
        #expect(statement.step() == SQL3Status.row)
        try conn.close()
        #expect(conn.db == nil)
    }

    @Test func connectionClosedWithUnfinalizedStatementIsReleasedWithTheStatement() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }

        var statement: SQL3Statement?
        do {
            let reader = try SQL3Connection(path)
            statement = try SQL3Statement(connection: reader, SQLString: "SELECT name FROM items")
            // stepping into the result set leaves a read lock on the database file
            #expect(statement?.step() == SQL3Status.row)
            try reader.close()
        }
        // once the statement goes away, the connection is really closed and the lock released.
        // If the connection had leaked, this write would wait out the busy timeout and fail.
        statement = nil
        let writer = try SQL3Connection(path)
        defer { try? writer.close() }
        try writer.execute("INSERT INTO items VALUES ('four')")
    }
}

struct sqlite3ReadOnlyTests {
    private func makeScratchDirectory() throws -> String {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func readOnlyOpenOfMissingDatabaseFailsAndDoesNotCreateIt() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("missing.sqlite")
        #expect(throws: SQL3Error.self) {
            _ = try SQL3Connection(path, readOnly: true)
        }
        #expect(FileManager.default.fileExists(atPath: path) == false)
    }

    @Test func openErrorExplainsWhatWentWrong() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("missing.sqlite")
        do {
            _ = try SQL3Connection(path, readOnly: true)
            Issue.record("Expected opening a missing database read-only to throw")
        } catch {
            // not just a bare result code
            #expect("\(error)".contains("unable to open database file"))
            #expect("\(error)".contains("(14)"))
        }
    }

    @Test func openErrorCarriesResultCode() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("missing.sqlite")
        do {
            _ = try SQL3Connection(path, readOnly: true)
            Issue.record("Expected opening a missing database read-only to throw")
        } catch let error as SQL3Error {
            #expect(error.code == SQL3Status.cantOpen)
        }
    }

    @Test func prepareErrorCarriesResultCode() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection((directory as NSString).appendingPathComponent("test.sqlite"))
        defer { try? conn.close() }
        do {
            _ = try SQL3Statement(connection: conn, SQLString: "SELECT * FROM no_such_table")
            Issue.record("Expected preparing a query on a missing table to throw")
        } catch let error as SQL3Error {
            #expect(error.code == SQL3Status.error)
            #expect(error.description.contains("no such table"))
        }
    }

    @Test func executeErrorCarriesResultCode() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection((directory as NSString).appendingPathComponent("test.sqlite"))
        defer { try? conn.close() }
        do {
            try conn.execute("THIS IS NOT SQL")
            Issue.record("Expected invalid SQL to throw")
        } catch let error as SQL3Error {
            #expect(error.code == SQL3Status.error)
        }
    }

    @Test func fileThatIsNotADatabaseGivesNotADatabaseCode() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("garbage.sqlite")
        try Data(repeating: 0x42, count: 512).write(to: URL(fileURLWithPath: path))
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        do {
            _ = try SQL3Statement(connection: conn, SQLString: "PRAGMA integrity_check")
            Issue.record("Expected a file that isn't a database to throw")
        } catch let error as SQL3Error {
            #expect(error.code == SQL3Status.notADatabase)
        }
    }

    @Test func errorWithoutResultCodeHasNilCode() {
        #expect(SQL3Error("something").code == nil)
    }

    @Test func errorStringDescribesResultCodes() {
        #expect(SQL3Connection.errorString(for: SQL3Status.corrupt) == "database disk image is malformed")
        #expect(SQL3Connection.errorString(for: SQL3Status.notADatabase) == "file is not a database")
    }

    @Test func defaultOpenOfMissingDatabaseCreatesIt() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("new.sqlite")
        let conn = try SQL3Connection(path)
        try conn.execute("CREATE TABLE items (name TEXT)")
        try conn.close()
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func readOnlyConnectionCanReadButNotWrite() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = (directory as NSString).appendingPathComponent("test.sqlite")
        let writer = try SQL3Connection(path)
        try writer.execute("CREATE TABLE items (name TEXT)")
        try writer.execute("INSERT INTO items VALUES ('one')")
        try writer.close()

        let reader = try SQL3Connection(path, readOnly: true)
        defer { try? reader.close() }
        let query = try SQL3Statement(connection: reader, SQLString: "SELECT name FROM items")
        #expect(query.step() == SQL3Status.row)
        #expect(query.text(column: 0) == "one")
        #expect(throws: SQL3Error.self) {
            try reader.execute("INSERT INTO items VALUES ('two')")
        }
    }
}

struct sqlite3StatementTests {
    private func makeDatabase() throws -> (directory: String, path: String) {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("test.sqlite")
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        try conn.execute("CREATE TABLE items (name TEXT)")
        try conn.execute("INSERT INTO items VALUES ('one'), ('two'), ('three')")
        return (directory, path)
    }

    @Test func preparingAgainUsesTheNewQuery() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn)
        try statement.prepare("SELECT 1")
        try statement.prepare("SELECT 2")
        #expect(statement.step() == SQL3Status.row)
        #expect(statement.int64(column: 0) == 2)
    }

    @Test func preparingAgainReleasesTheOldStatement() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let reader = try SQL3Connection(path)
        defer { try? reader.close() }
        let statement = try SQL3Statement(connection: reader, SQLString: "SELECT name FROM items")
        // stepping into the result set leaves a read lock on the database file
        #expect(statement.step() == SQL3Status.row)
        try statement.prepare("SELECT 1")

        // the first statement is gone, so its lock is too. If it had leaked, this write
        // would wait out the busy timeout and fail.
        let writer = try SQL3Connection(path)
        defer { try? writer.close() }
        try writer.execute("INSERT INTO items VALUES ('four')")
    }

    @Test func failedPrepareAfterSuccessfulPrepareLeavesStatementUnprepared() throws {
        let (directory, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection(path)
        defer { try? conn.close() }
        let statement = try SQL3Statement(connection: conn, SQLString: "SELECT name FROM items")
        #expect(throws: SQL3Error.self) {
            try statement.prepare("SELECT * FROM no_such_table")
        }
        #expect(statement.statement == nil)
    }
}

struct sqlite3TextBindingTests {
    /// Stores `value` in a fresh table using bindText and reads it back with text(column:)
    private func roundTrip(_ value: String) throws -> (stored: String, isNull: Bool) {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection((directory as NSString).appendingPathComponent("test.sqlite"))
        defer { try? conn.close() }
        try conn.execute("CREATE TABLE items (name TEXT)")
        let insert = try SQL3Statement(connection: conn, SQLString: "INSERT INTO items VALUES (?)")
        try insert.bindText(value, position: 1)
        #expect(insert.step() == SQL3Status.done)

        let select = try SQL3Statement(connection: conn, SQLString: "SELECT name, name IS NULL FROM items")
        #expect(select.step() == SQL3Status.row)
        return (select.text(column: 0), select.int64(column: 1) == 1)
    }

    @Test func plainTextRoundTrips() throws {
        let result = try roundTrip("com.example.app")
        #expect(result.stored == "com.example.app")
        #expect(result.isNull == false)
    }

    @Test func emptyTextIsStoredAsEmptyNotNull() throws {
        let result = try roundTrip("")
        #expect(result.stored == "")
        #expect(result.isNull == false)
    }

    @Test func unicodeTextRoundTrips() throws {
        let value = "Café – 日本語 😀"
        #expect(try roundTrip(value).stored == value)
    }

    @Test func textContainingNULIsNotTruncated() throws {
        let value = "before\0after"
        let result = try roundTrip(value)
        #expect(result.stored == value)
        #expect(result.stored.utf8.count == 12)
    }

    @Test func longTextRoundTrips() throws {
        let value = String(repeating: "abcdefghij", count: 10000)
        #expect(try roundTrip(value).stored == value)
    }
}

struct sqlite3ClosedConnectionTests {
    private func makeClosedConnection() throws -> (connection: SQL3Connection, directory: String) {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let conn = try SQL3Connection((directory as NSString).appendingPathComponent("test.sqlite"))
        try conn.close()
        return (conn, directory)
    }

    @Test func errorMessageOnClosedConnectionSaysItIsClosed() throws {
        let (conn, directory) = try makeClosedConnection()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        #expect(conn.errorMessage() == "database is closed")
    }

    @Test func executeOnClosedConnectionReportsClosedDatabase() throws {
        let (conn, directory) = try makeClosedConnection()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        do {
            try conn.execute("SELECT 1")
            Issue.record("Expected executing on a closed connection to throw")
        } catch let error as SQL3Error {
            #expect(error.description.contains("database is closed"))
        }
    }

    @Test func prepareOnClosedConnectionReportsClosedDatabase() throws {
        let (conn, directory) = try makeClosedConnection()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        do {
            _ = try SQL3Statement(connection: conn, SQLString: "SELECT 1")
            Issue.record("Expected preparing on a closed connection to throw")
        } catch let error as SQL3Error {
            #expect(error.description.contains("database is closed"))
        }
    }

    @Test func openConnectionStillReportsSQLiteMessages() throws {
        let directory = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("sqlite3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let conn = try SQL3Connection((directory as NSString).appendingPathComponent("test.sqlite"))
        defer { try? conn.close() }
        do {
            try conn.execute("THIS IS NOT SQL")
            Issue.record("Expected invalid SQL to throw")
        } catch let error as SQL3Error {
            #expect(error.description.contains("syntax error"))
        }
    }
}

