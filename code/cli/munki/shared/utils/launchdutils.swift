//
//  launchdutils.swift
//  munki
//
//  Created by Greg Neagle on 12/22/26.
//  Copyright 2026-2027 The Munki Project. All rights reserved.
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

// installhelper (re)loads Munki's launchd jobs for one of two groups:
//   "appusage": only the app usage job (the appusaged daemon or app_usage_monitor agent)
//   "launchd":  every Munki job except the app usage job (and installhelper's own jobs)
// These functions decide which jobs those are. They don't call launchctl, so they can be tested.

/// Returns the labels, from the active jobs, that should be unloaded for `group`.
/// - Parameters:
///   - appUsageLabel: the label of the app usage job
///   - protectedPrefix: jobs whose labels start with this are never unloaded (installhelper's own)
/// An unknown group selects nothing.
func launchdLabelsToUnload(
    group: String,
    activeLabels: [String],
    appUsageLabel: String,
    protectedPrefix: String? = nil
) -> [String] {
    switch group {
    case "appusage":
        return activeLabels.filter { $0 == appUsageLabel }
    case "launchd":
        return activeLabels.filter { label in
            label != appUsageLabel && !(protectedPrefix.map { label.hasPrefix($0) } ?? false)
        }
    default:
        return []
    }
}

/// Returns the plists, from those available, that should be loaded for `group`.
/// - Parameters:
///   - appUsagePlist: the path of the app usage job's plist
///   - protectedFragment: plists with this in their path are never loaded (installhelper's own)
/// For the "appusage" group this is the app usage plist and nothing else, so if that plist
/// isn't there the answer is no plists. (Loading every Munki job instead would also enable
/// any job an admin had disabled on purpose.) An unknown group selects nothing.
func launchdPlistsToLoad(
    group: String,
    availablePlists: [String],
    appUsagePlist: String,
    protectedFragment: String? = nil
) -> [String] {
    switch group {
    case "appusage":
        return availablePlists.filter { $0 == appUsagePlist }
    case "launchd":
        return availablePlists.filter { plist in
            plist != appUsagePlist && !(protectedFragment.map { plist.contains($0) } ?? false)
        }
    default:
        return []
    }
}

/// Writes a launchd job's plist to `path`, owned by `owner` and `group` (root and wheel unless told
/// otherwise) and with mode 0644, which is what launchd requires.
///
/// The plist is written atomically, so if that fails whatever was at `path` before is untouched.
/// If it is written but can't then be given the right owner and mode, it's removed again:
/// launchd won't load a plist with the wrong ones, and would complain about it at every boot.
/// Throws if anything goes wrong.
func writeLaunchdPlist(_ plist: [String: Any], toFile path: String, owner: Int = 0, group: Int = 0) throws {
    try writePlist(plist, toFile: path)
    do {
        try FileManager.default.setAttributes(
            [.ownerAccountID: owner,
             .groupOwnerAccountID: group,
             .posixPermissions: 0o644],
            ofItemAtPath: path
        )
    } catch {
        try? FileManager.default.removeItem(atPath: path)
        throw error
    }
}

/// Formats a length of time for a log message, like "45s", "7m 05s" or "2h 03m 10s"
func describeDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 {
        return String(format: "%dh %02dm %02ds", hours, minutes, secs)
    }
    if minutes > 0 {
        return String(format: "%dm %02ds", minutes, secs)
    }
    return "\(secs)s"
}

/// Waits, checking every `interval` seconds, until the process we're waiting for isn't running.
/// There's no limit on how long that can take, so the log has to stay small however long it is:
/// we say when the wait starts and ends, when the process we're waiting for changes, and no more
/// than once every `logEvery` seconds in between.
/// - Parameters:
///   - name: what we're waiting for, for log messages
///   - runningPid: returns the pid of the process we're waiting for, or nil if it isn't running
///   - sleep, now: the pause and the clock (in seconds, and only ever moving forward), which tests replace
func waitUntilNotRunning(
    _ name: String,
    runningPid: () -> Int32?,
    interval: TimeInterval = 10,
    logEvery: TimeInterval = 300,
    sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
    now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    log: (String) -> Void
) {
    guard var pid = runningPid() else {
        log("\(name) is not running, proceeding...")
        return
    }
    let start = now()
    var lastLogged = start
    log("\(name) is running as pid \(pid). Waiting for it to exit (checking every \(Int(interval)) seconds)...")
    while true {
        sleep(interval)
        guard let current = runningPid() else {
            break
        }
        let elapsed = now() - start
        if current != pid {
            pid = current
            lastLogged = now()
            log("\(name) is now running as pid \(pid); still waiting (\(describeDuration(elapsed)) so far)...")
        } else if now() - lastLogged >= logEvery {
            lastLogged = now()
            log("Still waiting for \(name) (pid \(pid)) to exit; \(describeDuration(elapsed)) so far...")
        }
    }
    log("\(name) is not running, proceeding (waited \(describeDuration(now() - start)))...")
}

// MARK: reading launchctl output and launchd plists

/// Used to help us identify loginwindow launchd plists
enum LaunchAgentType {
    case invalid
    case loginwindow
    case user
}

/// This attempts to tell the difference between loginwindow agents and normal user agents.
/// Agents can actually have multiple types, but Munki itself only has normal user agents ("Aqua") and
/// loginwindow agents, so this implementation is a bit simplistic.
/// `plist` is the contents of the agent's plist, or nil if it couldn't be read.
func launchAgentType(forPlist plist: PlistDict?) -> LaunchAgentType {
    guard let plist, plist["Label"] is String else {
        return .invalid
    }
    if let sessionType = plist["LimitLoadToSessionType"] as? String,
       sessionType == "LoginWindow"
    {
        return .loginwindow
    }
    if let sessionTypes = plist["LimitLoadToSessionType"] as? [String],
       sessionTypes.contains("LoginWindow")
    {
        return .loginwindow
    }
    return .user
}

/// Returns true if `name` is the file name of a Munki launchd plist: `prefix`, then anything, then ".plist"
func isMunkiLaunchdPlistName(_ name: String, prefix: String) -> Bool {
    return fnmatch("\(prefix)*.plist", name, 0) == 0
}

/// The fields in a line of launchctl output, which are separated by tabs and spaces
private func launchctlFields(_ line: Substring) -> [Substring] {
    return line.split(whereSeparator: { "\t ".contains($0) })
}

/// Returns the labels beginning with `prefix` in the output of `launchctl list`, in order.
/// The output has a header row and then a row for each job of PID, status and label:
///     PID<tab>Status<tab>Label
///     -<tab>0<tab>com.googlecode.munki.ManagedSoftwareCenter
///     40689<tab>-9<tab>com.googlecode.munki.app_usage_monitor
/// A line has to have all three fields to count.
func munkiLabels(inLaunchctlList output: String, prefix: String) -> [String] {
    var labels = [String]()
    for line in output.split(separator: "\n") {
        let fields = launchctlFields(line)
        if fields.count > 2, let label = fields.last, label.hasPrefix(prefix) {
            labels.append(String(label))
        }
    }
    return labels
}

/// Returns the labels beginning with `prefix` in the output of `launchctl print <domain>`, in order.
/// The output describes the whole domain. The jobs are rows in its "services" section, like
///     <tab><tab>       0      0 <tab>com.googlecode.munki.authrestartd
///     <tab><tab>   40689   (cs) <tab>com.googlecode.munki.app_usage_monitor
/// so we take any line that ends in a label. Other lines that mention a label, like
/// `"com.googlecode.munki.logouthelper" => enabled`, end in something else and don't count.
func munkiLabels(inLaunchctlPrint output: String, prefix: String) -> [String] {
    var labels = [String]()
    for line in output.split(separator: "\n") {
        if let label = launchctlFields(line).last, label.hasPrefix(prefix) {
            labels.append(String(label))
        }
    }
    return labels
}
