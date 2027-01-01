//
//  MSCLocalization.swift
//  Managed Software Center
//
//  Copyright © 2026-2027 The Munki Project. All rights reserved.
//

import Foundation

// Admins can override any localized string shown by Managed Software Center
// by adding a strings/<lang>.lproj/Localizable.strings file to custom.zip
// in client_resources. Only the keys to be changed need to be present.
//
// When updating Localizable.strings, run genstrings with
// `-s MSCLocalizedString` so these calls are picked up.

private var _string_overrides: [String: String]?
private let _string_overrides_lock = NSLock()

func clearLocalizedStringOverrides() {
    // called when custom resources are (re-)extracted
    _string_overrides_lock.lock()
    _string_overrides = nil
    _string_overrides_lock.unlock()
}

private func loadLocalizedStringOverrides() -> [String: String]? {
    // returns nil if our html dir isn't available (yet)
    let dir = html_dir()
    if dir.isEmpty {
        return nil
    }
    let custom_dir = NSString.path(withComponents: [dir, "custom", "strings"])
    // Use the localization MSC is actually running in, so overrides never
    // mix languages with the built-in strings
    var languages = [String]()
    if let current = Bundle.main.preferredLocalizations.first {
        languages.append(current)
        // fall back from a regional variant (en_GB) to the base language (en)
        if let base = current.components(separatedBy: CharacterSet(charactersIn: "_-")).first,
           base != current {
            languages.append(base)
        }
    }
    for language in languages {
        let path = NSString.path(
            withComponents: [custom_dir, language + ".lproj", "Localizable.strings"])
        // NSDictionary reads the .strings format; we don't use Bundle(path:)
        // because Bundle caches its strings and would ignore a refreshed custom.zip
        if let overrides = NSDictionary(contentsOfFile: path) as? [String: String] {
            msc_debug_log("Using localized string overrides from \(path)")
            return overrides
        }
        if FileManager.default.fileExists(atPath: path) {
            msc_debug_log("Could not read localized string overrides from \(path)")
        }
    }
    return [String: String]()
}

private func localizedStringOverride(_ key: String) -> String? {
    _string_overrides_lock.lock()
    var overrides = _string_overrides
    _string_overrides_lock.unlock()
    if overrides == nil {
        // load outside the lock: the first call to html_dir() extracts
        // custom.zip, which calls clearLocalizedStringOverrides()
        overrides = loadLocalizedStringOverrides()
        _string_overrides_lock.lock()
        _string_overrides = overrides
        _string_overrides_lock.unlock()
    }
    return overrides?[key]
}

func MSCLocalizedString(_ key: String, comment: String) -> String {
    // drop-in replacement for NSLocalizedString that honors admin overrides
    if let override = localizedStringOverride(key) {
        return override
    }
    return Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

func MSCLocalizedRuntimeString(_ key: String) -> String {
    // like MSCLocalizedString, for keys only known at runtime (status messages
    // from managedsoftwareupdate, item notes). Separate name so genstrings
    // does not try to extract these.
    if let override = localizedStringOverride(key) {
        return override
    }
    return Bundle.main.localizedString(forKey: key, value: key, table: nil)
}
