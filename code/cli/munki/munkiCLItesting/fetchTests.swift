//
//  fetchTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/23/25.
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

import Network
import Testing

struct headerDictFromListTests {
    /// Test basic splitting a string into header name and value
    @Test func parsesAuthHeader() {
        let headers = ["Authorization: Basic foobarbaz"]
        let headerDict = headerDictFromList(headers)
        #expect(headerDict["Authorization"] == "Basic foobarbaz")
    }

    /// Test string with no colon separator
    @Test func ignoresBadlyFormattedString() {
        let headers = ["Authorization Basic foobarbaz"]
        let headerDict = headerDictFromList(headers)
        // headerDict should contain only a value for User-Agent and nothing else
        #expect(headerDict == ["User-Agent": DEFAULT_USER_AGENT])
    }

    /// Ensure extra spaces after the colon are trimmed
    @Test func parsesAuthHeaderWithExtraWhitespace() {
        let headers = ["Authorization:    Basic foobarbaz"]
        let headerDict = headerDictFromList(headers)
        #expect(headerDict["Authorization"] == "Basic foobarbaz")
    }

    /// Tests for issue in https://github.com/munki/munki/issues/1296/
    @Test func parsesValueContainingColon() {
        let headers = ["Referer: https://foo.com"]
        let headerDict = headerDictFromList(headers)
        #expect(headerDict["Referer"] == "https://foo.com")
    }
}

/// A minimal local web server that serves `content`, but drops the connection
/// after sending `firstResponseLimit` bytes of the first response.
/// Supports byte range requests, and records the Range header of each request.
/// If `dropsRangeRequests` is true, closes the connection instead of responding to those.
private class DroppingServer {
    let content: Data
    let firstResponseLimit: Int
    let dropsRangeRequests: Bool
    private(set) var rangeHeaders = [String]()
    private let listener: NWListener
    private let queue = DispatchQueue(label: "DroppingServer")

    init(content: Data, firstResponseLimit: Int, dropsRangeRequests: Bool = false) throws {
        self.content = content
        self.firstResponseLimit = firstResponseLimit
        self.dropsRangeRequests = dropsRangeRequests
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = {
            if case .ready = $0 {
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            respond(on: connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 10)
    }

    deinit { stop() }

    func stop() {
        listener.cancel()
    }

    var url: String {
        "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/Test.pkg"
    }

    private func respond(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let lines = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")
            let range = lines.first { $0.lowercased().hasPrefix("range: ") }?.dropFirst("range: ".count)
            let isFirst = rangeHeaders.isEmpty
            rangeHeaders.append(String(range ?? "none"))
            if dropsRangeRequests, range != nil {
                connection.cancel()
                return
            }
            // "bytes=1000-" -> 1000
            let start = Int((range ?? "").filter(\.isNumber)) ?? 0
            let body = content[start...]
            var response = "HTTP/1.1 \(range == nil ? "200 OK" : "206 Partial Content")\r\n"
            response += "Content-Length: \(body.count)\r\nETag: \"test\"\r\nConnection: close\r\n"
            if range != nil {
                response += "Content-Range: bytes \(start)-\(content.count - 1)/\(content.count)\r\n"
            }
            let sent = isFirst ? body.prefix(firstResponseLimit) : body
            connection.send(
                content: Data((response + "\r\n").utf8) + sent,
                completion: .contentProcessed { [queue] _ in
                    // give the client a moment to read what we sent before closing the connection
                    queue.asyncAfter(deadline: .now() + 0.5) { connection.cancel() }
                }
            )
        }
    }
}

struct interruptedDownloadTests {
    private let content = Data((0 ..< 200_000).map { UInt8($0 % 251) })

    /// Downloads twice from a server that drops the first connection.
    /// Returns the Range header of each request, the size of the partial file kept after
    /// the first attempt (nil if there wasn't one), and the downloaded data.
    private func downloadTwice(resume: Bool) throws -> (rangeHeaders: [String], partialSize: Int?, downloaded: Data?) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Test.pkg").path
        let server = try DroppingServer(content: content, firstResponseLimit: 50000)

        #expect(throws: FetchError.self) {
            try getURL(server.url, destinationPath: path, resume: resume)
        }
        let partialSize = FileManager.default.contents(atPath: path + ".download")?.count
        _ = try getURL(server.url, destinationPath: path, resume: resume)
        return (server.rangeHeaders, partialSize, FileManager.default.contents(atPath: path))
    }

    @Test func aPartialDownloadIsKeptAndResumed() throws {
        let result = try downloadTwice(resume: true)
        let partialSize = try #require(result.partialSize)
        #expect(result.rangeHeaders == ["none", "bytes=\(partialSize)-"])
        #expect(result.downloaded == content)
    }

    @Test func aPartialDownloadIsRemovedWhenNotResuming() throws {
        let result = try downloadTwice(resume: false)
        #expect(result.partialSize == nil)
        #expect(result.rangeHeaders == ["none", "none"])
        #expect(result.downloaded == content)
    }

    /// Otherwise we'd fail the same way on every attempt
    @Test func aPartialDownloadIsRemovedWhenTheServerDropsResumeRequests() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Test.pkg").path
        let server = try DroppingServer(content: content, firstResponseLimit: 50000, dropsRangeRequests: true)

        #expect(throws: FetchError.self) { try getURL(server.url, destinationPath: path, resume: true) }
        #expect(pathExists(path + ".download"))
        #expect(throws: FetchError.self) { try getURL(server.url, destinationPath: path, resume: true) }
        #expect(!pathExists(path + ".download"))
        _ = try getURL(server.url, destinationPath: path, resume: true)
        #expect(FileManager.default.contents(atPath: path) == content)
    }

    @Test func aPartialDownloadIsKeptWhenTheServerIsUnreachable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Test.pkg").path
        let server = try DroppingServer(content: content, firstResponseLimit: 50000)
        let url = server.url

        #expect(throws: FetchError.self) { try getURL(url, destinationPath: path, resume: true) }
        server.stop()
        #expect(throws: FetchError.self) { try getURL(url, destinationPath: path, resume: true) }
        #expect(pathExists(path + ".download"))
    }
}

/// The progress bar's value is global, so each of these runs in its own process
struct downloadProgressTests {
    /// Downloads a file with the progress bar at 42, and returns the bar's values
    private static func percentsForDownload(showProgress: Bool, dropped: Bool = false) throws -> [Int] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Test.pkg").path
        let content = Data(count: 200_000)
        let server = try DroppingServer(content: content, firstResponseLimit: dropped ? 50000 : content.count)
        let recorder = ProgressRecorder(startingAt: 42)
        if dropped {
            // getURL doesn't retry
            #expect(throws: FetchError.self) {
                try getURL(server.url, destinationPath: path, showProgress: showProgress)
            }
        } else {
            // the function package downloads use, so this fails if showProgress isn't passed along
            _ = try fetchMunkiResourceByURL(server.url, destinationPath: path, showProgress: showProgress)
        }
        return recorder.percents
    }

    @Test func showsAPercentageAndThenIsIndeterminate() async {
        await #expect(processExitsWith: .success) {
            let percents = try downloadProgressTests.percentsForDownload(showProgress: true)
            #expect(percents.suffix(2) == [100, -1])
        }
    }

    @Test func isIndeterminateAfterAFailedDownload() async {
        await #expect(processExitsWith: .success) {
            let percents = try downloadProgressTests.percentsForDownload(showProgress: true, dropped: true)
            #expect(percents.last == -1)
        }
    }

    @Test func isLeftAloneByOtherDownloads() async {
        await #expect(processExitsWith: .success) {
            let percents = try downloadProgressTests.percentsForDownload(showProgress: false)
            #expect(percents == [42])
            let otherPercents = try downloadProgressTests.percentsForDownload(showProgress: false, dropped: true)
            #expect(otherPercents == [42])
        }
    }

    @Test func percentDoneCanSkipTheStatusApps() async {
        await #expect(processExitsWith: .success) {
            let recorder = ProgressRecorder(startingAt: -1)
            displayPercentDone(current: 1, maximum: 4)
            displayPercentDone(current: 3, maximum: 4, updateStatusApps: false)
            #expect(recorder.percents == [-1, 25])
        }
    }
}
