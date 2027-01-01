//
//  msuutils.swift
//  munki
//
//  Created by Greg Neagle on 8/27/24.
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

private let display = DisplayAndLog.main

/// Clear the last date the user was notified of updates.
func clearLastNotifiedDate() {
    setPref("LastNotifiedDate", nil)
}

/// Attempts to create any missing directories needed by managedsoftwareupdate
/// Returns a boolean to indicate success
func initMunkiDirs() -> Bool {
    var dirlist = [managedInstallsDir()]
    for subdir in [
        "Archives",
        "Cache",
        "Logs",
        "catalogs",
        "client_resources",
        "icons",
        "manifests",
    ] {
        dirlist.append(managedInstallsDir(subpath: subdir))
    }
    var success = true
    for dir in dirlist {
        if !pathExists(dir) {
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
            } catch {
                display.error("Could not create missing directory \(dir): \(error.localizedDescription)")
                success = false
            }
        }
    }
    return success
}

/// What happened when we tried to run one of our external scripts
enum ScriptOutcome: Equatable {
    /// the script ran to completion and exited with this status
    case exited(Int)
    /// the script wasn't run (it doesn't exist, has unsafe permissions, couldn't be launched, ...)
    case didNotRun
    /// the script ran for longer than MSU_SCRIPT_TIMEOUT_SECS and was terminated
    case timedOut
}

/// Run an external script. Do not run if the permissions on the external
/// script file are weaker than the current executable.
func runMunkiDirScript(_ scriptPath: String, taskName: String, runType: String) async -> ScriptOutcome {
    if !pathExists(scriptPath) {
        return .didNotRun
    }
    display.minorStatus("Performing \(taskName) tasks...")
    do {
        let result = try await runExternalScript(
            scriptPath, arguments: [runType], timeout: MSU_SCRIPT_TIMEOUT_SECS
        )
        if result.exitcode != 0 {
            display.info("\(scriptPath) return code: \(result.exitcode)")
        }
        if !result.output.isEmpty {
            display.info("\(scriptPath) stdout:")
            let lines = result.output.trailingNewlineTrimmed.split(
                omittingEmptySubsequences: false,
                whereSeparator: \.isNewline
            ).map(String.init)
            for line in lines {
                display.info("    \(line)")
            }
        }
        if !result.error.isEmpty {
            display.info("\(scriptPath) stderr:")
            let lines = result.error.trailingNewlineTrimmed.split(
                omittingEmptySubsequences: false,
                whereSeparator: \.isNewline
            ).map(String.init)
            for line in lines {
                display.info("    \(line)")
            }
        }
        return .exited(result.exitcode)
    } catch ExternalScriptError.notFound {
        // not required, so pass
    } catch ProcessError.timeout {
        // don't let a hung script stop us from doing our job
        display.warning("\(scriptPath) did not finish within \(MSU_SCRIPT_TIMEOUT_SECS) seconds and was terminated. Continuing.")
        return .timedOut
    } catch let ProcessError.error(description) {
        display.warning(description)
    } catch {
        display.warning("Unexpected error when attempting to run \(scriptPath): \(error.localizedDescription)")
    }
    return .didNotRun
}

/// Helper to specifically run Munki preflight or postflight scripts
func runPreOrPostScript(name: String, runType: String) async -> ScriptOutcome {
    // check the same directory where managedsoftwareupdate lives
    let scriptPath = currentExecutableDir(appendingPathComponent: name)
    return await runMunkiDirScript(scriptPath, taskName: name, runType: runType)
}

/// Disables a script so it won't be run again, but leaves it in place for an admin to investigate:
/// removes its execute permissions and renames it with a ".disabled" extension.
func disableScript(_ scriptPath: String) {
    let fileManager = FileManager.default
    do {
        let attributes = try fileManager.attributesOfItem(atPath: scriptPath)
        if let permissions = attributes[.posixPermissions] as? Int {
            try fileManager.setAttributes(
                [.posixPermissions: permissions & ~0o111], ofItemAtPath: scriptPath
            )
        }
    } catch {
        display.warning("Could not remove execute permissions from \(scriptPath): \(error.localizedDescription)")
    }
    let disabledPath = scriptPath + ".disabled"
    if pathExists(disabledPath) {
        try? fileManager.removeItem(atPath: disabledPath)
    }
    do {
        try fileManager.moveItem(atPath: scriptPath, toPath: disabledPath)
        display.warning("Disabled \(scriptPath) because it timed out. It was renamed to \(disabledPath) and will not be run again.")
    } catch {
        display.warning("Could not rename \(scriptPath) to \(disabledPath): \(error.localizedDescription)")
    }
}

/// If there are executables inside the cleanup directory,
/// run them and remove them if successful
/// NOTE: historically, this has been used to clean up the Python framework when updating
/// Python versions. This may no longer be needed.
func doCleanupTasks(runType: String) async {
    let cleanupdir = currentExecutableDir(appendingPathComponent: "cleanup")
    if !pathIsDirectory(cleanupdir) {
        return
    }
    if let dirContents = try? FileManager.default.contentsOfDirectory(atPath: cleanupdir) {
        for itemName in dirContents {
            if itemName.hasSuffix(".disabled") {
                // we disabled this script earlier because it timed out
                continue
            }
            let fullPath = (cleanupdir as NSString).appendingPathComponent(itemName)
            if pathIsExecutableFile(fullPath) {
                let outcome = await runMunkiDirScript(fullPath, taskName: "cleanup", runType: runType)
                switch outcome {
                case .exited(0):
                    // the script ran and succeeded; we're done with it
                    try? FileManager.default.removeItem(atPath: fullPath)
                case .timedOut:
                    // don't try to run a script that hangs on every run, but leave it for the admin
                    disableScript(fullPath)
                default:
                    // the script failed or couldn't be run; leave it to be tried again
                    break
                }
            }
        }
    }
}

/// Return count of available updates.
func munkiUpdatesAvailable() -> Int {
    if let plist = getInstallInfo() {
        var updatesAvailable = 0
        if let removals = plist["removals"] as? [PlistDict] {
            updatesAvailable += removals.count
        }
        if let installs = plist["managed_installs"] as? [PlistDict] {
            updatesAvailable += installs.count
        }
        return updatesAvailable
    }
    return 0
}

/// Return true if there is an item with this installerType in the list of updates
func munkiUpdatesContainItemWithInstallerType(_ installerType: String) -> Bool {
    if let plist = getInstallInfo(),
       let managedInstalls = plist["managed_installs"] as? [PlistDict]
    {
        for item in managedInstalls {
            if let type = item["installer_type"] as? String,
               type == installerType
            {
                return true
            }
        }
    }
    return false
}

/// Return True if there are any Apple items in the list of updates
func munkiUpdatesContainAppleItems() -> Bool {
    if let plist = getInstallInfo() {
        for key in ["managed_installs", "removals"] {
            if let items = plist[key] as? [PlistDict] {
                for item in items {
                    if let appleItem = item["apple_item"] as? Bool,
                       appleItem == true
                    {
                        return true
                    }
                }
            }
        }
    }
    return false
}

/// Record last check date and result
func recordUpdateCheckResult(_ result: UpdateCheckResult) {
    let now = Date()
    setPref("LastCheckDate", now)
    setPref("LastCheckResult", result.rawValue)
}

/// If this run recorded no errors and was not stopped, store its end time as LastRunWithNoErrors.
/// The value is kept as a preference so it persists across runs, and is
/// also included in the report so that reporting tools can tell when
/// Munki last completed a run without errors, even if the current run
/// had errors. Warnings do not count as errors. Note that installonly
/// runs inherit the Errors from the preceding check run's report.
func recordLastRunWithNoErrors(endTime: Date) {
    let errors = Report.shared.retrieve(key: "Errors") as? [String] ?? []
    if errors.isEmpty, !stopRequested() {
        setPref("LastRunWithNoErrors", endTime)
    }
    if let lastRunWithNoErrors = datePref("LastRunWithNoErrors") {
        Report.shared.record(lastRunWithNoErrors, to: "LastRunWithNoErrors")
    }
}

/// Detect if there is an app actively making an idle sleep assertion, e.g.
/// Keynote, PowerPoint, Zoom, Webex, etc
/// See: https://developer.apple.com/documentation/iokit/iopmlib_h/iopmassertiontypes
/// Intent is to avoid user notifications when a user is presenting or in a virtual meeting
/// Idea borrowed from Installomator
func activeDisplaySleepAssertion() -> Bool {
    let assertions = getPMAssertions()
    for processName in assertions.keys {
        if processName == "coreaudiod" {
            continue
        }
        if let assertionTypes = assertions[processName],
           assertionTypes.contains("NoDisplaySleepAssertion") ||
           assertionTypes.contains("PreventUserIdleDisplaySleep")
        {
            munkiLog("\(processName) has an active display sleep assertion")
            return true
        }
    }
    return false
}

/// Returns notification preferences for the user
func getUserNotificationPreferences(_ consoleUser: String) -> PlistDict {
    var userPrefs = PlistDict()

    // we're going to read directly from the user's prefs file right now
    // because using CFPreferencesCopyValue seems to get old/cached values
    // but this means we can't use MCX/configuration profiles to
    // manage these values
    if let userHome = NSHomeDirectoryForUser(consoleUser),
       let plist = try? readPlist(fromFile: "\(userHome)/Library/Preferences/\(MSC_BUNDLE_ID).plist"),
       let prefs = plist as? PlistDict
    {
        for key in ["UseNotificationTimes", "NotificationHours"] {
            userPrefs[key] = prefs[key]
        }
        return userPrefs
    }
    // keeping the CFPreferences implementation here as a backup
    // and reference

    // make sure we have the latest prefs and not a stale cache
    CFPreferencesAppSynchronize(MSC_BUNDLE_ID as CFString)
    CFPreferencesSynchronize(
        MSC_BUNDLE_ID as CFString,
        consoleUser as CFString,
        kCFPreferencesAnyHost
    )

    for key in ["UseNotificationTimes", "NotificationHours"] {
        let value = CFPreferencesCopyValue(
            key as CFString,
            MSC_BUNDLE_ID as CFString,
            consoleUser as CFString,
            kCFPreferencesAnyHost
        )
        userPrefs[key] = value
    }
    return userPrefs
}

/// is the given hour within the start and end range (handles ranges that cross midnight)
func hourWithinRange(_ hour: Int, start: Int, end: Int) -> Bool {
    if start < end {
        return hour >= start && hour < end
    }
    return hour >= start || hour < end
}

/// If the user is allowed to specify a notification window, and they have done so, and are we within that window?
func inUserNotificationWindow(_ consoleUser: String) -> Bool {
    if !(boolPref("MSCAllowNotificationWindow") ?? false) {
        // user not allowed to specify a notification window
        munkiLog("MSCAllowNotificationWindow is not enabled")
        return true
    }
    let userPrefs = getUserNotificationPreferences(consoleUser)
    // useNotificationTimes must be true,
    // NotificationHours must be an array of Int
    guard let useNotificationTimes = userPrefs["UseNotificationTimes"] as? Bool,
          useNotificationTimes,
          let notificationHours = userPrefs["NotificationHours"] as? [Int]
    else {
        munkiLog("User has not specified allowed notification hours")
        return true
    }
    var allowedStart = intPref("MSCAllowedNotificationWindowStart") ?? 0
    allowedStart = min(max(allowedStart, 0), 23)
    var allowedEnd = intPref("MSCAllowedNotificationWindowEnd") ?? 24
    allowedEnd = min(max(allowedEnd, 0), 24)
    // now ensure we have at least one hour within the allowedStart and allowedEnd
    let validHours = notificationHours.filter {
        hourWithinRange($0, start: allowedStart, end: allowedEnd)
    }
    if validHours.isEmpty {
        // user did not select any allowed hours, so feel free to notify whenever
        munkiLog("User has specified invalid allowed notification hours, ignoring")
        return true
    }
    let currentHour = Calendar.current.component(.hour, from: Date())
    munkiLog("User \(consoleUser) specified allowed notification hours: \(validHours); current hour is \(currentHour)")
    if validHours.contains(currentHour) {
        return true
    }
    return false
}

/// Notify the logged-in user of available updates.
///
/// Args:
///     force: bool, default false, forcefully notify user regardless
///     of LastNotifiedDate.
func notifyUserOfUpdates(force: Bool = false) {
    let consoleUser = getConsoleUser()
    if consoleUser == "loginwindow" || consoleUser.isEmpty {
        // someone is logged in, but we're sitting at the loginwindow
        // due to fast user switching so do nothing
        munkiLog("Skipping user notification because we are at the loginwindow.")
        return
    } else if boolPref("SuppressUserNotification") ?? false {
        munkiLog("Skipping user notification because SuppressUserNotification is true.")
        return
    }
    let lastNotifiedDate = datePref("LastNotifiedDate") ?? Date.distantPast
    if !(pref("DaysBetweenNotifications") is Int) {
        display.warning("Preference DaysBetweenNotifications is not an integer; using a value of 1")
    }
    let daysBetweenNotifications = intPref("DaysBetweenNotifications") ?? 1
    let now = Date()
    // calculate interval in seconds
    let interval = if daysBetweenNotifications > 0 {
        // we make this adjustment so a 'daily' notification
        // doesn't require exactly 24 hours to elapse
        // subtract 6 hours
        // IOW, if we notify today at 4pm, we don't really want to wait
        // until after 4pm tomorrow to notify again.
        Double((daysBetweenNotifications * 24 * 60 * 60) - (6 * 60 * 60))
    } else {
        0.0
    }
    if force || now.timeIntervalSince(lastNotifiedDate) >= interval {
        if !force, activeDisplaySleepAssertion() {
            // user may be in a virtual meeting or presenting.
            // Skip the notification; hopefully we'll be able to notify later.
            munkiLog("Skipping user notification because there is an active display sleep assertion.")
            munkiLog("This may indicate the user is presenting or in a virtual meeting.")
            return
        }
        if !force, !inUserNotificationWindow(consoleUser) {
            // user has specified an allowed notification window and we're outside it
            munkiLog("Skipping user notification because the current time is outside the allowed notification window.")
            return
        }
        // we can notify the user!
        // record current notification date
        setPref("LastNotifiedDate", now)
        munkiLog("Notifying user of available updates.")
        munkiLog("LastNotifiedDate was \(RFC3339String(for: lastNotifiedDate))")
        // trigger LaunchAgent to launch munki-notifier.app in the right context
        let launchfile = "/var/run/com.googlecode.munki.munki-notifier"
        FileManager.default.createFile(atPath: launchfile, contents: nil)
        usleep(1_000_000)
        // clear the trigger file. We have to do it because we're root,
        // and the munki-notifier process is running as the user
        try? FileManager.default.removeItem(atPath: launchfile)
    } else {
        munkiLog("Skipping user notification")
        munkiLog("Last notification was \(RFC3339String(for: lastNotifiedDate)) and notification interval is \(daysBetweenNotifications) day(s).")
    }
}

/// Munki defaults to using http://munki/repo as the base URL.
/// This is useful as a bootstrapping default, but is insecure.
/// Warn the admin if Munki is using an insecure default.
func warnIfServerIsDefault() {
    var server = stringPref("ManifestURL") ?? stringPref("SoftwareRepoURL") ?? DEFAULT_INSECURE_REPO_URL
    if server.last == "/" {
        server = String(server.dropLast())
    }
    if [DEFAULT_INSECURE_REPO_URL, DEFAULT_INSECURE_REPO_URL + "/manifests"].contains(server) {
        display.warning("Client is configured to use the default repo (\(DEFAULT_INSECURE_REPO_URL)), which is insecure. Client could be trivially compromised when off your organization's network. Consider using a non-default URL, and preferably an https:// URL.")
    }
}

/// Removes the jobs that launch MunkiStatus and managedsoftwareupdate at
/// the loginwindow. We do this if we decide it's not applicable to run right
/// now so we don't get relaunched repeatedly, but don't want to remove the
/// trigger file because we do want to run again at the next logout/reboot.
/// These jobs will be reloaded the next time we're in the loginwindow context.
func removeLaunchdLogoutJobs() {
    munkiStatusQuit()
    _ = runCLI("/bin/launchctl", arguments: ["remove", "com.googlecode.munki.MunkiStatus"])
    _ = runCLI("/bin/launchctl", arguments: ["remove", "com.googlecode.munki.managedsoftwareupdate-loginwindow"])
}

/// Handle the need for a restart or a possible shutdown.
func doRestart(shutdown: Bool = false) {
    let message = if shutdown {
        "Software installed or removed requires a shut down."
    } else {
        "Software installed or removed requires a restart."
    }
    if DisplayOptions.munkistatusoutput {
        munkiStatusHideStopButton()
        munkiStatusMessage(message)
        munkiStatusDetail("")
        munkiStatusPercent(-1)
        munkiLog(message)
    } else {
        display.info(message)
    }

    // check current console user
    let consoleUser = getConsoleUser()
    if consoleUser.isEmpty || consoleUser == "loginwindow" {
        // no-one is logged in or we're at the loginwindow
        usleep(5_000_000)
        // make sure doAuthorizedOrNormalRestart displays messages to us
        // and logs to ManagedSoftwareUpdate.log
        Authrestart.logger = DisplayAndLog.main
        if shutdown {
            doAuthorizedOrNormalRestart(shutdown: shutdown)
        } else if !performAuthRestart() {
            doAuthorizedOrNormalRestart()
        }
    } else if DisplayOptions.munkistatusoutput {
        // someone is logged in and we're using Managed Software Center.
        // We need to notify the active user that a restart is required.
        // We actually should almost never get here; generally Munki knows
        // a restart is needed before even starting the updates and forces
        // a logout before applying the updates
        if shutdown {
            // The alert in Managed Software Center/MunkiStatus can currently only ask for a restart
            // In practice, I have not seen any update ask for a _shutdown_ instead of a _restart_
            // in many years, so this may not be important to distinguish any longer
            display.info("Notifying currently logged-in user. (A shut down is needed, but the alert can only ask for a restart.)")
        } else {
            display.info("Notifying currently logged-in user to restart.")
        }
        munkiStatusActivate()
        munkiStatusRestartAlert()
    } else {
        print(shutdown ? "Please shut down immediately." : "Please restart immediately.")
    }
}

/// Perform our installation/removal tasks.
///
/// Args:
///    doAppleUpdates: Bool. If true, install Apple updates
///    onlyUnattended:  Bool. If true, only do unattended_(un)install items.
///    considerBlockingApps: Bool. If true, consider blocking applications
///
/// Returns:
///    PostAction - one of .none, .logout, .restart, .shutdown
func doInstallTasks(
    doAppleUpdates: Bool = false,
    onlyUnattended: Bool = false,
    considerBlockingApps: Bool = true
) async -> PostAction {
    var munkiItemsRestartAction = PostAction.none

    if munkiUpdatesAvailable() > 0 {
        // install Munki updates
        munkiItemsRestartAction = await doInstallsAndRemovals(
            onlyUnattended: onlyUnattended,
            considerBlockingApps: considerBlockingApps
        )
        if !onlyUnattended {
            if munkiUpdatesContainItemWithInstallerType("startosinstall") {
                Report.shared.save()
                // install macOS
                // TODO: implement this (install macOS via startOSInstall) (will likely never implement)
            }
        }
    }
    if doAppleUpdates {
        // install Apple updates
        // TODO: implement? appleItemsRestartAction = installAppleUpdates(onlyUnattended: onlyUnattended)
        // We're probably never going to implement this...
    }

    Report.shared.save()

    return munkiItemsRestartAction
}

/// Handle the need for a forced logout. Start our logouthelper
func startLogoutHelper() {
    let result = runCLI("/bin/launchctl",
                        arguments: ["start", "com.googlecode.munki.logouthelper"])
    if result.exitcode != 0 {
        display.error("Could not start com.googlecode.munki.logouthelper")
    }
}

/// A collection of tasks to do as we finish up
func doFinishingTasks(runtype: String = "") async {
    // finish our report
    let endTime = Date()
    Report.shared.record(endTime, to: "EndTime")
    Report.shared.record(getVersion(), to: "ManagedInstallVersion")
    Report.shared.record(availableDiskSpace(), to: "AvailableDiskSpace")
    var consoleUser = getConsoleUser()
    if consoleUser.isEmpty {
        consoleUser = "<None>"
    }
    Report.shared.record(consoleUser, to: "ConsoleUser")
    recordLastRunWithNoErrors(endTime: endTime)
    Report.shared.save()

    // store the current pending update count and other data for munki-notifier
    savePendingUpdateTimes()
    let updateInfo = getPendingUpdateInfo()
    setPref("PendingUpdateCount", updateInfo.pendingUpdateCount)
    setPref("OldestUpdateDays", updateInfo.oldestUpdateDays)
    setPref("ForcedUpdateDueDate", updateInfo.forcedUpdateDueDate)

    // save application inventory data
    saveAppData()

    // run the Munki postflight script if it exists
    // if runtype is not defined -- we're being called by osinstall
    let postflightRuntype: String = if !runtype.isEmpty {
        runtype
    } else {
        "osinstall"
    }
    _ = await runPreOrPostScript(name: "postflight", runType: postflightRuntype)
}

/// Prints the current Munki configuration
func printConfig() {
    print("Current Munki configuration:")
    let maxPrefNameLen = CONFIG_KEY_NAMES.max(by: { $1.count > $0.count })?.count ?? 0
    let padding = "                                                  "
    for prefName in CONFIG_KEY_NAMES.sorted() {
        let value = pref(prefName)
        let level = getConfigLevel(BUNDLE_ID as String, prefName, value)
        var reprValue = "None"
        // it's hard to distinguish a boolean from a number in a CFPropertyList item,
        // so we look at the type of the default value if defined
        if let numberValue = value as? NSNumber {
            if DEFAULT_PREFS[prefName] is Bool {
                if numberValue != 0 {
                    reprValue = "True"
                } else {
                    reprValue = "False"
                }
            } else {
                reprValue = "\(numberValue)"
            }
        } else if let stringValue = value as? String {
            reprValue = "\"\(stringValue)\""
        } else if let arrayValue = value as? NSArray {
            reprValue = "\(arrayValue)"
        }
        // print(('%' + str(max_pref_name_len) + 's: %5s %s ') % (
        //       pref_name, repr_value, level))
        let paddedPrefName = (padding + prefName).suffix(maxPrefNameLen)
        print("\(paddedPrefName): \(reprValue) [\(level)]")
    }
}

/// Prints the current Munki configuration in plist format
func printConfigPlist() {
    var plist = [PlistDict]()
    for prefName in CONFIG_KEY_NAMES.sorted() {
        let value = pref(prefName)
        let level = getConfigLevel(BUNDLE_ID as String, prefName, value)
        var reprValue: Any = "None"
        if let value {
            reprValue = value
        }
        plist.append([
            "preference": prefName,
            "value": reprValue,
            "source": level,
        ])
    }
    print((try? plistToString(plist)) ?? "")
}
