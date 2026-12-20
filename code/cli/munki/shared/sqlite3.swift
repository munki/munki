//
//  sqlite3.swift
//  munki
//
//  Created by Greg Neagle on 7/17/24.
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
import SQLite3

// Yes this is yet another wrapper around the SQLite3 C API.
// Munki doesn't need a wide range of functionality, and I'm porting from python's sqlite3
// implementation, which doesn't necessarily map well to some of the existing sqlite3 packages
// for Swift.
// We might revisit this in the future.

/// Some common SQLite3 status codes to share with calling code
/// so it does not also have to import sqlite3
enum SQL3Status {
    static let ok = SQLITE_OK
    static let error = SQLITE_ERROR
    static let row = SQLITE_ROW
    static let done = SQLITE_DONE
    static let corrupt = SQLITE_CORRUPT
    static let notADatabase = SQLITE_NOTADB
    static let cantOpen = SQLITE_CANTOPEN
}

/// General error class for errors
struct SQL3Error: Error, CustomStringConvertible {
    internal(set) var message: String
    /// The SQLite result code behind the error, if it came from SQLite (see SQL3Status)
    internal(set) var code: Int32?

    /// Creates a new error with the given message and, optionally, SQLite result code.
    init(_ message: String, code: Int32? = nil) {
        self.message = message
        self.code = code
    }

    var description: String {
        return message
    }
}

/// How long (in milliseconds) to wait for a locked database before giving up
let SQL3_BUSY_TIMEOUT_MS: Int32 = 2000

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Class wrapper for sqlite3 statements
class SQL3Statement {
    var conn: SQL3Connection
    var statement: OpaquePointer?

    init(connection: SQL3Connection) throws {
        conn = connection
    }

    init(connection: SQL3Connection, SQLString: String) throws {
        conn = connection
        try prepare(SQLString)
    }

    deinit {
        try? finalize()
    }

    /// Prepares a single SQL statement.
    /// Only the first statement in `str` is compiled; anything after the first semicolon is
    /// silently ignored. To run several statements, use SQL3Connection.execute() instead.
    func prepare(_ str: String) throws {
        // if this statement was already prepared, release the old one instead of leaking it.
        // Any error finalize reports belongs to the old statement's last step, not to this call.
        try? finalize()
        let resultcode = sqlite3_prepare_v2(conn.db, str, -1, &statement, nil)
        if resultcode != SQLITE_OK {
            throw SQL3Error("Could not prepare statement: \(conn.errorMessage())", code: resultcode)
        }
    }

    func bindText(_ text: String, position: Int32) throws {
        // pass the length in bytes: with -1 SQLite stops at the first NUL, silently
        // truncating a string that contains one. withCString (unlike the implicit
        // conversion to a C string) gives a valid pointer even for an empty string,
        // which we need so it's bound as '' and not NULL.
        let length = text.utf8.count
        guard length <= Int(Int32.max) else {
            throw SQL3Error("Could not bind text to statement: text is too long")
        }
        let resultcode = text.withCString {
            sqlite3_bind_text(statement, position, $0, Int32(length), SQLITE_TRANSIENT)
        }
        if resultcode != SQLITE_OK {
            throw SQL3Error("Could not bind text to statement: \(conn.errorMessage())", code: resultcode)
        }
    }

    func bindInt64(_ int: Int, position: Int32) throws {
        let resultcode = sqlite3_bind_int64(statement, position, sqlite3_int64(int))
        if resultcode != SQLITE_OK {
            throw SQL3Error("Could not bind integer to statement: \(conn.errorMessage())", code: resultcode)
        }
    }

    func step() -> Int32 {
        return sqlite3_step(statement)
    }

    func reset() throws {
        let resultcode = sqlite3_reset(statement)
        if resultcode != SQLITE_OK {
            throw SQL3Error("Could not reset statement: \(conn.errorMessage())", code: resultcode)
        }
    }

    func finalize() throws {
        if statement != nil {
            let resultcode = sqlite3_finalize(statement)
            statement = nil
            if resultcode != SQLITE_OK {
                throw SQL3Error("Could not finalize statement: \(conn.errorMessage())", code: resultcode)
            }
        }
    }

    func int64(column: Int32) -> Int64 {
        return sqlite3_column_int64(statement, column)
    }

    func text(column: Int32) -> String {
        // use the byte count so text containing a NUL isn't cut short.
        // (sqlite3_column_bytes must be called after sqlite3_column_text)
        if let bytes = sqlite3_column_text(statement, column) {
            let count = Int(sqlite3_column_bytes(statement, column))
            return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
        } else {
            return ""
        }
    }
}

/// Class wrapper for sqlite3 connections.
/// Connections are opened with SQLITE_OPEN_NOMUTEX, so SQLite does no locking of its own:
/// a connection (and the statements made from it) may be used from different threads over
/// time, but never by more than one at the same time. Open a separate connection for
/// each concurrent user.
class SQL3Connection {
    var db: OpaquePointer?

    /// Opens the database at `path`.
    /// - Parameter readOnly: if true, the database is opened read-only and is never created.
    ///   Use this for code that only queries, so a missing database stays missing.
    init(_ path: String, readOnly: Bool = false) throws {
        try open(path, readOnly: readOnly)
    }

    deinit {
        try? close()
    }

    func close() throws {
        if db != nil {
            // close_v2 doesn't fail if statements are still unfinalized; it defers the real
            // close until the last one is finalized. With plain sqlite3_close the connection
            // would stay open, and since we drop our pointer here, never be closed.
            let resultcode = sqlite3_close_v2(db)
            db = nil
            if resultcode != SQLITE_OK {
                throw SQL3Error("Error closing database: \(SQL3Connection.errorString(for: resultcode)) (\(resultcode))", code: resultcode)
            }
        }
    }

    func open(_ path: String, readOnly: Bool = false) throws {
        if db != nil {
            try close()
        }
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let resultcode = sqlite3_open_v2(path, &db, mode | SQLITE_OPEN_NOMUTEX, nil)
        if resultcode != SQLITE_OK {
            // even a failed open gives us a handle that holds the error message
            let message = db != nil ? errorMessage() : SQL3Connection.errorString(for: resultcode)
            try? close()
            db = nil
            throw SQL3Error("Error opening database: \(message) (\(resultcode))", code: resultcode)
        }
        // if another connection has the database locked, wait a bit for it to be released
        // instead of failing immediately with SQLITE_BUSY
        sqlite3_busy_timeout(db, SQL3_BUSY_TIMEOUT_MS)
    }

    /// A short description of a SQLite result code, like "unable to open database file"
    static func errorString(for resultcode: Int32) -> String {
        if let cstr = sqlite3_errstr(resultcode) {
            return String(cString: cstr)
        }
        return "unknown error"
    }

    func errorMessage() -> String {
        // sqlite3_errmsg(NULL) reports "out of memory", which is misleading
        // for a connection that has simply been closed
        guard db != nil else {
            return "database is closed"
        }
        if let cstr = sqlite3_errmsg(db) {
            return String(cString: cstr)
        }
        return ""
    }

    func execute(_ text: String) throws {
        let resultcode = sqlite3_exec(db, text, nil, nil, nil)
        if resultcode != SQLITE_OK {
            throw SQL3Error("Could not execute: \(errorMessage())", code: resultcode)
        }
    }

    func lastrowid() -> Int64 {
        return sqlite3_last_insert_rowid(db)
    }
}
