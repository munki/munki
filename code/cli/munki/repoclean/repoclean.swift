//
//  repoclean.swift
//  repoclean
//
//  Created by Greg Neagle on 11/18/24.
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

@main
struct RepoClean: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "repoclean",
        abstract: "Cleans up older packages and pkginfos from a repo"
    )

    @Flag(name: [.long, .customShort("V")],
          help: "Print the version of the munki tools and exit.")
    var version = false

    @Option(name: .shortAndLong,
            help: "Keep this many versions of a specific variation.")
    var keep = 2

    @Flag(name: .long,
          help: "Show all items even if none will be deleted.")
    var showAll = false

    @Option(name: [.customLong("repo-url"), .customLong("repo_url")],
            help: "Optional repo URL. Supply this or a repo_path as an argument.")
    var repoURL = ""

    @Option(name: .long,
            help: "Specify a custom plugin to connect to the Munki repo.")
    var plugin = "FileRepo"

    @Flag(name: .shortAndLong,
          help: "Do not prompt for confirmation before deleting repo items. Use with caution.")
    var auto = false

    @Flag(name: .long,
          help: "Don't delete, or ask about deleting, items in pkgs that no pkginfo item refers to.")
    var skipOrphans = false

    @Argument(help: "Path to Munki repo")
    var repo_path = ""

    var actualRepoUrl = ""

    mutating func validate() throws {
        if version {
            // asking for version info; we don't need to validate there's a repo URL
            return
        }
        if keep < 1 {
            // with 0 or less, even the newest versions of items that no manifest uses would be deleted
            throw ValidationError("--keep must be at least 1.")
        }
        // figure out what repo we're working with: we can get a repo URL one of two ways:
        //   - as a file path provided at the command line
        //   - as a --repo_url option
        // Unlike makecatalogs and the other repo tools, this one does not fall back to the repo_url
        // preference in the com.googlecode.munki.munkiimport domain. repoclean deletes things, so the
        // admin must always say explicitly which repo it is to work on, so it can't be run on the
        // wrong one by accident.
        if !repo_path.isEmpty, !repoURL.isEmpty {
            // user has specified _both_ repo_path and repo_url!
            throw ValidationError("Please specify only one of --repo_url or <repo_path>!")
        }
        if !repo_path.isEmpty {
            // convert path to file URL
            if let repo_url_string = NSURL(fileURLWithPath: repo_path).absoluteString {
                actualRepoUrl = repo_url_string
            }
        } else if !repoURL.isEmpty {
            actualRepoUrl = repoURL
        }

        if actualRepoUrl.isEmpty {
            throw ValidationError("Please specify --repo_url or a repo path.")
        }
    }

    mutating func run() async throws {
        if version {
            print(getVersion())
            return
        }

        do {
            let repo = try repoConnect(url: actualRepoUrl, plugin: plugin)
            let options = RepoCleanOptions(
                showAll: showAll,
                auto: auto,
                skipOrphans: skipOrphans,
                keep: keep,
                repoURL: actualRepoUrl,
                plugin: plugin
            )
            let cleaner = RepoCleaner(repo: repo, options: options)
            if await !cleaner.clean() {
                throw ExitCode.failure
            }
        } catch let error as ExitCode {
            throw error
        } catch let error as MunkiError {
            printStderr("Repo error: \(error.description)")
            throw ExitCode.failure
        } catch {
            printStderr("Unexpected error: \(error)")
            throw ExitCode.failure
        }
    }
}
