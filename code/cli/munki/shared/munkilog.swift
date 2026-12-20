//
//  munkilog.swift
//  munki
//
//  Created by Greg Neagle on 7/1/24.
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
import OSLog

let MAIN_LOG_NAME = "ManagedSoftwareUpdate.log"

/// Returns the logging level
func loggingLevel() -> Int {
    return pref("LoggingLevel") as? Int ?? 1
}

/// Returns the path to the main log
func mainLogDir() -> String {
    if let logFile = pref("LogFile") as? String {
        return (logFile as NSString).deletingLastPathComponent
    }
    return managedInstallsDir(subpath: "Logs")
}

/// Returns the path to a log with the given name in the same directory as our main log
func logNamed(_ name: String) -> String {
    // returns path to log file in same dir as main log
    return (mainLogDir() as NSString).appendingPathComponent(name)
}

/// Serializes and caches everything munkiLog needs: the date formatter, open file
/// descriptors, and unified-logging Loggers.
final class LogWriter {
    static let shared = LogWriter()

    private struct OpenLog {
        let fd: Int32
        let inode: ino_t
    }

    private let lock = NSLock()
    private var openLogs = [String: OpenLog]()
    private var loggers = [String: Logger]()
    private var cachedLogDir: String?
    private var cachedLogToSyslog: Bool?

    /// ISO8601DateFormatter is expensive to create but thread-safe to use
    private let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone.current
        formatter.formatOptions = [.withInternetDateTime, .withSpaceBetweenDateAndTime, .withFractionalSeconds]
        return formatter
    }()

    private let noSyslogSubsystems: Set<String> = [
        "com.googlecode.munki.errors",
        "com.googlecode.munki.warnings",
    ]

    private init() {}

    deinit {
        closeAll()
    }

    // MARK: public API

    func log(_ message: String, logFile: String, logLevel: OSLogType) {
        let logName = logFile.isEmpty ? MAIN_LOG_NAME : logFile
        var subsystem = "com.googlecode.munki.managedsoftwareupdate"
        if logName != MAIN_LOG_NAME {
            subsystem = "com.googlecode.munki.\((logName as NSString).deletingPathExtension)"
        }
        let line = Data("\(dateFormatter.string(from: Date())) \(message)\n".utf8)

        lock.lock()
        defer { lock.unlock() }

        let logPath = (logDir() as NSString).appendingPathComponent(logName)
        append(line, toPath: logPath)

        // log to Apple unified logging
        // (skip when doing duplicate logging to errors.log or warnings.log)
        if logToSyslog(), !noSyslogSubsystems.contains(subsystem) {
            let logger: Logger
            if let cached = loggers[subsystem] {
                logger = cached
            } else {
                logger = Logger(subsystem: subsystem, category: "")
                loggers[subsystem] = logger
            }
            logger.log(level: logLevel, "\(message, privacy: .public)")
        }
    }

    /// Must be called before rotating or removing a log so we don't keep writing to the old file
    func close(path: String) {
        lock.lock()
        defer { lock.unlock() }
        if let entry = openLogs.removeValue(forKey: path) {
            Darwin.close(entry.fd)
        }
    }

    func closeAll() {
        lock.lock()
        defer { lock.unlock() }
        for entry in openLogs.values {
            Darwin.close(entry.fd)
        }
        openLogs.removeAll()
    }

    /// Forget cached preference values (call if LogFile or LogToSyslog might have changed)
    func resetCachedPrefs() {
        lock.lock()
        defer { lock.unlock() }
        cachedLogDir = nil
        cachedLogToSyslog = nil
    }

    // MARK: internals (caller must hold the lock)

    private func logDir() -> String {
        if let dir = cachedLogDir {
            return dir
        }
        let dir = mainLogDir()
        cachedLogDir = dir
        return dir
    }

    private func logToSyslog() -> Bool {
        if let value = cachedLogToSyslog {
            return value
        }
        let value = boolPref("LogToSyslog") ?? false
        cachedLogToSyslog = value
        return value
    }

    /// Returns a descriptor for the log, reopening if another process rotated the file
    private func descriptor(forPath path: String) -> Int32? {
        if let entry = openLogs[path] {
            var st = stat()
            if stat(path, &st) == 0, st.st_ino == entry.inode {
                return entry.fd
            }
            // file was rotated or removed out from under us
            Darwin.close(entry.fd)
            openLogs[path] = nil
        }
        var fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        if fd < 0, errno == ENOENT {
            // log directory is missing
            try? FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        }
        if fd < 0 {
            return nil
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return nil
        }
        openLogs[path] = OpenLog(fd: fd, inode: st.st_ino)
        return fd
    }

    private func append(_ data: Data, toPath path: String) {
        guard let fd = descriptor(forPath: path) else { return }
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    break
                }
                offset += written
            }
        }
    }
}

/// General logging function
func munkiLog(_ message: String, logFile: String = "", logLevel: OSLogType = .default) {
    LogWriter.shared.log(message, logFile: logFile, logLevel: logLevel)
}

/// Rotate a log
func rotateLog(_ logFilePath: String) {
    LogWriter.shared.close(path: logFilePath)
    let filemanager = FileManager.default
    if !filemanager.fileExists(atPath: logFilePath) {
        // nothing to do
        return
    }
    for i in [3, 2, 1, 0] {
        let olderLog = logFilePath + ".\(i + 1)"
        let newerLog = logFilePath + ".\(i)"
        try? filemanager.removeItem(atPath: olderLog)
        try? filemanager.moveItem(atPath: newerLog, toPath: olderLog)
    }
    try? filemanager.moveItem(atPath: logFilePath, toPath: logFilePath + ".0")
}

/// Rotate our errors.log
func munkiLogResetErrors() {
    rotateLog(logNamed("errors.log"))
}

/// Rotate our warnings.log
func munkiLogResetWarnings() {
    rotateLog(logNamed("warnings.log"))
}

/// Rotate a log if it's too large (or rotate regardless if we don't specify maxSize)
func rotateLog(_ logname: String, ifLargerThan maxSize: Int = 0) {
    let logpath = logNamed(logname)
    if let attributes = try? FileManager.default.attributesOfItem(atPath: logpath) {
        let filesize = (attributes as NSDictionary).fileSize()
        if filesize > maxSize {
            rotateLog(logpath)
        }
    }
}

/// Rotate our main log if it's too large
func munkiLogRotateMainLog() {
    let MAX_LOGFILE_SIZE = 1_000_000
    rotateLog(MAIN_LOG_NAME, ifLargerThan: MAX_LOGFILE_SIZE)
}

/// A nicer abstraction for the various Munki logging functions.
/// The "classic" UNIX logging levels each have a method, though traditionally Munki has
/// not used many of these levels.
class MunkiLogger {
    /// an easy way to get the standard logger. can't use the name "default"
    static let standard = MunkiLogger(logname: MAIN_LOG_NAME)

    let logname: String
    var level = loggingLevel()

    init(logname: String) {
        self.logname = logname
    }

    func rotate(ifLargerThan maxSize: Int = 0) {
        rotateLog(logname, ifLargerThan: maxSize)
    }

    func emergency(_ message: String) {
        munkiLog("EMERGENCY: \(message)", logFile: logname, logLevel: .fault)
    }

    func alert(_ message: String) {
        munkiLog("ALERT: \(message)", logFile: logname, logLevel: .fault)
    }

    func critical(_ message: String) {
        munkiLog("CRITICAL: \(message)", logFile: logname, logLevel: .fault)
    }

    func error(_ message: String) {
        munkiLog("ERROR: \(message)", logFile: logname, logLevel: .error)
    }

    func warning(_ message: String) {
        munkiLog("WARNING: \(message)", logFile: logname, logLevel: .error)
    }

    func notice(_ message: String) {
        if level > 0 {
            munkiLog(message, logFile: logname, logLevel: .default)
        }
    }

    func info(_ message: String) {
        if level > 0 {
            munkiLog(message, logFile: logname, logLevel: .default)
        }
    }

    func detail(_ message: String) {
        if level > 0 {
            munkiLog(message, logFile: logname, logLevel: .info)
        }
    }

    func debug(_ message: String) {
        debug1(message)
    }

    /// These aren't traditional UNIX logging levels, but Munki has traditionally used them
    func debug1(_ message: String) {
        if level > 1 {
            munkiLog("DEBUG1: \(message)", logFile: logname, logLevel: .debug)
        }
    }

    /// These aren't traditional UNIX logging levels, but Munki has traditionally used them
    func debug2(_ message: String) {
        if level > 2 {
            munkiLog("DEBUG2: \(message)", logFile: logname, logLevel: .debug)
        }
    }
}

/// Makes untrusted text safe to write to our log: control characters (including
/// newlines, which could be used to forge log entries) are escaped, and long
/// strings are truncated to `maxLength` characters.
func sanitizedForLog(_ text: String, maxLength: Int = 1000) -> String {
    var result = ""
    var count = 0
    for scalar in text.unicodeScalars {
        if count >= maxLength {
            let remaining = text.unicodeScalars.count - count
            result += "...(\(remaining) more characters)"
            break
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse:
            result += "\\u{" + String(scalar.value, radix: 16) + "}"
        default:
            result.unicodeScalars.append(scalar)
        }
        count += 1
    }
    return result
}
