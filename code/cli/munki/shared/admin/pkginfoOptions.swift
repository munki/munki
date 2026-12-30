//
//  pkginfoOptions.swift
//  munki
//
//  Created by Greg Neagle on 7/7/24.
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

import ArgumentParser
import Foundation

// Defines option groups for makepkginfo
// These are also used by munkiimport

/// Collect all our OptionGroups into a single struct
/// I don't love this because if options move into different groups we have to change other stuff
struct PkginfoOptions {
    var override: OverrideOptions
    var script: ScriptOptions
    var dmg: DragNDropOptions
    var pkg: ApplePackageOptions
    var force: UnattendedInstallOptions
    var deployment: DeploymentOptions
    var installs: GeneratingInstallsOptions
    var type: InstallerTypeOptions
    var other: AdditionalPkginfoOptions
    var hidden: HiddenPkginfoOptions
}

/// Supported restart actions
enum RestartAction: String, CaseIterable, ExpressibleByArgument {
    case None
    case RequireRestart
    case RecommendRestart
    case RequireLogout
}

/// Supported installer types for --installer-type argument
enum InstallerType: String, CaseIterable, ExpressibleByArgument {
    case copy_from_dmg
    case stage_os_installer
}

/// Supported values for architecture
enum SupportedArchitecture: String, CaseIterable, ExpressibleByArgument {
    case x86_64
    case arm64
}

/// Supported values for the download_on_low_data pkginfo key
enum DownloadOnLowData: String, CaseIterable, ExpressibleByArgument {
    case auto
    case always
    case never
}

/// Pkginfo Override Options
struct OverrideOptions: ParsableArguments {
    @Option(help: "Name to be used to refer to the installer item.")
    var name: String? = nil

    @Option(help: "Display name to be used for the installer item.")
    var displayname: String? = nil

    @Option(help: ArgumentHelp(
        "A description for the installer item. Can be a path to a file (plain text or html).",
        valueName: "text|path"
    ))
    var description: String? = nil

    @Option(help: ArgumentHelp("Version to use for the installer item.",
                               valueName: "version-string"))
    var pkgvers: String? = nil

    @Option(name: [.customLong("RestartAction")],
            help: "Specify a 'RestartAction' for the installer item.")
    var restartAction: RestartAction? = nil

    @Option(name: [.customLong("RestartActionForUninstall")],
            help: "Specify a 'RestartAction' for the installer item specific to uninstalling.")
    var restartActionForUninstall: RestartAction? = nil

    @Option(name: [.long, .customLong("uninstall_method")],
            help: "Specify an 'uninstall_method' for the installer item.  Default method depends on the package type: i.e.  drag-n-drop, Apple package, or an embedded uninstall script. Can be a path to a script on the client computer.")
    var uninstallMethod: String? = nil

    mutating func validate() throws {
        // validate pkgvers actually starts with a digit
        if let pkgvers, !"0123456789".contains(pkgvers.first ?? "X") {
            throw ValidationError("'pkgvers' must start with a digit!")
        }
    }
}

/// Options related to scripts
struct ScriptOptions: ParsableArguments {
    @Option(name: [.long, .customLong("installcheck_script")],
            help: ArgumentHelp("Path to an optional script to be run to determine if item should be installed. An exit code of 0 indicates installation should occur. Takes precedence over installs items and receipts.", valueName: "path"))
    var installcheckScript: String? = nil

    @Option(name: [.long, .customLong("uninstallcheck_script")],
            help: ArgumentHelp("Path to an optional script to be run to determine if item should be uninstalled. An exit code of 0 indicates installation should occur. Takes precedence over installs items and receipts.", valueName: "path"))
    var uninstallcheckScript: String? = nil

    @Option(name: [.long, .customLong("preinstall_script")],
            help: ArgumentHelp("Path to an optional script to be run before installation of the item.", valueName: "path"))
    var preinstallScript: String? = nil

    @Option(name: [.long, .customLong("postinstall_script")],
            help: ArgumentHelp("Path to an optional script to be run after installation of the item.", valueName: "path"))
    var postinstallScript: String? = nil

    @Option(name: [.long, .customLong("preuninstall_script")],
            help: ArgumentHelp("Path to an optional script to be run before removal of the item.", valueName: "path"))
    var preuninstallScript: String? = nil

    @Option(name: [.long, .customLong("postuninstall_script")],
            help: ArgumentHelp("Path to an optional script to be run after removal of the item.", valueName: "path"))
    var postuninstallScript: String? = nil

    @Option(name: [.long, .customLong("uninstall_script")],
            help: ArgumentHelp("Path to a script to be run in order to uninstall this item.", valueName: "path"))
    var uninstallScript: String? = nil

    @Option(name: [.long, .customLong("version_script")],
            help: ArgumentHelp("Path to a script to be run in order to determine the version of this item if it is presently installed.", valueName: "path"))
    var versionScript: String? = nil
}

/// "Drag-n-drop" Disk Image Options
struct DragNDropOptions: ParsableArguments {
    @Option(name: [.short, .customLong("itemname"),
                   .customShort("a"), .customLong("appname")],
            help: "Name or relative path of the item to be installed. Useful if there is more than one item at the root of the dmg or the item is located in a subdirectory. Absolute paths can be provided as well but they must point to an item located within the dmg.")
    var item: String? = nil

    @Option(name: .shortAndLong,
            help: ArgumentHelp("Path to which the item should be copied. Defaults to /Applications.", valueName: "path"))
    var destinationpath: String? = nil

    @Option(name: [.customLong("destinationitemname"), .customLong("destinationitem")],
            help: ArgumentHelp("Alternate name for which the item should be copied as. Specifying this option also alters the corresponding 'installs' item's path with the provided name.", valueName: "name"))
    var destitemname: String? = nil

    @Option(name: [.customShort("o"), .customLong("owner"), .customLong("user")],
            help: "Sets the owner of the copied item. The owner may be either a UID number or a UNIX short name. The owner will be set recursively on the item.")
    var user: String? = nil

    @Option(name: .shortAndLong,
            help: "Sets the group of the copied item. The group may be either a GID number or a name. The group will be set recursively on the item.")
    var group: String? = nil

    @Option(name: .shortAndLong,
            help: "Sets the mode of the copied item. The specified mode must be in symbolic form. See the manpage for chmod(1) for more information. The mode is applied recursively.")
    var mode: String? = nil

    mutating func validate() throws {
        if let item, !isPathInsideDiskImage(item) {
            throw ValidationError("'item' must be the path of an item inside the disk image, and can't contain '..'.")
        }
        if let mode, !isValidSymbolicMode(mode) {
            throw ValidationError("'mode' is invalid. Please provide a symbolic mode.")
        }
    }
}

/// Returns true if `path`, an item on a disk image (relative to the image, or starting with the
/// path where it's mounted), has no ".." component that could take it out of the image.
func isPathInsideDiskImage(_ path: String) -> Bool {
    return !path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
}

/// Returns true if `mode` is a symbolic mode for chmod, like "a+rX" or "o-w,go+rX": one or more
/// clauses separated by commas, each with who it applies to (u, g, o, a), then one or more operators (=, +, -) each
/// followed by permissions. All of `mode` must match; it ends up as an argument to chmod.
func isValidSymbolicMode(_ mode: String) -> Bool {
    let clause = "[augo]+([=+-][rstwxXugo]+)+"
    return mode.range(of: "^\(clause)(,\(clause))*$", options: .regularExpression) != nil
}

/// Apple package specific options
struct ApplePackageOptions: ParsableArguments {
    @Option(name: .shortAndLong,
            help: "If the installer item is a disk image containing multiple packages, or the package to be installed is not at the root of the mounted disk image, <pkgname> is a relative path from the root of the mounted disk image to the specific package to be installed.")
    var pkgname: String? = nil

    @Option(name: [.customShort("U"),
                   .long,
                   .customLong("uninstallerdmg"),
                   .customLong("uninstallerpkg"),
                   .customLong("uninstallpkg")],
            help: "<uninstalleritem> is a path to an uninstall package or a disk image containing an uninstall package.")
    var uninstalleritem: String? = nil

    @Flag(name: [.long,
                 .customLong("installer-choices-xml"),
                 .customLong("installer_choices_xml")],
          help: "Generate installer choices for distribution packages.")
    var installerChoices = false

    @Option(
        name: [.customShort("E"), .long, .customLong("installer_environment")],
        help: ArgumentHelp("Specifies a key/value pair to set environment variables for use by /usr/sbin/installer. A key/value pair of USER=CURRENT_CONSOLE_USER indicates that USER be set to the GUI user, otherwise root. Can be specified multiple times.", valueName: "key=value")
    )
    var installerEnvironment = [String]()

    var installerEnvironmentDict: [String: String] {
        var dict = [String: String]()
        for line in installerEnvironment {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                dict[String(parts[0])] = String(parts[1])
            }
        }
        return dict
    }

    mutating func validate() throws {
        if let problem = installerEnvironmentProblem(installerEnvironment) {
            throw ValidationError(problem)
        }
    }
}

/// Returns a description of what's wrong with the --installer_environment values given, or nil if
/// they're all fine. Each should be "key=value": the key can't be empty or contain whitespace or
/// control characters (the value can be anything, including empty), and a key can't be given twice.
func installerEnvironmentProblem(_ entries: [String]) -> String? {
    var keys = Set<String>()
    for entry in entries {
        let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return "'installer-environment' values must take the form of 'key=value', but \(entry.debugDescription) does not."
        }
        let key = String(parts[0])
        if key.isEmpty {
            return "'installer-environment' keys can't be empty, but \(entry.debugDescription) has no key."
        }
        if key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || $0.value < 0x20 || $0.value == 0x7F }) {
            return "'installer-environment' keys can't contain whitespace or control characters, but \(key.debugDescription) does."
        }
        if !keys.insert(key).inserted {
            return "'installer-environment' keys may not be repeated, but \(key.debugDescription) is."
        }
    }
    return nil
}

/// Forced/Unattended (install) options
struct UnattendedInstallOptions: ParsableArguments {
    @Flag(name: [.long, .customLong("unattended_install")],
          help: "Item can be installed without notifying the user.")
    var unattendedInstall = false

    @Flag(name: [.long, .customLong("unattended_uninstall")],
          help: "Item can be uninstalled without notifying the user.")
    var unattendedUninstall = false

    @Option(name: [.long, .customLong("force_install_after_date")],
            help: ArgumentHelp("Specify a date, in local time, after which the package will be forcefully installed. DATE format: yyyy-mm-ddThh:mm:ssZ Example: '2024-08-11T12:55:00Z' equates to 11 August 2024 at 12:55 PM local time.", valueName: "date"))
    var forceInstallAfterDate: String? = nil

    mutating func validate() throws {
        // make sure the date string can be parsed
        if let forceInstallAfterDate {
            let dateFormatter = ISO8601DateFormatter()
            if dateFormatter.date(from: forceInstallAfterDate) == nil {
                throw ValidationError("Can't parse 'force_install_after_date' into a date!")
            }
        }
    }
}

/// Options for a pkginfo's `deployment`, which rolls a version out to a growing percentage of machines
struct DeploymentOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Date, in local time, the deployment starts. DATE format: yyyy-mm-ddThh:mm:ssZ", valueName: "date"))
    var deploymentStart: String? = nil

    @Option(help: ArgumentHelp("Date, in local time, the deployment reaches 100%. DATE format: yyyy-mm-ddThh:mm:ssZ", valueName: "date"))
    var deploymentEnd: String? = nil

    @Option(help: ArgumentHelp("Percent of machines to add each weekday hour. Requires --deployment-start.", valueName: "n"))
    var deploymentPercentPerHour: Int? = nil

    @Option(help: ArgumentHelp("Percent of machines to add each weekday, spread across its hours. Requires --deployment-start.", valueName: "n"))
    var deploymentPercentPerDay: Int? = nil

    @Option(help: ArgumentHelp("Percent of machines to add each step. Requires --deployment-start and --deployment-step-hours.", valueName: "n"))
    var deploymentPercentPerStep: Int? = nil

    @Option(help: ArgumentHelp("Fixed percent of machines, raised by hand. --deployment-start is optional.", valueName: "n"))
    var deploymentPercent: Int? = nil

    @Option(help: ArgumentHelp("Weekday hours each step lasts. Only for --deployment-end and --deployment-percent-per-step.", valueName: "n"))
    var deploymentStepHours: Int? = nil

    /// Returns a date from an option. Only a Z date is accepted, since pkginfo dates
    /// mean local time and any other offset would be lost.
    private func parseDate(_ text: String, optionName: String) throws -> Date {
        guard text.hasSuffix("Z"), let date = ISO8601DateFormatter().date(from: text) else {
            throw ValidationError("Can't parse '\(optionName)' into a date!")
        }
        return date
    }

    /// Returns the value for the pkginfo's `deployment` key, or nil if no deployment options were given
    func pkginfoValue() throws -> PlistDict? {
        var deployment = PlistDict()
        if let deploymentStart {
            deployment["start"] = try parseDate(deploymentStart, optionName: "deployment-start")
        }
        if let deploymentEnd {
            deployment["end"] = try parseDate(deploymentEnd, optionName: "deployment-end")
        }
        deployment["percent_per_hour"] = deploymentPercentPerHour
        deployment["percent_per_day"] = deploymentPercentPerDay
        deployment["percent_per_step"] = deploymentPercentPerStep
        deployment["percent"] = deploymentPercent
        deployment["step_hours"] = deploymentStepHours
        return deployment.isEmpty ? nil : deployment
    }

    mutating func validate() throws {
        guard let deployment = try pkginfoValue() else { return }
        if deploymentPercent != nil, deploymentStepHours != nil {
            throw ValidationError("--deployment-step-hours can't be used with --deployment-percent")
        }
        do {
            _ = try Deployment(deployment)
        } catch {
            throw ValidationError("\(error)")
        }
    }
}

/// Options for generating `installs` items
struct GeneratingInstallsOptions: ParsableArguments {
    @Option(name: .shortAndLong,
            help: "Path to a filesystem item installed by this installer item, typically an application. This generates an 'installs' item for the pkginfo, to be used to determine if this software has been installed. Can be specified multiple times.")
    var file = [String]()
}

/// installer type options
struct InstallerTypeOptions: ParsableArguments {
    @Option(name: [.long, .customLong("installer_type")],
            help: "Specify an intended installer_type when the installer item could be one of multiple types. Currently supported only to specify the intended type when importing a macOS installer.")
    var installerType: InstallerType? = nil

    @Flag(help: "Indicates this pkginfo should have an 'installer_type' of 'nopkg'. Ignored if a package or dmg argument is supplied.")
    var nopkg = false
}

struct AdditionalPkginfoOptions: ParsableArguments {
    @Flag(help: "Indicates this package should be automatically removed if it is not listed in any applicable 'managed_installs'.")
    var autoremove = false

    @Flag(name: [.customLong("OnDemand")],
          help: "Indicates this package should be an OnDemand package. These items should only be used as optional_installs.")
    var onDemand = false

    @Option(name: [.long, .customLong("minimum_munki_version")],
            help: ArgumentHelp("Minimum version of Munki required to perform installation. Uses format produced by \'--version\' query from any Munki utility.", valueName: "version-string"))
    var minimumMunkiVersion: String? = nil

    @Option(name: [.long, .customLong("minimum_os_version")],
            help: ArgumentHelp("Minimum OS version for the installer item.",
                               valueName: "version-string"))
    var minimumOSVersion: String? = nil

    @Option(name: [.long, .customLong("maximum_os_version")],
            help: ArgumentHelp("Maximum OS version for the installer item.", valueName: "version-string"))
    var maximumOSVersion: String? = nil

    @Option(name: [.customLong("arch"),
                   .customLong("supported_architecture"),
                   .customLong("supported-architecture")],
            help: "Declares a supported architecture for the item. Can be specified multiple times to declare multiple supported architectures.")
    var supportedArchitectures = [SupportedArchitecture]()

    @Option(name: [.short, .long, .customLong("update_for")],
            help: ArgumentHelp("Specifies a Munki item for which the current package is an update. Can be specified multiple times to build an array of items.", valueName: "munki-item-name"))
    var updateFor = [String]()

    @Option(name: .shortAndLong,
            help: ArgumentHelp("Specifies a Munki item required by the current item. Can be specified multiple times to build an array of required items.", valueName: "munki-item-name"))
    var requires = [String]()

    @Option(name: [.short, .long, .customLong("blocking_application")],
            help: ArgumentHelp("Specifies an application that blocks installation. Can be specified multiple times to build an array of blocking applications.", valueName: "application-name"))
    var blockingApplication = [String]()

    @Option(name: .shortAndLong,
            help: "Specifies in which catalog the item should appear. The default is 'testing'. Can be specified multiple times to add the item to multiple catalogs.")
    var catalog = [String]()

    @Option(help: "Category for display in Managed Software Center.")
    var category: String? = nil

    @Option(help: "Developer name for display in Managed Software Center.")
    var developer: String? = nil

    @Option(name: [.customLong("icon"),
                   .customLong("iconname"),
                   .customLong("icon-name"),
                   .customLong("icon_name")],
            help: "Name of icon file for display in Managed Software Center.")
    var iconName: String? = nil

    @Option(help: ArgumentHelp("Specifies administrator provided notes to be embedded into the pkginfo. Can be a path to a file.", valueName: "text|path"))
    var notes: String? = nil

    @Option(name: [.long, .customLong("download_on_low_data")],
            help: "Specify whether this item should be downloaded on a low-data connection (cellular, personal hotspot, or an interface in Low Data Mode): 'always' (regardless of size), 'never', or 'auto' (follow the MaxSizeOverLowDataConnection size threshold). Defaults to 'auto' when omitted.")
    var downloadOnLowData: DownloadOnLowData? = nil

    mutating func validate() throws {
        // validate options with version strings actually start with a digit
        for optionItem in [minimumMunkiVersion, minimumOSVersion, maximumOSVersion] {
            if let optionItem, !"0123456789".contains(optionItem.first ?? "X") {
                throw ValidationError("Version strings must start with a digit!")
            }
        }
        // a catalog is a file in the repo's catalogs directory, so its name has to work as a file name
        for name in catalog where !isValidCatalogName(name) {
            throw ValidationError(invalidCatalogNameMessage(name))
        }
        if catalog.isEmpty {
            let defaultCatalog = defaultCatalogName(fromPref: adminPref("default_catalog"))
            if !isValidCatalogName(defaultCatalog) {
                throw ValidationError(invalidCatalogNameMessage(defaultCatalog) + " (It is the default_catalog preference.)")
            }
            catalog.append(defaultCatalog)
        }
    }
}

/// The catalog to use when none is given: the default_catalog preference, or "testing" if that is
/// missing or empty (`munkiimport --configure` stores an empty string if it is left blank)
func defaultCatalogName(fromPref pref: Any?) -> String {
    if let name = pref as? String, !name.isEmpty {
        return name
    }
    return "testing"
}

/// The message for a catalog name that can't be used
func invalidCatalogNameMessage(_ name: String) -> String {
    return "\(name.debugDescription) is not a valid catalog name. " +
        "A catalog name can't be empty or only whitespace, can't contain \"/\" or control characters, " +
        "and can't start with \".\"."
}

struct HiddenPkginfoOptions: ParsableArguments {
    @Flag(inversion: .prefixedNo)
    var printWarnings = true
}
