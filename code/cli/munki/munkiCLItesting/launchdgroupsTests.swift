//
//  launchdgroupsTests.swift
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

    // This used to load every Munki job, which would also have enabled any an admin had disabled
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
