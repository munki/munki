//
//  main.swift
//  app_usage_monitor
//
//  Created by Greg Neagle on 8/1/24.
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

import AppKit
import Foundation
import OSLog

private let logger = Logger(subsystem: "com.googlecode.munki.app_usage_monitor", category: "")
private let DEBUG = false
private let APPUSAGED_SOCKET = "/var/run/appusaged"

class AppUsageClientError: MunkiError {}

/// Handles communication with appusaged daemon
class AppUsageClient {
    var client: UNIXDomainSocketClient?

    /// Connect to appusaged
    func connect() throws {
        client = try UNIXDomainSocketClient(debug: DEBUG)
        try client?.connect(to: APPUSAGED_SOCKET)
    }

    /// Send a request to appusaged
    func sendRequest(_ request: PlistDict) throws -> String {
        guard let client else {
            throw AppUsageClientError("No valid socket client")
        }
        guard let requestData = try? plistToData(request) else {
            throw AppUsageClientError("Failed to serialize request")
        }
        try client.sendData(requestData)
        let reply = (try? client.readString(timeout: 1)) ?? ""
        if reply.isEmpty {
            return "ERROR:No reply"
        }
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Disconnect from appusaged
    func disconnect() {
        client?.close()
    }

    /// Send a request and return the result
    func process(_ request: PlistDict) throws -> String {
        try connect()
        defer { disconnect() }
        return try sendRequest(request)
    }
}

/// A subclass of NSObject to handle workspace notifications
class NotificationHandler: NSObject {
    let usage = AppUsageClient()
    let wsNotificationCenter = NSWorkspace.shared.notificationCenter
    let distributedNotificationCenter = DistributedNotificationCenter.default()
    private var lastLoggedError = ""
    /// app path -> version; refreshed on launch events so in-place updates are picked up
    private var versionCache = [String: String]()

    override init() {
        super.init()
        wsNotificationCenter.addObserver(
            self,
            selector: #selector(didLaunchApplicationNotification(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        wsNotificationCenter.addObserver(
            self,
            selector: #selector(didActivateApplicationNotification(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        wsNotificationCenter.addObserver(
            self,
            selector: #selector(didTerminateApplicationNotification(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        distributedNotificationCenter.addObserver(
            self,
            selector: #selector(requestedItemForInstall(_:)),
            name: NSNotification.Name("com.googlecode.munki.managedsoftwareupdate.installrequest"),
            object: nil
        )
    }

    deinit {
        // Unregister for all the notifications we registered for
        wsNotificationCenter.removeObserver(self)
        distributedNotificationCenter.removeObserver(self)
    }

    /// Returns a dict with info about an application.
    /// Args:
    ///     appObject: NSRunningApplication object
    ///     refreshVersion: if true, re-read the version from disk instead of using the cache
    /// Returns:
    ///     appDict: ["bundle_id": str,
    ///               "path": str,
    ///               "version": str]
    func getInfoDictForApp(_ appObject: NSRunningApplication, refreshVersion: Bool = false) -> [String: String] {
        var bundleID = ""
        var appPath = ""
        var appVersion = "0"

        if let url = appObject.bundleURL {
            appPath = url.path
        }
        if let _bundleID = appObject.bundleIdentifier {
            bundleID = _bundleID
        } else if !appPath.isEmpty {
            // use the base filename
            bundleID = (appPath as NSString).lastPathComponent
        }
        if !appPath.isEmpty {
            if !refreshVersion, let cachedVersion = versionCache[appPath] {
                appVersion = cachedVersion
            } else if let appInfoPlist = NSDictionary(
                // try to get the version from the bundle's plist
                contentsOfFile: (appPath as NSString).appendingPathComponent("Contents/Info.plist")
            ) as? PlistDict {
                appVersion = appInfoPlist["CFBundleShortVersionString"] as? String ?? appInfoPlist["CFBundleVersion"] as? String ?? "0"
                versionCache[appPath] = appVersion
            }
        }
        return ["bundle_id": bundleID,
                "path": appPath,
                "version": appVersion]
    }

    /// Send a request to appusaged; log failures, but don't repeat the same message
    private func send(_ request: PlistDict) {
        var failure: String?
        do {
            let result = try usage.process(request)
            if !result.hasPrefix("OK") {
                failure = result
            }
        } catch {
            failure = "\(error)"
        }
        if let failure {
            // appusaged being down would otherwise log on every app switch
            if failure != lastLoggedError {
                logger.error("\(failure, privacy: .public)")
                lastLoggedError = failure
            }
        } else if !lastLoggedError.isEmpty {
            logger.notice("Communication with appusaged restored")
            lastLoggedError = ""
        }
    }

    func process(event: String, notification: NSNotification) {
        if let appObject = notification.userInfo?["NSWorkspaceApplicationKey"] as? NSRunningApplication {
            let appDict = getInfoDictForApp(appObject, refreshVersion: event == "launch")
            send(
                ["event": event,
                 "app_dict": appDict]
            )
        }
    }

    /// Handle NSWorkspaceDidLaunchApplicationNotification
    @objc func didLaunchApplicationNotification(_ notification: NSNotification) {
        process(event: "launch", notification: notification)
    }

    /// Handle NSWorkspaceDidActivateApplicationNotification
    @objc func didActivateApplicationNotification(_ notification: NSNotification) {
        process(event: "activate", notification: notification)
    }

    /// Handle NSWorkspaceDidTerminateApplicationNotification
    @objc func didTerminateApplicationNotification(_ notification: NSNotification) {
        process(event: "quit", notification: notification)
    }

    /// Handle com.googlecode.munki.managedsoftwareupdate.installrequest
    @objc func requestedItemForInstall(_ notification: NSNotification) {
        guard let installInfo = notification.userInfo as? [String: String],
              let event = installInfo["event"], !event.isEmpty,
              let name = installInfo["name"], !name.isEmpty
        else {
            logger.warning("Ignoring malformed install request notification")
            return
        }
        send(
            ["event": event,
             "name": name,
             "version": installInfo["version"] ?? "0"]
        )
    }
}

func main() {
    logger.notice("app_usage_monitor started (pid \(ProcessInfo.processInfo.processIdentifier))")
    // Initialize our handler object and let NSWorkspace's notification center
    // know we are interested in notifications
    let handler = NotificationHandler()
    withExtendedLifetime(handler) {
        // listen for notifications forever
        RunLoop.main.run()
    }
}

// run it!
main()
