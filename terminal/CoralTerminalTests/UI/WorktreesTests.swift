import XCTest
@testable import CoralTerminal

/// Coral's worktrees in a temp repo and a temp home. The test's own git runs ignore the user's git config.
final class WorktreesTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var repoFolder: URL!

    override func setUp() async throws {
        try await super.setUp()
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git"),
              (try? git(["--version"], in: URL(fileURLWithPath: "/")).status) == 0 else {
            throw XCTSkip("/usr/bin/git isn't usable here")
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorktreesTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        repoFolder = root.appendingPathComponent("my app", isDirectory: true)
        let sub = repoFolder.appendingPathComponent("packages/web", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: repoFolder.appendingPathComponent("a.txt"))
        try Data("web\n".utf8).write(to: sub.appendingPathComponent("index.ts"))
        try checkGit(["init", "-q", "-b", "main"], in: repoFolder)
        try checkGit(["add", "."], in: repoFolder)
        try checkGit(["commit", "-qm", "init"], in: repoFolder)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    // MARK: Helpers

    private struct GitRun { var status: Int32; var out: String }

    /// The test's own git: the user's global and system config ignored, a fixed identity.
    @discardableResult
    private func git(_ arguments: [String], in folder: URL) throws -> GitRun {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false",
                             "-c", "core.hooksPath=/dev/null", "-C", folder.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home?.path ?? "/var/empty",
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return GitRun(status: process.terminationStatus, out: String(decoding: data, as: UTF8.self))
    }

    private func checkGit(_ arguments: [String], in folder: URL) throws {
        let run = try git(arguments, in: folder)
        XCTAssertEqual(run.status, 0, "git \(arguments.joined(separator: " "))")
    }

    private func repoTop() async throws -> String {
        let top = await Worktrees.repoTop(repoFolder.path)
        return try XCTUnwrap(top)
    }

    // MARK: Tests

    func testSlug() {
        XCTAssertEqual(Worktrees.slug("Fix the login bug!"), "fix-the-login-bug")
        XCTAssertEqual(Worktrees.slug("  --Ünïcode  & stuff--  "), "n-code-stuff")
        XCTAssertEqual(Worktrees.slug("!!!"), "task")
        XCTAssertEqual(Worktrees.slug(""), "task")
        XCTAssertEqual(Worktrees.slug(String(repeating: "ab ", count: 30)).count, 40)
        XCTAssertFalse(Worktrees.slug(String(repeating: "abc ", count: 30)).hasSuffix("-"))
    }

    func testRepoTopAndBranch() async throws {
        let top = try await repoTop()
        XCTAssertEqual(top, Worktrees.canonical(repoFolder.path))
        let fromSub = await Worktrees.repoTop(repoFolder.appendingPathComponent("packages/web").path)
        XCTAssertEqual(fromSub, top)
        let branch = await Worktrees.currentBranch(repoFolder.path)
        XCTAssertEqual(branch, "main")
        let notRepo = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: notRepo, withIntermediateDirectories: true)
        let noTop = await Worktrees.repoTop(notRepo.path)
        XCTAssertNil(noTop)
        let noBranch = await Worktrees.currentBranch(notRepo.path)
        XCTAssertNil(noBranch)
        try checkGit(["checkout", "-q", "--detach"], in: repoFolder)
        let detached = await Worktrees.currentBranch(repoFolder.path)
        XCTAssertNil(detached)
    }

    func testCreate() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "Fix the login bug", home: home)
        XCTAssertEqual(worktree.repo, top)
        XCTAssertEqual(worktree.branch, "wt/fix-the-login-bug")
        let parent = Worktrees.root(home: home).path + "/"
        XCTAssertTrue(worktree.path.hasPrefix(parent), worktree.path)
        let folder = String(worktree.path.dropFirst(parent.count))
        XCTAssertTrue(folder.hasPrefix("my-app-"), folder)
        XCTAssertTrue(folder.hasSuffix("/fix-the-login-bug"), folder)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.path + "/a.txt"))
        let list = try git(["worktree", "list", "--porcelain"], in: repoFolder).out
        XCTAssertTrue(list.contains(Worktrees.canonical(worktree.path)), list)
        XCTAssertTrue(list.contains("refs/heads/wt/fix-the-login-bug"), list)
        for dir in [home.appendingPathComponent(".coral/worktrees"),
                    URL(fileURLWithPath: worktree.path).deletingLastPathComponent()] {
            let mode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o700, dir.path)
        }

        let second = try await Worktrees.create(repo: top, task: "Fix the login bug", home: home)
        XCTAssertEqual(second.branch, "wt/fix-the-login-bug-2")
        XCTAssertTrue(second.path.hasSuffix("/fix-the-login-bug-2"))

        // A branch already taken (with no folder) is skipped too.
        try checkGit(["branch", "wt/other"], in: repoFolder)
        let third = try await Worktrees.create(repo: top, task: "other", home: home)
        XCTAssertEqual(third.branch, "wt/other-2")
    }

    func testCreateFailsWithGitsReason() async throws {
        let notRepo = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: notRepo, withIntermediateDirectories: true)
        do {
            _ = try await Worktrees.create(repo: notRepo.path, task: "x", home: home)
            XCTFail("made a worktree outside a repo")
        } catch let error as WorktreeError {
            XCTAssertFalse(error.message.isEmpty)
        }
    }

    func testWorkingFolderKeepsTheProjectSubfolder() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "web", home: home)
        let sub = repoFolder.appendingPathComponent("packages/web").path
        XCTAssertEqual(Worktrees.workingFolder(project: sub, worktree: worktree), worktree.path + "/packages/web")
        XCTAssertEqual(Worktrees.workingFolder(project: repoFolder.path, worktree: worktree), worktree.path)
        // A folder only the main checkout has (never committed) isn't in the worktree.
        let local = repoFolder.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        XCTAssertEqual(Worktrees.workingFolder(project: local.path, worktree: worktree), worktree.path)
        XCTAssertEqual(Worktrees.workingFolder(project: "/elsewhere", worktree: worktree), worktree.path)
    }

    func testUncommittedCount() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "count", home: home)
        let clean = await Worktrees.uncommittedCount(worktree)
        XCTAssertEqual(clean, 0)
        try Data("new\n".utf8).write(to: URL(fileURLWithPath: worktree.path + "/new file.txt"))
        try Data("changed\n".utf8).write(to: URL(fileURLWithPath: worktree.path + "/a.txt"))
        let two = await Worktrees.uncommittedCount(worktree)
        XCTAssertEqual(two, 2)

        let renamed = try await Worktrees.create(repo: top, task: "rename", home: home)
        try checkGit(["mv", "a.txt", "b.txt"], in: URL(fileURLWithPath: renamed.path))
        let one = await Worktrees.uncommittedCount(renamed)
        XCTAssertEqual(one, 1)

        let gone = Worktree(repo: top, path: root.appendingPathComponent("nope").path, branch: "wt/nope")
        let none = await Worktrees.uncommittedCount(gone)
        XCTAssertNil(none)
    }

    /// O1.6d: a repo's own `.git/config` runs nothing when the Overview board counts its changes.
    func testUncommittedCountRunsNoRepoProgram() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "planted", home: home)
        let ran = root.appendingPathComponent("ran")
        let script = root.appendingPathComponent("planted.sh")
        try Data("#!/bin/sh\ntouch '\(ran.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try checkGit(["config", "core.fsmonitor", script.path], in: repoFolder)
        try Data("changed\n".utf8).write(to: URL(fileURLWithPath: worktree.path + "/a.txt"))
        let count = await Worktrees.uncommittedCount(worktree)
        XCTAssertEqual(count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "the planted fsmonitor ran")

        // A filter the repo names itself: not counted, never run.
        try checkGit(["config", "filter.x.clean", script.path], in: repoFolder)
        try Data("*.txt filter=x\n".utf8).write(to: URL(fileURLWithPath: worktree.path + "/.gitattributes"))
        let refused = await Worktrees.uncommittedCount(worktree)
        XCTAssertNil(refused)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "the planted filter ran")
    }

    func testCountStatusEntries() {
        XCTAssertEqual(Worktrees.countStatusEntries(""), 0)
        XCTAssertEqual(Worktrees.countStatusEntries("?? a\0 M b\0"), 2)
        XCTAssertEqual(Worktrees.countStatusEntries("R  new\0old\0?? x\0"), 2)
        XCTAssertEqual(Worktrees.countStatusEntries("C  copy\0orig\0"), 1)
    }

    func testRemoveDeletesAMergedBranch() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "done", home: home)
        try Data("dirty\n".utf8).write(to: URL(fileURLWithPath: worktree.path + "/a.txt"))
        let removed = try await Worktrees.remove(worktree, home: home)
        XCTAssertFalse(removed.branchKept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path))
        XCTAssertNotEqual(try git(["show-ref", "--verify", "--quiet", "refs/heads/wt/done"], in: repoFolder).status, 0)
    }

    func testRemoveKeepsABranchWithNewCommits() async throws {
        let top = try await repoTop()
        let worktree = try await Worktrees.create(repo: top, task: "work", home: home)
        try checkGit(["commit", "-q", "--allow-empty", "-m", "work"], in: URL(fileURLWithPath: worktree.path))
        let removed = try await Worktrees.remove(worktree, home: home)
        XCTAssertTrue(removed.branchKept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path))
        XCTAssertEqual(try git(["show-ref", "--verify", "--quiet", "refs/heads/wt/work"], in: repoFolder).status, 0)
    }

    func testRemoveRefusesAPathOutsideItsFolder() async throws {
        let top = try await repoTop()
        let worktreesRoot = Worktrees.root(home: home).path
        for path in [repoFolder.path, worktreesRoot, worktreesRoot + "/", worktreesRoot + "/../../my app",
                     root.appendingPathComponent("home/.coral/worktrees-evil/x").path] {
            let outside = Worktree(repo: top, path: path, branch: "main")
            do {
                _ = try await Worktrees.remove(outside, home: home)
                XCTFail("removed \(path)")
            } catch is WorktreeError {}
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: repoFolder.appendingPathComponent("a.txt").path))
        XCTAssertEqual(try git(["show-ref", "--verify", "--quiet", "refs/heads/main"], in: repoFolder).status, 0)
    }

    /// A link inside the worktree folder that points out of it is refused too.
    func testRemoveRefusesALinkOut() async throws {
        let top = try await repoTop()
        _ = try await Worktrees.create(repo: top, task: "first", home: home)
        let link = Worktrees.root(home: home).appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repoFolder)
        do {
            _ = try await Worktrees.remove(Worktree(repo: top, path: link.path, branch: "wt/x"), home: home)
            XCTFail("followed the link")
        } catch is WorktreeError {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: repoFolder.appendingPathComponent("a.txt").path))
    }
}
