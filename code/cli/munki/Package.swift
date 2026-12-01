// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Linux builds of the Munki command-line tools. The tools share source files, and SwiftPM does not allow two targets
// to compile the same file, so one tool is built at a time, chosen with the MUNKI_TOOL environment variable:
//
//     MUNKI_TOOL=makepkginfo swift build -c release
//
// The default is makecatalogs. On macOS the tools are built with the Xcode project instead.
let tool = Context.environment["MUNKI_TOOL"] ?? "makecatalogs"

// Files every tool below needs.
let commonSources = [
    "shared/utils/plistutils.swift",
    "shared/utils/cliutils.swift",
    "shared/utils/fileutils.swift",
    "shared/utils/stderrout.swift",
    "shared/utils/stringutils.swift",
    "shared/utils/dictutils.swift",
    "shared/munkihash.swift",
    "shared/version.swift",
    "shared/constants.swift",
    "shared/errors.swift",
    "shared/admin/admincommon.swift",
]

let toolSources: [String: [String]] = [
    "makecatalogs": [
        "makecatalogs/makecatalogs.swift",
        "shared/admin/makecatalogslib.swift",
        "shared/munkirepo/RepoProtocol.swift",
        "shared/munkirepo/FileRepo.swift",
        "shared/munkirepo/GitFileRepo.swift",
        "shared/munkirepo/RepoFactory.swift",
        "shared/munkirepo/repoutils.swift",
    ],
    "makepkginfo": [
        "makepkginfo/makepkginfo.swift",
        "shared/admin/pkginfolib.swift",
        "shared/admin/pkginfoOptions.swift",
        "shared/utils/versionutils.swift",
        "shared/utils/pkgutils.swift",
        "shared/utils/dmgutils.swift",
        "shared/utils/tempfileutils.swift",
        "shared/utils/osutils.swift",
    ],
]

guard let specific = toolSources[tool] else {
    fatalError("Unknown MUNKI_TOOL '\(tool)'; expected one of \(toolSources.keys.sorted())")
}

// Every other Swift file in the tree belongs to some other tool; exclude them so SwiftPM does not warn about them.
let selected = Set(commonSources + specific)
let otherSwiftFiles = (FileManager.default.enumerator(atPath: Context.packageDirectory)?.allObjects as? [String] ?? [])
    .filter { $0.hasSuffix(".swift") && $0 != "Package.swift" && !$0.hasPrefix(".") && !selected.contains($0) }
    .sorted()

let package = Package(
    name: "munki-tools",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .executableTarget(
            name: tool,
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            path: ".",
            // Only the files listed in `sources` are compiled. The rest of the tree is excluded: the other tools'
            // Swift files, and the non-Swift files SwiftPM would otherwise try to handle (Objective-C, headers,
            // entitlements, plists, test fixtures).
            exclude: otherSwiftFiles + [
                "Package.resolved",
                "munki.xcodeproj",
                "shared/Predicates.m",
                "shared/headers",
                "munkiCLItesting",
                "munkitester/Info.plist",
                "iconimporter/iconimporter.entitlements",
                "makecatalogs/makecatalogs.entitlements",
                "manifestutil/manifestutil.entitlements",
                "munkiimport/munkiimport.entitlements",
                "precache_agent/precache_agent.entitlements",
                "repoclean/repoclean.entitlements",
                "managedsoftwareupdate/managedsoftwareupdate.entitlements",
            ],
            sources: commonSources + specific
        ),
    ]
)
