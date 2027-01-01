//
//  MUfind.swift
//  manifestutil
//
//  Created by Greg Neagle on 4/15/25.
//  Copyright 2024-2027 The Munki Project. All rights reserved.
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

/// Searches one level of a manifest (the top level, or one conditional_items entry) for `findText`
/// (which must already be uppercased), printing matches and recursing into conditional_items.
/// `context` describes where in the manifest `dict` is, e.g. ["conditional_items: machine_type == \"laptop\""].
/// Returns the number of matches found.
private func searchManifestDict(
    _ upperFindText: String, in dict: PlistDict, manifestName: String, section: String, context: [String] = []
) -> Int {
    var count = 0
    // if section is not specified, check all sections, otherwise just the one
    let sectionsToCheck = section.isEmpty ? dict.keys.sorted() : [section]
    for key in sectionsToCheck {
        var items = [String]()
        if let sectionItems = dict[key] as? [String] {
            items = sectionItems
        } else if let item = dict[key] as? String {
            items = [item]
        }
        for item in items where item.uppercased().contains(upperFindText) {
            count += 1
            // print where we found it along with the manifest name
            let location = section.isEmpty ? context + [key] : context
            if location.isEmpty {
                print("\(manifestName): \(item)")
            } else {
                print("\(manifestName) (\(location.joined(separator: ", "))): \(item)")
            }
        }
    }
    // conditional items can contain any of the sections, and more conditional items
    for conditionalItem in dict["conditional_items"] as? [PlistDict] ?? [] {
        let condition = conditionalItem["condition"] as? String ?? ""
        count += searchManifestDict(
            upperFindText,
            in: conditionalItem,
            manifestName: manifestName,
            section: section,
            context: context + ["conditional_items: \(condition)"]
        )
    }
    return count
}

/// find text in manifests, optionally limiting the search to a single section.
/// Returns false if the manifests couldn't be listed.
func findTextInManifests(repo: Repo, findText: String, section: String = "") async -> Bool {
    var count = 0
    guard let manifestNames = await getManifestNames(repo: repo) else {
        return false
    }
    let upperFindText = findText.uppercased()
    for name in manifestNames {
        guard let manifest = await getManifest(repo: repo, name: name) else {
            continue
        }
        count += searchManifestDict(upperFindText, in: manifest, manifestName: name, section: section)
    }
    print("\(count) matches found.")
    return true
}

/// Finds text in manifests
extension ManifestUtil {
    struct Find: AsyncParsableCommand {
        static var configuration = CommandConfiguration(
            abstract: "Finds text in manifests"
        )

        @Option(help: ArgumentHelp("Limit the search to a specific manifest section",
                                   valueName: "manifest-section"))
        var section: String = ""

        @Argument(help: ArgumentHelp("Text to find",
                                     valueName: "find-text"))
        var findText: String

        func run() async throws {
            let repo = try sharedRepo()
            if await !findTextInManifests(repo: repo, findText: findText, section: section) {
                throw ExitCode.failure
            }
        }
    }
}
