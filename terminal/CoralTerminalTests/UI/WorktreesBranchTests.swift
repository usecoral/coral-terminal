import XCTest
@testable import CoralTerminal

/// K10: a worktree on a branch a mod named (docs/39 section 12, rules 7 and 8), in a temp repo and a temp home. The
/// test's own git runs ignore the user's git config.
final class WorktreesBranchTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var repoFolder: URL!

    override func setUp() async throws {
        try await super.setUp()
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { throw XCTSkip("/usr/bin/git isn't usable here") }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorktreesBranchTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home", isDirectory: true)
        repoFolder = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: repoFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: repoFolder.appendingPathComponent("a.txt"))
        try git(["init", "-q", "-b", "main"])
        try git(["add", "."])
        try git(["commit", "-qm", "init"])
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false",
                             "-c", "core.hooksPath=/dev/null", "-C", repoFolder.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func top() async throws -> String {
        let top = await Worktrees.repoTop(repoFolder.path)
        return try XCTUnwrap(top)
    }

    /// The narrow rule before git is asked: no leading dash, no `..`, no `.lock`, no `@{`, no `HEAD`, ASCII only, at
    /// most 80 bytes.
    func testTheBranchRuleRefusesWhatGitOrAShellCouldMisread() {
        for bad in ["-x", "--upload-pack=evil", "a..b", "x.lock", "fix/x.lock/y", "a@{1}", "HEAD", "ünï", "$(touch x)", "a b", "a//b",
                    "a/", "a.", "/a", ".hidden", "a/.b", "a/-b", "a\\b", String(repeating: "a", count: 81), ""] {
            XCTAssertNotNil(Worktrees.branchProblem(bad), bad)
        }
        for good in ["fix/login-412", "agent", "wt/task_1", "pr/42", String(repeating: "a", count: 80)] {
            XCTAssertNil(Worktrees.branchProblem(good), good)
        }
    }

    /// A name taken gets "-2"; the folder is Coral's own (a slug and a hash of the whole name) under Coral's root.
    func testATakenNameGetsASuffixAndTheFolderIsCorals() async throws {
        let top = try await top()
        let first = try await Worktrees.create(repo: top, branch: "fix/login-412", from: nil, home: home)
        XCTAssertEqual(first.branch, "fix/login-412")
        let root = Worktrees.canonical(Worktrees.root(home: home).path)
        XCTAssertTrue(Worktrees.canonical(first.path).hasPrefix(root + "/"))
        XCTAssertTrue((first.path as NSString).lastPathComponent.hasPrefix("fix-login-412-"))
        let second = try await Worktrees.create(repo: top, branch: "fix/login-412", from: nil, home: home)
        XCTAssertEqual(second.branch, "fix/login-412-2")
        XCTAssertNotEqual(second.path, first.path)
        let count = await Worktrees.coralWorktreeCount(projectFolder: repoFolder.path, home: home)
        XCTAssertEqual(count, 2)
    }

    /// Review S1: on a case-insensitive disk `-b Main` with a packed `main` would write over main. A name equal to a
    /// branch ignoring case, or one it would sit inside, is taken: "Main-2" is made and main never moves.
    func testABranchThatDiffersOnlyInCaseIsTakenAndMainNeverMoves() async throws {
        try git(["pack-refs", "--all"])
        let before = try git(["rev-parse", "main"])
        try git(["branch", "old"])
        try Data("two\n".utf8).write(to: repoFolder.appendingPathComponent("a.txt"))
        try git(["commit", "-qam", "two"])
        let mainNow = try git(["rev-parse", "main"])
        XCTAssertNotEqual(mainNow, before)
        let repo = try await top()
        let made = try await Worktrees.create(repo: repo, branch: "Main", from: "old", home: home)
        XCTAssertEqual(made.branch, "Main-2")
        XCTAssertEqual(try git(["rev-parse", "main"]), mainNow)
        XCTAssertTrue(Worktrees.branchTaken("MAIN", by: ["main"]))
        XCTAssertTrue(Worktrees.branchTaken("main/x", by: ["main"]))
        XCTAssertTrue(Worktrees.branchTaken("fix", by: ["Fix/a"]))
        XCTAssertFalse(Worktrees.branchTaken("fixes", by: ["fix"]))
    }

    /// Review CR7: a long branch keeps its name (only the folder is cut), and a leftover folder never renames a free
    /// branch.
    func testTheFolderNeverRenamesTheBranch() async throws {
        let repo = try await top()
        let long = "feature/" + String(repeating: "a", count: 60)
        let made = try await Worktrees.create(repo: repo, branch: long, from: nil, home: home)
        XCTAssertEqual(made.branch, long)
        let parent = (made.path as NSString).deletingLastPathComponent
        let leftover = URL(fileURLWithPath: parent).appendingPathComponent(
            (Worktrees.freeFolder(in: URL(fileURLWithPath: parent), for: "other") as NSString?)?.lastPathComponent ?? "x")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let other = try await Worktrees.create(repo: repo, branch: "other", from: nil, home: home)
        XCTAssertEqual(other.branch, "other")
        XCTAssertNotEqual(other.path, leftover.path)
    }

    /// An existing branch is never moved: the start makes a new one beside it, and the old one keeps its commit.
    func testAnExistingBranchIsNeverMoved() async throws {
        try git(["branch", "keep"])
        let before = try git(["rev-parse", "keep"])
        try Data("two\n".utf8).write(to: repoFolder.appendingPathComponent("a.txt"))
        try git(["commit", "-qam", "two"])
        let repo = try await top()
        let made = try await Worktrees.create(repo: repo, branch: "keep", from: nil, home: home)
        XCTAssertEqual(made.branch, "keep-2")
        XCTAssertEqual(try git(["rev-parse", "keep"]), before)
    }

    /// `from` reaches git only as a resolved hash: a ref that names no commit is refused, one that does starts there.
    func testFromIsResolvedToAHashFirst() async throws {
        let first = try git(["rev-parse", "HEAD"])
        try Data("two\n".utf8).write(to: repoFolder.appendingPathComponent("a.txt"))
        try git(["commit", "-qam", "two"])
        try git(["branch", "old", first])
        let top = try await top()
        let resolved = await Worktrees.resolveCommit("old", repo: top)
        XCTAssertEqual(resolved, first)
        XCTAssertTrue(Worktrees.isHash(try XCTUnwrap(resolved)))
        let nothing = await Worktrees.resolveCommit("nope", repo: top)
        XCTAssertNil(nothing)
        let dashed = await Worktrees.resolveCommit("--all", repo: top)
        XCTAssertNil(dashed)
        let made = try await Worktrees.create(repo: top, branch: "from-old", from: "old", home: home)
        XCTAssertEqual(try git(["rev-parse", "from-old"]), first)
        XCTAssertFalse(made.path.isEmpty)
        do {
            _ = try await Worktrees.create(repo: top, branch: "x", from: "nope", home: home)
            XCTFail("a ref that names nothing makes nothing")
        } catch {}
        do {
            _ = try await Worktrees.create(repo: top, branch: "-f", from: nil, home: home)
            XCTFail("a branch with a leading dash makes nothing")
        } catch {}
    }
}
