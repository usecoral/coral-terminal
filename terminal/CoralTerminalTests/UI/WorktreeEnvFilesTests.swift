import XCTest
@testable import CoralTerminal

/// docs/42 item 1: the repo's `.env` files cloned into a new worktree, in a temp repo with the user's git config ignored.
final class WorktreeEnvFilesTests: XCTestCase {
    private var root: URL!
    private var repo: URL!
    private var home: URL!

    override func setUp() async throws {
        try await super.setUp()
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git"),
              (try? git(["--version"], in: URL(fileURLWithPath: "/"))) == 0 else {
            throw XCTSkip("/usr/bin/git isn't usable here")
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorktreeEnvFilesTests-\(UUID().uuidString)")
        repo = root.appendingPathComponent("app", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        let fm = FileManager.default
        for dir in ["site", "node_modules/pkg", "secrets", "tracked"] {
            try fm.createDirectory(at: repo.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try write(".gitignore", ".env*\n!.env.example\nnode_modules/\nsecrets/\n")
        try write("a.txt", "a\n")
        try write("tracked/keep.txt", "k\n")
        try write(".env.example", "A=\n")
        XCTAssertEqual(try git(["init", "-q", "-b", "main"], in: repo), 0)
        XCTAssertEqual(try git(["add", "."], in: repo), 0)
        XCTAssertEqual(try git(["commit", "-qm", "init"], in: repo), 0)
        try write(".env", "TOKEN=1\n", mode: 0o600)
        try write("site/.env.local", "SITE=1\n")
        try write("node_modules/pkg/.env", "NO=1\n")
        try write("secrets/.env", "NO=1\n")
        try write("tracked/.env.loose", "LOOSE=1\n")
        try write(".envrc.big", String(repeating: "x", count: WorktreeEnvFiles.maxBytes + 1))
        try fm.createSymbolicLink(atPath: repo.appendingPathComponent(".env.link").path, withDestinationPath: "/etc/hosts")
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    private func write(_ path: String, _ text: String, mode: Int = 0o644) throws {
        let url = repo.appendingPathComponent(path)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    @discardableResult
    private func git(_ arguments: [String], in folder: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false",
                             "-c", "core.hooksPath=/dev/null", "-C", folder.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home?.path ?? "/var/empty",
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testWanted() {
        XCTAssertTrue(WorktreeEnvFiles.wanted(".env"))
        XCTAssertTrue(WorktreeEnvFiles.wanted("apps/web/.env.local"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("node_modules/x/.env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("a/.venv/.env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("config/"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("../.env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("a/../.env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("/etc/.env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("env"))
        XCTAssertFalse(WorktreeEnvFiles.wanted("a//.env"))
    }

    func testListTakesIgnoredAndLooseEnvFilesOnly() async throws {
        let found = await WorktreeEnvFiles.list(repo: repo.path)
        // Not the tracked example, an untracked one nobody ignored, node_modules, an ignored folder (folded, never
        // walked), a big file or a link.
        XCTAssertEqual(found, [".env", "site/.env.local", "tracked/.env.loose"])
        try write("tracked/.envrc", "LOOSE=1\n")
        try write(".gitignore", ".env\n.env.local\n.env.loose\n.envrc.big\n.env.link\nnode_modules/\nsecrets/\n")
        let again = await WorktreeEnvFiles.list(repo: repo.path)
        XCTAssertFalse(again.contains("tracked/.envrc"))
        XCTAssertTrue(again.contains(".env"))
    }

    func testCopyClonesIntoTheWorktreeKeepingModesAndNeverOverwrites() async throws {
        let worktree = try await Worktrees.create(repo: repo.path, task: "fix login", home: home)
        try Data("MINE=1\n".utf8).write(to: URL(fileURLWithPath: worktree.path).appendingPathComponent("tracked/.env.loose"))
        let found = await WorktreeEnvFiles.list(repo: repo.path)
        let copied = WorktreeEnvFiles.copy(found, from: repo.path, to: worktree.path)
        XCTAssertEqual(copied, [".env", "site/.env.local"])
        let env = URL(fileURLWithPath: worktree.path).appendingPathComponent(".env").path
        XCTAssertEqual(try String(contentsOfFile: env, encoding: .utf8), "TOKEN=1\n")
        let mode = try FileManager.default.attributesOfItem(atPath: env)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try String(contentsOfFile: worktree.path + "/tracked/.env.loose", encoding: .utf8), "MINE=1\n")
        XCTAssertEqual(try String(contentsOfFile: worktree.path + "/site/.env.local", encoding: .utf8), "SITE=1\n")
    }

    func testCopyRefusesAFolderThatLinksOutOfTheWorktree() async throws {
        let worktree = try await Worktrees.create(repo: repo.path, task: "link", home: home)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: worktree.path + "/site", withDestinationPath: outside.path)
        let copied = WorktreeEnvFiles.copy(["site/.env.local", "../.env", "/etc/.env"], from: repo.path, to: worktree.path)
        XCTAssertEqual(copied, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent(".env.local").path))
    }

    /// A repo folder swapped for a link after git listed it (an agent racing the copy) reads nothing outside the repo.
    func testCopyRefusesASourceFolderThatLinksOutOfTheRepo() async throws {
        let worktree = try await Worktrees.create(repo: repo.path, task: "race", home: home)
        let other = root.appendingPathComponent("other-project", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("THEIRS=1\n".utf8).write(to: other.appendingPathComponent(".env.local"))
        try FileManager.default.removeItem(at: repo.appendingPathComponent("site"))
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("site").path, withDestinationPath: other.path)
        XCTAssertEqual(WorktreeEnvFiles.copy(["site/.env.local"], from: repo.path, to: worktree.path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path + "/site/.env.local"))
    }

    func testShortList() {
        XCTAssertEqual(WorktreeEnvFiles.shortList([".env"]), ".env")
        XCTAssertEqual(WorktreeEnvFiles.shortList([".env", "a/.env"]), "2 .env files")
    }

    func testSheetBody() {
        XCTAssertEqual(WorktreeAskSheet.body(.init(kind: .envFiles([".env", "site/.env"]), branch: "wt/x")),
                       "Git leaves .env, site/.env out of wt/x.")
        XCTAssertEqual(WorktreeAskSheet.body(.init(kind: .envFiles(["1", "2", "3", "4", "5"]), branch: "wt/x")),
                       "Git leaves 1, 2, 3, 2 more out of wt/x.")
    }
}
