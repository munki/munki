//
//  launchdutilsTests.swift
//  munkiCLItesting
//
//  Created by Greg Neagle on 12/22/26.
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

private let PREFIX = "com.googlecode.munki."
private let INSTALL_HELPER_PREFIX = PREFIX + "installhelper-"

// MARK: daemons

private let appUsageDaemon = PREFIX + "appusaged"
private let appUsageDaemonPlist = "/Library/LaunchDaemons/\(appUsageDaemon).plist"

/// Munki's daemons, as installed, including the helper's own (which must never be touched)
private let daemonLabels = [
    PREFIX + "authrestartd",
    PREFIX + "logouthelper",
    PREFIX + "managedsoftwareupdate-check",
    PREFIX + "managedsoftwareupdate-install",
    PREFIX + "managedsoftwareupdate-manualcheck",
    appUsageDaemon,
    INSTALL_HELPER_PREFIX + "launchd",
    INSTALL_HELPER_PREFIX + "appusage",
]

private let daemonPlists = daemonLabels.map { "/Library/LaunchDaemons/\($0).plist" }

struct launchdLabelsToUnloadTests {
    private func unloadForDaemons(_ group: String, active: [String] = daemonLabels) -> [String] {
        return launchdLabelsToUnload(
            group: group, activeLabels: active, appUsageLabel: appUsageDaemon, protectedPrefix: INSTALL_HELPER_PREFIX
        )
    }

    @Test func appusageGroupUnloadsOnlyTheAppUsageDaemon() {
        #expect(unloadForDaemons("appusage") == [appUsageDaemon])
    }

    @Test func appusageGroupUnloadsNothingIfTheAppUsageDaemonIsNotRunning() {
        let others = daemonLabels.filter { $0 != appUsageDaemon }
        #expect(unloadForDaemons("appusage", active: others).isEmpty)
    }

    @Test func launchdGroupUnloadsEverythingExceptTheAppUsageDaemonAndTheHelpersOwnJobs() {
        #expect(unloadForDaemons("launchd") == [
            PREFIX + "authrestartd",
            PREFIX + "logouthelper",
            PREFIX + "managedsoftwareupdate-check",
            PREFIX + "managedsoftwareupdate-install",
            PREFIX + "managedsoftwareupdate-manualcheck",
        ])
    }

    @Test func theHelpersOwnJobsAreNeverUnloadedForEitherGroup() {
        for group in ["appusage", "launchd"] {
            let unloaded = unloadForDaemons(group)
            #expect(!unloaded.contains { $0.hasPrefix(INSTALL_HELPER_PREFIX) }, "group \(group)")
        }
    }

    @Test func theResultKeepsTheOrderOfTheActiveLabels() {
        let active = [PREFIX + "b", PREFIX + "a", PREFIX + "c"]
        #expect(launchdLabelsToUnload(group: "launchd", activeLabels: active, appUsageLabel: appUsageDaemon) == active)
    }

    @Test func withNoProtectedPrefixOnlyTheAppUsageJobIsSpared() {
        // user agents have no helper jobs of their own
        let agent = PREFIX + "app_usage_monitor"
        let active = [PREFIX + "MunkiStatus", agent, PREFIX + "ManagedSoftwareCenter"]
        #expect(launchdLabelsToUnload(group: "launchd", activeLabels: active, appUsageLabel: agent)
            == [PREFIX + "MunkiStatus", PREFIX + "ManagedSoftwareCenter"])
        #expect(launchdLabelsToUnload(group: "appusage", activeLabels: active, appUsageLabel: agent) == [agent])
    }

    @Test func nothingActiveMeansNothingToUnload() {
        #expect(unloadForDaemons("launchd", active: []).isEmpty)
        #expect(unloadForDaemons("appusage", active: []).isEmpty)
    }

    @Test func anUnknownGroupUnloadsNothing() {
        for group in ["", "all", "APPUSAGE", "Launchd", "<none>"] {
            #expect(unloadForDaemons(group).isEmpty, "group \(group.debugDescription)")
        }
    }
}

struct launchdPlistsToLoadTests {
    private func loadForDaemons(_ group: String, available: [String] = daemonPlists) -> [String] {
        return launchdPlistsToLoad(
            group: group, availablePlists: available, appUsagePlist: appUsageDaemonPlist,
            protectedFragment: INSTALL_HELPER_PREFIX
        )
    }

    @Test func appusageGroupLoadsOnlyTheAppUsagePlist() {
        #expect(loadForDaemons("appusage") == [appUsageDaemonPlist])
    }

    /// This used to load every Munki job, which would also have enabled any an admin had disabled
    @Test func appusageGroupLoadsNothingIfThereIsNoAppUsagePlist() {
        let withoutAppUsage = daemonPlists.filter { $0 != appUsageDaemonPlist }
        #expect(!withoutAppUsage.isEmpty)
        #expect(loadForDaemons("appusage", available: withoutAppUsage).isEmpty)
    }

    @Test func appusageGroupLoadsNothingIfThereAreNoPlistsAtAll() {
        #expect(loadForDaemons("appusage", available: []).isEmpty)
    }

    @Test func launchdGroupLoadsEverythingExceptTheAppUsagePlistAndTheHelpersOwn() {
        #expect(loadForDaemons("launchd") == [
            "/Library/LaunchDaemons/\(PREFIX)authrestartd.plist",
            "/Library/LaunchDaemons/\(PREFIX)logouthelper.plist",
            "/Library/LaunchDaemons/\(PREFIX)managedsoftwareupdate-check.plist",
            "/Library/LaunchDaemons/\(PREFIX)managedsoftwareupdate-install.plist",
            "/Library/LaunchDaemons/\(PREFIX)managedsoftwareupdate-manualcheck.plist",
        ])
    }

    @Test func launchdGroupLoadsEverythingElseWhenThereIsNoAppUsagePlist() {
        let withoutAppUsage = daemonPlists.filter { $0 != appUsageDaemonPlist }
        #expect(loadForDaemons("launchd", available: withoutAppUsage).count == 5)
    }

    @Test func theHelpersOwnPlistsAreNeverLoadedForEitherGroup() {
        for group in ["appusage", "launchd"] {
            #expect(!loadForDaemons(group).contains { $0.contains(INSTALL_HELPER_PREFIX) }, "group \(group)")
        }
    }

    @Test func aHelperPlistIsNeverLoadedEvenIfItIsTheOnlyOneAvailable() {
        let helperOnly = ["/Library/LaunchDaemons/\(INSTALL_HELPER_PREFIX)launchd.plist"]
        #expect(loadForDaemons("launchd", available: helperOnly).isEmpty)
        #expect(loadForDaemons("appusage", available: helperOnly).isEmpty)
    }

    @Test func theResultKeepsTheOrderOfTheAvailablePlists() {
        let available = ["/L/\(PREFIX)b.plist", "/L/\(PREFIX)a.plist", "/L/\(PREFIX)c.plist"]
        #expect(launchdPlistsToLoad(group: "launchd", availablePlists: available, appUsagePlist: "/L/none.plist") == available)
    }

    @Test func userAgentsWorkTheSameWay() {
        let agentPlist = "/Library/LaunchAgents/\(PREFIX)app_usage_monitor.plist"
        let others = ["/Library/LaunchAgents/\(PREFIX)MunkiStatus.plist", "/Library/LaunchAgents/\(PREFIX)ManagedSoftwareCenter.plist"]
        let all = others + [agentPlist]
        #expect(launchdPlistsToLoad(group: "appusage", availablePlists: all, appUsagePlist: agentPlist) == [agentPlist])
        #expect(launchdPlistsToLoad(group: "appusage", availablePlists: others, appUsagePlist: agentPlist).isEmpty)
        #expect(launchdPlistsToLoad(group: "launchd", availablePlists: all, appUsagePlist: agentPlist) == others)
    }

    @Test func anUnknownGroupLoadsNothing() {
        for group in ["", "all", "APPUSAGE", "Launchd", "<none>"] {
            #expect(loadForDaemons(group).isEmpty, "group \(group.debugDescription)")
        }
    }

    @Test func theTwoGroupsTogetherCoverEveryPlistExceptTheHelpersOwnExactlyOnce() {
        let appusage = loadForDaemons("appusage")
        let launchd = loadForDaemons("launchd")
        #expect(Set(appusage).isDisjoint(with: launchd))
        let everythingButTheHelpers = daemonPlists.filter { !$0.contains(INSTALL_HELPER_PREFIX) }
        #expect(Set(appusage + launchd) == Set(everythingButTheHelpers))
    }
}

// MARK: writing the plist

/// A scratch directory that is removed afterward
private final class PlistScratch {
    let root: String

    init() throws {
        root = ((NSTemporaryDirectory() as NSString).resolvingSymlinksInPath as NSString)
            .appendingPathComponent("launchdgroupsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    deinit {
        // in case a test left the directory read-only
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ name: String) -> String {
        return root + "/" + name
    }
}

struct writeLaunchdPlistTests {
    private let job: [String: Any] = [
        "Label": "com.googlecode.munki.installhelper-launchd",
        "ProgramArguments": ["/usr/local/munki/libexec/installhelper"],
        "RunAtLoad": true,
        "EnvironmentVariables": ["INSTALLHELPER_RUN_TYPE": "launchd"],
    ]
    private let me = Int(getuid())
    private let myGroup = Int(getgid())

    private func attributes(_ path: String) throws -> [FileAttributeKey: Any] {
        return try FileManager.default.attributesOfItem(atPath: path)
    }

    @Test func writesAPlistThatReadsBackTheSame() throws {
        let scratch = try PlistScratch()
        try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: me, group: myGroup)
        let read = try #require(try readPlist(fromFile: scratch.path("job.plist")) as? PlistDict)
        #expect(read["Label"] as? String == "com.googlecode.munki.installhelper-launchd")
        #expect(read["RunAtLoad"] as? Bool == true)
        #expect(read["ProgramArguments"] as? [String] == ["/usr/local/munki/libexec/installhelper"])
        #expect((read["EnvironmentVariables"] as? [String: String])?["INSTALLHELPER_RUN_TYPE"] == "launchd")
    }

    @Test func givesThePlistTheModeLaunchdRequires() throws {
        let scratch = try PlistScratch()
        try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: me, group: myGroup)
        #expect(try attributes(scratch.path("job.plist"))[.posixPermissions] as? Int == 0o644)
    }

    @Test func givesThePlistTheRequestedOwnerAndGroup() throws {
        let scratch = try PlistScratch()
        try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: me, group: myGroup)
        let attrs = try attributes(scratch.path("job.plist"))
        #expect(attrs[.ownerAccountID] as? Int == me)
        #expect(attrs[.groupOwnerAccountID] as? Int == myGroup)
    }

    @Test func replacesAnExistingPlistAndFixesItsMode() throws {
        let scratch = try PlistScratch()
        try "old contents".write(toFile: scratch.path("job.plist"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratch.path("job.plist"))
        try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: me, group: myGroup)
        #expect(try readPlist(fromFile: scratch.path("job.plist")) is PlistDict)
        #expect(try attributes(scratch.path("job.plist"))[.posixPermissions] as? Int == 0o644)
    }

    // MARK: failures

    @Test func aDirectoryThatDoesNotExistIsAnErrorAndLeavesNothingBehind() throws {
        let scratch = try PlistScratch()
        #expect(throws: (any Error).self) {
            try writeLaunchdPlist(job, toFile: scratch.path("missing/job.plist"), owner: me, group: myGroup)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.path("missing")))
    }

    /// root can write to a read-only directory, so this can't fail as root
    @Test(.enabled(if: getuid() != 0))
    func aFailedWriteLeavesAnExistingPlistAlone() throws {
        let scratch = try PlistScratch()
        try "the old plist".write(toFile: scratch.path("job.plist"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scratch.root)
        #expect(throws: (any Error).self) {
            try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: me, group: myGroup)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.root)
        #expect(try String(contentsOfFile: scratch.path("job.plist"), encoding: .utf8) == "the old plist")
    }

    /// A plist with the wrong owner is no use to launchd. This one is written, but it can't be given
    /// to root, because we aren't root, which is the same failure setting the owner can have anywhere.
    /// root can give a file to root, so this can't fail as root
    @Test(.enabled(if: getuid() != 0))
    func aPlistThatCannotBeGivenTheRightOwnerIsRemovedAgain() throws {
        let scratch = try PlistScratch()
        #expect(throws: (any Error).self) {
            try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: 0, group: 0)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.path("job.plist")))
    }

    @Test(.enabled(if: getuid() != 0))
    func noTemporaryFilesAreLeftBehindWhenTheOwnerCannotBeSet() throws {
        let scratch = try PlistScratch()
        #expect(throws: (any Error).self) {
            try writeLaunchdPlist(job, toFile: scratch.path("job.plist"), owner: 0, group: 0)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.root).isEmpty)
    }
}

// MARK: waiting for managedsoftwareupdate

struct describeDurationTests {
    @Test func secondsMinutesAndHours() {
        #expect(describeDuration(0) == "0s")
        #expect(describeDuration(45) == "45s")
        #expect(describeDuration(60) == "1m 00s")
        #expect(describeDuration(425) == "7m 05s")
        #expect(describeDuration(3600) == "1h 00m 00s")
        #expect(describeDuration(7390) == "2h 03m 10s")
        #expect(describeDuration(100_000) == "27h 46m 40s")
    }

    @Test func fractionsAreDroppedAndNegativesAreZero() {
        #expect(describeDuration(59.9) == "59s")
        #expect(describeDuration(-5) == "0s")
    }
}

/// Plays the process we're waiting for, the clock and the log
private final class FakeWait {
    /// what runningPid returns on each call, one entry per call, then nil forever
    var pids: [Int32?]
    var clock = 1000.0
    var sleeps = [TimeInterval]()
    var logs = [(time: TimeInterval, message: String)]()
    var checks = 0

    init(pids: [Int32?]) {
        self.pids = pids
    }

    func run(interval: TimeInterval = 10, logEvery: TimeInterval = 300) {
        waitUntilNotRunning(
            "managedsoftwareupdate",
            runningPid: {
                checks += 1
                return pids.isEmpty ? nil : pids.removeFirst()
            },
            interval: interval,
            logEvery: logEvery,
            sleep: { seconds in
                sleeps.append(seconds)
                clock += seconds
            },
            now: { clock },
            log: { logs.append((clock, $0)) }
        )
    }

    var messages: [String] {
        logs.map(\.message)
    }
}

struct waitUntilNotRunningTests {
    @Test func doesNotWaitWhenItIsNotRunning() {
        let wait = FakeWait(pids: [nil])
        wait.run()
        #expect(wait.sleeps.isEmpty)
        #expect(wait.messages == ["managedsoftwareupdate is not running, proceeding..."])
    }

    @Test func waitsUntilItExits() {
        let wait = FakeWait(pids: [123, 123, 123, nil])
        wait.run()
        #expect(wait.sleeps == [10, 10, 10])
        #expect(wait.checks == 4)
    }

    @Test func aShortWaitIsLoggedOnceAtTheStartAndOnceAtTheEnd() {
        let wait = FakeWait(pids: [123, 123, 123, 123, nil])
        wait.run()
        #expect(wait.messages.count == 2)
        #expect(wait.messages[0].contains("running as pid 123"))
        #expect(wait.messages[1].contains("not running, proceeding"))
        #expect(wait.messages[1].contains("waited 40s"))
    }

    /// This used to be four lines every ten seconds, for as long as it took
    @Test func aVeryLongWaitStillGivesAShortLog() {
        // ten hours: 3,600 checks, ten seconds apart
        let wait = FakeWait(pids: Array(repeating: Int32(4242), count: 3600))
        wait.run()
        #expect(wait.checks == 3601)
        // start, end, and one every five minutes (120) in between, not 4 per check (14,400)
        #expect(wait.messages.count <= 125)
        #expect(wait.messages.count >= 100)
    }

    @Test func progressIsLoggedNoMoreOftenThanTheLogInterval() {
        let wait = FakeWait(pids: Array(repeating: Int32(7), count: 1000))
        wait.run(interval: 10, logEvery: 300)
        let progress = wait.logs.filter { $0.message.hasPrefix("Still waiting") }
        #expect(progress.count > 5)
        for (earlier, later) in zip(progress, progress.dropFirst()) {
            #expect(later.time - earlier.time >= 300)
        }
    }

    @Test func progressMessagesSayHowLongWeHaveWaited() {
        let wait = FakeWait(pids: Array(repeating: Int32(7), count: 100))
        wait.run()
        let progress = wait.messages.filter { $0.hasPrefix("Still waiting") }
        #expect(progress.first?.contains("5m 00s so far") == true)
        #expect(progress.first?.contains("pid 7") == true)
    }

    @Test func aDifferentProcessIsNoticedAndLogged() {
        let wait = FakeWait(pids: [100, 100, 200, 200, nil])
        wait.run()
        #expect(wait.messages.contains { $0.contains("now running as pid 200") })
        #expect(wait.messages.filter { $0.contains("pid 100") }.count == 1)
    }

    @Test func aNewProcessRestartsTheQuietPeriod() {
        // 100 for 290 seconds, then 200: no progress line is due right after the change
        let wait = FakeWait(pids: Array(repeating: Int32(100), count: 29) + Array(repeating: Int32(200), count: 20))
        wait.run()
        #expect(wait.messages.contains { $0.contains("now running as pid 200") })
        #expect(!wait.messages.contains { $0.hasPrefix("Still waiting") && $0.contains("pid 200") && $0.contains("5m 00s") })
    }

    @Test func checksAtTheRequestedInterval() {
        let wait = FakeWait(pids: [1, 1, nil])
        wait.run(interval: 2.5)
        #expect(wait.sleeps == [2.5, 2.5])
    }

    @Test func theStartMessageSaysHowOftenItChecks() {
        let wait = FakeWait(pids: [1, nil])
        wait.run(interval: 10)
        #expect(wait.messages[0].contains("checking every 10 seconds"))
    }

    @Test func theLogNamesThePidAndNotTheWholeProcessRecord() {
        let wait = FakeWait(pids: [555, nil])
        wait.run()
        #expect(wait.messages[0].contains("pid 555."))
        #expect(!wait.messages.joined().contains("UNIXProcessInfo"))
    }

    @Test func aLogIntervalLongerThanTheWaitMeansNoProgressMessages() {
        let wait = FakeWait(pids: Array(repeating: Int32(9), count: 50))
        wait.run(interval: 10, logEvery: 100_000)
        #expect(wait.messages.count == 2)
    }
}

// MARK: reading launchctl output

/// `launchctl list`, in its real format: PID, status and label, separated by tabs
private let launchctlListOutput = [
    "PID\tStatus\tLabel",
    "-\t0\tcom.apple.SafariHistoryServiceAgent",
    "94331\t0\tcom.apple.progressd",
    "-\t0\tcom.googlecode.munki.munki-notifier",
    "40689\t-9\tcom.googlecode.munki.app_usage_monitor",
    "-\t0\tcom.googlecode.munki.ManagedSoftwareCenter",
    "-\t0\tcom.apple.enhancedloggingd",
].joined(separator: "\n") + "\n"

/// `launchctl print <domain>`, in its real format (trimmed): a block for each section, with the
/// jobs as rows in "services"
private let launchctlPrintOutput = [
    "system = {",
    "\ttype = system",
    "\thandle = 0",
    "\tservices = {",
    "\t\t       0      0 \tcom.apple.xpc.launchd.domain.system",
    "\t\t       0      0 \tcom.googlecode.munki.authrestartd",
    "\t\t   40689   (cs) \tcom.googlecode.munki.app_usage_monitor",
    "\t\t       0      - \tcom.googlecode.munki.logouthelper",
    "\t\t   12345      0 \tcom.apple.cfprefsd.xpc.daemon",
    "\t}",
    "",
    "\tunmanaged processes = {",
    "\t}",
    "",
    "\tdisabled services = {",
    "\t\t\"com.googlecode.munki.logouthelper\" => enabled",
    "\t\t\"com.googlecode.munki.managedsoftwareupdate-check\" => disabled",
    "\t}",
    "}",
].joined(separator: "\n") + "\n"

private let munkiPrefix = "com.googlecode.munki."

struct munkiLabelsInLaunchctlListTests {
    @Test func findsTheMunkiLabelsInOrder() {
        #expect(munkiLabels(inLaunchctlList: launchctlListOutput, prefix: munkiPrefix) == [
            "com.googlecode.munki.munki-notifier",
            "com.googlecode.munki.app_usage_monitor",
            "com.googlecode.munki.ManagedSoftwareCenter",
        ])
    }

    @Test func theHeaderRowIsNotALabel() {
        #expect(munkiLabels(inLaunchctlList: "PID\tStatus\tLabel\n", prefix: munkiPrefix).isEmpty)
    }

    @Test func otherLabelsAreIgnored() {
        let output = "-\t0\tcom.apple.foo\n123\t0\torg.example.bar\n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func aMissingPidOrANegativeStatusIsFine() {
        let output = "-\t0\tcom.googlecode.munki.a\n77\t-9\tcom.googlecode.munki.b\n88\t78\tcom.googlecode.munki.c\n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix).count == 3)
    }

    @Test func spacesAsWellAsTabsSeparateTheFields() {
        let output = "  -     0   com.googlecode.munki.a  \n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix) == ["com.googlecode.munki.a"])
    }

    @Test func trailingSpacesDoNotBecomePartOfTheLabel() {
        let output = "-\t0\tcom.googlecode.munki.a   \t \n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix) == ["com.googlecode.munki.a"])
    }

    @Test func aLineNeedsAllThreeFields() {
        // only a status and a label, or only a label: not a job row
        let output = "0\tcom.googlecode.munki.a\ncom.googlecode.munki.b\n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func theLabelMustBeginWithThePrefix() {
        let output = "-\t0\torg.example.com.googlecode.munki.a\n-\t0\tcom.googlecode.munkix\n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func emptyOutputAndBlankLinesGiveNothing() {
        #expect(munkiLabels(inLaunchctlList: "", prefix: munkiPrefix).isEmpty)
        #expect(munkiLabels(inLaunchctlList: "\n\n\n", prefix: munkiPrefix).isEmpty)
    }

    @Test func aLabelListedTwiceIsReturnedTwice() {
        let output = "-\t0\tcom.googlecode.munki.a\n-\t0\tcom.googlecode.munki.a\n"
        #expect(munkiLabels(inLaunchctlList: output, prefix: munkiPrefix).count == 2)
    }

    @Test func aDifferentPrefixSelectsDifferentLabels() {
        #expect(munkiLabels(inLaunchctlList: launchctlListOutput, prefix: "com.apple.") == [
            "com.apple.SafariHistoryServiceAgent", "com.apple.progressd", "com.apple.enhancedloggingd",
        ])
    }

    @Test func outputWithoutATrailingNewlineIsRead() {
        #expect(munkiLabels(inLaunchctlList: "-\t0\tcom.googlecode.munki.a", prefix: munkiPrefix).count == 1)
    }
}

struct munkiLabelsInLaunchctlPrintTests {
    @Test func findsTheMunkiJobsInTheServicesSection() {
        #expect(munkiLabels(inLaunchctlPrint: launchctlPrintOutput, prefix: munkiPrefix) == [
            "com.googlecode.munki.authrestartd",
            "com.googlecode.munki.app_usage_monitor",
            "com.googlecode.munki.logouthelper",
        ])
    }

    @Test func aFlagInTheStatusColumnDoesNotMatter() {
        // "(cs)" is in the status column of the running job's row
        let output = "\t\t   40689   (cs) \tcom.googlecode.munki.app_usage_monitor\n"
        #expect(munkiLabels(inLaunchctlPrint: output, prefix: munkiPrefix) == ["com.googlecode.munki.app_usage_monitor"])
    }

    @Test func linesThatOnlyMentionALabelAreNotJobs() {
        let output = [
            "\t\t\"com.googlecode.munki.logouthelper\" => enabled",
            "\t\t\"com.googlecode.munki.managedsoftwareupdate-check\" => disabled",
        ].joined(separator: "\n")
        #expect(munkiLabels(inLaunchctlPrint: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func sectionHeadersAreNotLabels() {
        let output = "system = {\n\tservices = {\n\t}\n\tdisabled services = {\n\t}\n}\n"
        #expect(munkiLabels(inLaunchctlPrint: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func otherLabelsAreIgnored() {
        #expect(munkiLabels(inLaunchctlPrint: launchctlPrintOutput, prefix: "org.example.").isEmpty)
        #expect(munkiLabels(inLaunchctlPrint: launchctlPrintOutput, prefix: "com.apple.") == [
            "com.apple.xpc.launchd.domain.system", "com.apple.cfprefsd.xpc.daemon",
        ])
    }

    /// unlike `launchctl list`, a line doesn't need three fields (a loginwindow job might have only a label)
    @Test func aLineWithJustALabelCounts() {
        #expect(munkiLabels(inLaunchctlPrint: "com.googlecode.munki.a\n", prefix: munkiPrefix) == ["com.googlecode.munki.a"])
    }

    @Test func aDomainWithNoJobsGivesNothing() {
        let output = "loginwindow = {\n\ttype = login window\n\tservices = {\n\t}\n}\n"
        #expect(munkiLabels(inLaunchctlPrint: output, prefix: munkiPrefix).isEmpty)
    }

    @Test func emptyOutputGivesNothing() {
        #expect(munkiLabels(inLaunchctlPrint: "", prefix: munkiPrefix).isEmpty)
    }

    @Test func theErrorMessageForADomainWeCannotPrintGivesNothing() {
        // what launchctl says (on stdout/stderr) when we're not at the loginwindow
        #expect(munkiLabels(inLaunchctlPrint: "Could not print domain: 1: Operation not permitted\n", prefix: munkiPrefix).isEmpty)
    }

    /// Today the parser takes any line that ends in a label, in any section, and Munki's labels are
    /// only in "services". This documents that, so a change to it is a decision and not an accident.
    @Test func aLabelAtTheEndOfALineInAnotherSectionIsAlsoFound() {
        let output = "\tservices = {\n\t}\n\tsomething else = {\n\t\t  x  y  com.googlecode.munki.a\n\t}\n"
        #expect(munkiLabels(inLaunchctlPrint: output, prefix: munkiPrefix) == ["com.googlecode.munki.a"])
    }

    @Test func theLoginwindowLabelsCanBeSubtractedFromTheDaemonLabels() {
        // how getMunkiLaunchdLabels uses the two parsers together
        let daemons = munkiLabels(inLaunchctlList: launchctlListOutput, prefix: munkiPrefix)
        let loginwindow = munkiLabels(inLaunchctlPrint: launchctlPrintOutput, prefix: munkiPrefix)
        let onlyDaemons = daemons.filter { !loginwindow.contains($0) }
        #expect(onlyDaemons == [
            "com.googlecode.munki.munki-notifier", "com.googlecode.munki.ManagedSoftwareCenter",
        ])
    }
}

struct isMunkiLaunchdPlistNameTests {
    @Test func theRealMunkiPlistNamesMatch() {
        for name in [
            "com.googlecode.munki.managedsoftwareupdate-check.plist",
            "com.googlecode.munki.authrestartd.plist",
            "com.googlecode.munki.installhelper-launchd.plist",
            "com.googlecode.munki.app_usage_monitor.plist",
            "com.googlecode.munki.ManagedSoftwareCenter.plist",
        ] {
            #expect(isMunkiLaunchdPlistName(name, prefix: munkiPrefix), "\(name)")
        }
    }

    @Test func otherPlistsDoNot() {
        for name in [
            "com.apple.something.plist",
            "org.example.com.googlecode.munki.foo.plist",
            "com.googlecode.munkifoo.plist", // no dot after "munki"
            "com.googlecode.munki.plist", // nothing between the prefix and ".plist"
            "com.googlecode.munki.foo.plist.bak",
            "com.googlecode.munki.foo.txt",
            "com.googlecode.munki.foo",
            "COM.GOOGLECODE.MUNKI.foo.plist",
            "com.googlecode.munki.foo.PLIST",
            ".DS_Store",
            "",
        ] {
            #expect(!isMunkiLaunchdPlistName(name, prefix: munkiPrefix), "\(name.debugDescription)")
        }
    }

    @Test func theMatchIsOnTheFileNameAndNotAPath() {
        #expect(!isMunkiLaunchdPlistName("/Library/LaunchDaemons/com.googlecode.munki.foo.plist", prefix: munkiPrefix))
    }

    @Test func aNameWithPatternCharactersStillMatchesAfterThePrefix() {
        #expect(isMunkiLaunchdPlistName("com.googlecode.munki.a[b]*?.plist", prefix: munkiPrefix))
    }
}

struct launchAgentTypeTests {
    @Test func aPlistThatCouldNotBeReadIsInvalid() {
        #expect(launchAgentType(forPlist: nil) == .invalid)
    }

    @Test func aPlistWithoutALabelIsInvalid() {
        #expect(launchAgentType(forPlist: ["ProgramArguments": ["/bin/true"]]) == .invalid)
        #expect(launchAgentType(forPlist: [:]) == .invalid)
    }

    @Test func aLabelThatIsNotAStringIsInvalid() {
        #expect(launchAgentType(forPlist: ["Label": 5]) == .invalid)
        #expect(launchAgentType(forPlist: ["Label": ["a"]]) == .invalid)
    }

    @Test func anOrdinaryAgentIsAUserAgent() {
        #expect(launchAgentType(forPlist: ["Label": "com.googlecode.munki.a"]) == .user)
    }

    @Test func aLoginWindowSessionTypeMakesItALoginwindowAgent() {
        let plist: PlistDict = ["Label": "com.googlecode.munki.MunkiStatus", "LimitLoadToSessionType": "LoginWindow"]
        #expect(launchAgentType(forPlist: plist) == .loginwindow)
    }

    @Test func aListOfSessionTypesIncludingLoginWindowMakesItALoginwindowAgent() {
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": ["LoginWindow"]]) == .loginwindow)
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": ["Aqua", "LoginWindow"]]) == .loginwindow)
    }

    @Test func otherSessionTypesAreUserAgents() {
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": "Aqua"]) == .user)
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": ["Aqua"]]) == .user)
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": []]) == .user)
    }

    @Test func theSessionTypeIsCaseSensitive() {
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": "loginwindow"]) == .user)
    }

    @Test func aSessionTypeOfTheWrongKindIsIgnored() {
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": 5]) == .user)
        #expect(launchAgentType(forPlist: ["Label": "a", "LimitLoadToSessionType": [1, 2]]) == .user)
    }
}
