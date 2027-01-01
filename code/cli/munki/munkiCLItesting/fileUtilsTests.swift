//
//  fileUtilsTests.swift
//  munki
//
//  Created by Greg Neagle on 10/22/25.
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

struct pathExistsTests {
    @Test func nonExistentPathReturnsFalse() {
        #expect(!pathExists("/non/existent/path"))
    }

    @Test func existingPathReturnsTrue() {
        #expect(pathExists("/"))
    }
}

struct fileTypeTests {
    @Test func nonExistentPathReturnsNil() {
        #expect(fileType("/non/existent/path") == nil)
    }

    @Test func directoryReturnsExpected() {
        #expect(fileType("/") == .typeDirectory)
    }

    @Test func regularFileReturnsExpected() {
        #expect(fileType(#file) == .typeRegular)
    }

    @Test func symlinkReturnsExpected() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_test",
                withDestinationPath: testDirectoryPath
            ),
            "Can't create test symlink"
        )
        #expect(
            fileType(testDirectoryPath + "/symlink_test") == .typeSymbolicLink
        )
    }
}

struct removeFlagFileTests {
    private func makeImmutableLink(_ path: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "/")
        try #require(lchflags(path, UInt32(UF_IMMUTABLE)) == 0, "Can't set the immutable flag")
    }

    @Test func removesWhateverIsAtThePath() throws {
        let filemanager = FileManager.default
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        let directory = testDirectoryPath + "/removeFlagFile"
        try filemanager.createDirectory(atPath: directory, withIntermediateDirectories: false)
        defer {
            // a directory that could not be removed was renamed, and still holds its link
            for name in (try? filemanager.contentsOfDirectory(atPath: directory)) ?? [] {
                _ = lchflags("\(directory)/\(name)", 0)
                _ = lchflags("\(directory)/\(name)/link", 0)
            }
            try? filemanager.removeItem(atPath: directory)
        }
        let path = directory + "/flag"
        let kinds: [(String, () throws -> Void)] = [
            ("nothing", {}),
            ("plain file", { _ = filemanager.createFile(atPath: path, contents: nil) }),
            ("immutable symlink", { try makeImmutableLink(path) }),
            ("directory holding an immutable symlink", {
                try filemanager.createDirectory(atPath: path, withIntermediateDirectories: false)
                try makeImmutableLink(path + "/link")
            }),
        ]
        for (kind, create) in kinds {
            try create()
            #expect(removeFlagFile(path) && fileType(path) == nil, "\(kind)")
        }
    }
}

struct pathIsDirectoryTests {
    @Test func directoryReturnsTrue() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        #expect(pathIsDirectory(testDirectoryPath))
    }

    @Test func fileReturnsFalse() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            FileManager.default.createFile(
                atPath: testDirectoryPath + "/test1.txt", contents: nil, attributes: nil
            ) != false,
            "Can't create test file"
        )
        #expect(!pathIsDirectory(testDirectoryPath + "/test1.txt"))
    }

    @Test func absoluteSymlinkToDirectoryTests() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_with_absolute_path",
                withDestinationPath: testDirectoryPath
            ),
            "Can't create test symlink"
        )
        #expect(
            !pathIsDirectory(testDirectoryPath + "/symlink_with_absolute_path")
        )
        #expect(
            pathIsDirectory(
                testDirectoryPath + "/symlink_with_absolute_path",
                followSymlinks: true
            )
        )
    }

    @Test func relativeSymlinkToDirectoryTests() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_with_relative_path",
                withDestinationPath: ".."
            ),
            "Can't create test symlink"
        )
        #expect(
            !pathIsDirectory(testDirectoryPath + "/symlink_with_relative_path")
        )
        #expect(
            pathIsDirectory(
                testDirectoryPath + "/symlink_with_relative_path",
                followSymlinks: true
            )
        )
    }

    @Test func relativeSymlinkToFileReturnsFalse() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            FileManager.default.createFile(
                atPath: testDirectoryPath + "/test2.txt", contents: nil, attributes: nil
            ) != false,
            "Can't create test file"
        )
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_with_relative_path_pointing_to_file",
                withDestinationPath: "test2.txt"
            ),
            "Can't create test symlink"
        )
        #expect(
            !pathIsDirectory(
                testDirectoryPath + "/symlink_with_relative_path_pointing_to_file",
                followSymlinks: true
            )
        )
    }

    @Test func nonExistentPathReturnsFalse() {
        #expect(!pathIsDirectory("/this/path/does/not/exist"))
    }

    @Test func symlinkWithNonExistentTargetReturnsFalse() throws {
        let testDirectoryPath = try #require(TempDir.shared.path, "Can't get temp directory path")
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_with_non_existent_target",
                withDestinationPath: "./does_not_exist"
            ),
            "Can't create test symlink"
        )
        #expect(
            !pathIsDirectory(
                testDirectoryPath + "/symlink_with_non_existent_target",
                followSymlinks: true
            )
        )
    }
}

struct createMissingDirsTests {
    @Test func existingDirectoryReturnsTrue() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        #expect(createMissingDirs(testDirectoryPath))
    }

    @Test func existingFileReturnsFalse() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        let filePath = testDirectoryPath + "/not-a-directory-\(UUID().uuidString)"
        try #require(
            FileManager.default.createFile(
                atPath: filePath, contents: nil, attributes: nil
            ),
            "Can't create test file"
        )

        #expect(!createMissingDirs(filePath))
    }
}

struct pathIsRegularFileTests {
    @Test func nonExistentPathReturnsFalse() {
        #expect(!pathIsRegularFile("/this/path/does/not/exist"))
    }

    @Test func directoryReturnsFalse() {
        #expect(!pathIsRegularFile("/"))
    }

    @Test func regularFileReturnsTrue() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            FileManager.default.createFile(
                atPath: testDirectoryPath + "/test3.txt", contents: nil, attributes: nil
            ) != false,
            "Can't create test file"
        )
        #expect(pathIsRegularFile(testDirectoryPath + "/test3.txt"))
    }

    @Test func symlinkReturnsFalse() throws {
        let testDirectoryPath = try #require(
            TempDir.shared.path, "Can't get temp directory path"
        )
        try #require(
            FileManager.default.createFile(
                atPath: testDirectoryPath + "/test4.txt", contents: nil, attributes: nil
            ) != false,
            "Can't create test file"
        )
        try #require(
            try? FileManager.default.createSymbolicLink(
                atPath: testDirectoryPath + "/symlink_pointing_to_file",
                withDestinationPath: "test4.txt"
            ),
            "Can't create test symlink"
        )
        #expect(!pathIsRegularFile(testDirectoryPath + "/symlink_pointing_to_file"))
    }
}

struct baseNameTests {
    @Test func absolutePathReturnsExpected() {
        #expect(baseName("/tmp/foo") == "foo")
    }

    @Test func relativePathReturnsExpected() {
        #expect(baseName("tmp/foo") == "foo")
    }

    @Test func urlReturnsExpected() {
        #expect(baseName("https://example.com/bar") == "bar")
    }

    @Test func rootReturnsExpected() {
        #expect(baseName("/") == "/")
    }
}

struct pathBaseNameTests {
    @Test func absolutePathReturnsExpected() {
        #expect(pathBaseName("/tmp/foo") == "foo")
    }

    @Test func relativePathReturnsExpected() {
        #expect(pathBaseName("tmp/foo") == "foo")
    }

    @Test func rootReturnsExpected() {
        #expect(pathBaseName("/") == "/")
    }

    @Test func trailingSlashIsIgnored() {
        #expect(pathBaseName("/tmp/foo.app/") == "foo.app")
    }

    @Test func spacesArePreserved() {
        #expect(pathBaseName("/tmp/My App.app") == "My App.app")
    }

    @Test func hashIsPreserved() {
        #expect(pathBaseName("/tmp/foo#1.app") == "foo#1.app")
    }

    @Test func questionMarkIsPreserved() {
        #expect(pathBaseName("/tmp/what?.pkg") == "what?.pkg")
    }

    @Test func percentEscapesAreNotDecoded() {
        #expect(pathBaseName("/tmp/a%20b.pkg") == "a%20b.pkg")
    }
}

struct dirNameTests {
    @Test func absolutePathReturnsExpected() {
        #expect(dirName("/tmp/foo") == "/tmp")
    }

    @Test func relativePathReturnsExpected() {
        #expect(dirName("tmp/foo") == "tmp")
    }

    @Test func rootReturnsExpected() {
        #expect(dirName("/") == "/")
    }

    @Test func noDirectoryReturnsEmpty() {
        #expect(dirName("foo") == "")
    }
}

struct verifyPathOwnershipAndPermissionsTests {
    /// / is owned by root, has group wheel, and is not world-writable
    @Test func filesystemRootIsTrue() {
        #expect(verifyPathOwnershipAndPermissions("/") == true)
    }

    /// /private/tmp is world-writable
    @Test func tmpDirIsFalse() {
        #expect(verifyPathOwnershipAndPermissions("/private/tmp") == false)
    }
}

// MARK: canonicalPath and pathResolvesInside

/// A scratch directory, with an "export" directory inside it, that is removed when we're done.
/// Its path is the canonical one, so it matches what canonicalPath() reports (/private/var, not /var).
private final class PathTestDir {
    let root: String
    let exportDir: String

    init() throws {
        let temp = canonicalPath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = (temp as NSString).appendingPathComponent("fileUtilsTests-\(UUID().uuidString)")
        exportDir = root + "/export"
        try FileManager.default.createDirectory(atPath: exportDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }
}

struct canonicalPathTests {
    @Test func aPathThatDoesNotExistHasNoCanonicalPath() throws {
        let scratch = try PathTestDir()
        #expect(canonicalPath(scratch.root + "/nope") == nil)
    }

    @Test func symlinksAndDotDotAreResolved() throws {
        let scratch = try PathTestDir()
        let real = scratch.root + "/real"
        try FileManager.default.createDirectory(atPath: real + "/sub", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: scratch.root + "/link", withDestinationPath: real)
        // "link/sub/.." is "real", not "root"
        #expect(canonicalPath(scratch.root + "/link/sub/..") == real)
    }
}

struct pathResolvesInsideTests {
    @Test func aFileInsideTheDirectoryIsInside() throws {
        let scratch = try PathTestDir()
        try FileManager.default.createDirectory(atPath: scratch.root + "/dir/sub", withIntermediateDirectories: true)
        try "x".write(toFile: scratch.root + "/dir/sub/file", atomically: true, encoding: .utf8)
        #expect(pathResolvesInside(scratch.root + "/dir/sub/file", directory: scratch.root + "/dir"))
    }

    @Test func theDirectoryItselfIsNotInsideItself() throws {
        let scratch = try PathTestDir()
        #expect(!pathResolvesInside(scratch.exportDir, directory: scratch.exportDir))
    }

    @Test func aSiblingWhoseNameStartsTheSameWayIsNotInside() throws {
        let scratch = try PathTestDir()
        try FileManager.default.createDirectory(atPath: scratch.root + "/app", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: scratch.root + "/app-evil", withIntermediateDirectories: true)
        try "x".write(toFile: scratch.root + "/app-evil/file", atomically: true, encoding: .utf8)
        #expect(!pathResolvesInside(scratch.root + "/app-evil/file", directory: scratch.root + "/app"))
    }

    @Test func aPathThatDoesNotExistIsNotInside() throws {
        let scratch = try PathTestDir()
        #expect(!pathResolvesInside(scratch.exportDir + "/nope", directory: scratch.exportDir))
    }

    @Test func dotDotThatLeavesTheDirectoryIsNotInside() throws {
        let scratch = try PathTestDir()
        try "x".write(toFile: scratch.root + "/outside", atomically: true, encoding: .utf8)
        #expect(!pathResolvesInside(scratch.exportDir + "/../outside", directory: scratch.exportDir))
    }

    @Test func aSymlinkToSomewhereElseIsJudgedByWhereItGoes() throws {
        let scratch = try PathTestDir()
        try "x".write(toFile: scratch.root + "/outside", atomically: true, encoding: .utf8)
        try "y".write(toFile: scratch.exportDir + "/inside", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: scratch.exportDir + "/toOutside", withDestinationPath: scratch.root + "/outside")
        try FileManager.default.createSymbolicLink(atPath: scratch.exportDir + "/toInside", withDestinationPath: "inside")
        #expect(!pathResolvesInside(scratch.exportDir + "/toOutside", directory: scratch.exportDir))
        #expect(pathResolvesInside(scratch.exportDir + "/toInside", directory: scratch.exportDir))
    }
}

struct listFilesRecursivelyTests {
    /// Makes a directory to build a tree in and removes it afterward
    private func withScratchDir(_ body: (String) throws -> Void) throws {
        let dir = NSTemporaryDirectory() + "listfiles-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try body(dir)
    }

    private func touch(_ path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
    }

    @Test func listsFilesInSubdirectoriesAndSkipsDotFiles() throws {
        try withScratchDir { dir in
            try touch(dir + "/a.txt")
            try touch(dir + "/sub/b.txt")
            try touch(dir + "/sub/deeper/c.txt")
            try touch(dir + "/.hidden")
            try touch(dir + "/.hiddendir/d.txt")
            #expect(listFilesRecursively(dir).sorted() == ["a.txt", "sub/b.txt", "sub/deeper/c.txt"])
            #expect(listFilesRecursively(dir, skipDotFiles: false).sorted()
                == [".hidden", ".hiddendir/d.txt", "a.txt", "sub/b.txt", "sub/deeper/c.txt"])
        }
    }

    @Test func aMissingDirectoryHasNoFiles() {
        #expect(listFilesRecursively(NSTemporaryDirectory() + "no-such-dir-" + UUID().uuidString) == [])
    }

    @Test func aDanglingSymlinkIsListedAsAFile() throws {
        try withScratchDir { dir in
            try touch(dir + "/real.txt")
            try FileManager.default.createSymbolicLink(atPath: dir + "/dangling", withDestinationPath: dir + "/nowhere")
            #expect(listFilesRecursively(dir).sorted() == ["dangling", "real.txt"])
        }
    }

    @Test func everyDanglingSymlinkIsListedEvenWhenThereAreManyOfThem() throws {
        // (the answer used to depend on leftover memory, so one link might happen to work)
        try withScratchDir { dir in
            var names = [String]()
            for index in 0 ..< 500 {
                let name = "dangling-\(index)"
                names.append(name)
                try FileManager.default.createSymbolicLink(atPath: dir + "/" + name, withDestinationPath: dir + "/nowhere")
            }
            for _ in 0 ..< 5 {
                #expect(listFilesRecursively(dir).sorted() == names.sorted())
            }
        }
    }

    @Test func aSymlinkToAFileIsListed() throws {
        try withScratchDir { dir in
            try touch(dir + "/real.txt")
            try FileManager.default.createSymbolicLink(atPath: dir + "/link.txt", withDestinationPath: dir + "/real.txt")
            #expect(listFilesRecursively(dir).sorted() == ["link.txt", "real.txt"])
        }
    }

    @Test func aSymlinkToADirectoryIsFollowedUnlessTold() throws {
        try withScratchDir { dir in
            try touch(dir + "/target/inside.txt")
            try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/target")
            #expect(listFilesRecursively(dir).sorted() == ["link/inside.txt", "target/inside.txt"])
            #expect(listFilesRecursively(dir, followLinks: false).sorted() == ["target/inside.txt"])
        }
    }
}

struct pathIsExecutableFileTests {
    @Test(arguments: [(0o755, true), (0o750, true), (0o744, true), (0o700, true), (0o644, false)])
    func checksIfCurrentUserCanExecute(mode: Int, expected: Bool) {
        let path = NSTemporaryDirectory() + "exec-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(createExecutableFile(atPath: path, withStringContents: "", posixPermissions: mode))
        #expect(pathIsExecutableFile(path) == expected)
    }

    @Test func directoryIsNotAnExecutableFile() {
        #expect(!pathIsExecutableFile("/usr"))
    }
}
