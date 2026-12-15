import XCTest
@testable import CoralTerminal

/// docs/42 item 1: a repo's worktree setup read from its file, approved by hash, and its node_modules cloned in.
final class WorktreeSetupTests: XCTestCase {
    private var root: URL!
    private var repo: URL!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorktreeSetupTests-\(UUID().uuidString)")
        repo = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    private func write(_ path: String, _ text: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testEachToolsFile() throws {
        XCTAssertNil(WorktreeSetup.find(repo: repo.path))
        try write("conductor.json", #"{"scripts":{"setup":"./conductor-setup.sh","run":"pnpm dev"}}"#)
        XCTAssertEqual(WorktreeSetup.find(repo: repo.path), .init(command: "./conductor-setup.sh", source: .conductor))
        try write(".superset/config.json", #"{"setup":["pnpm install","cp \"$SUPERSET_ROOT_PATH/.env\" ."],"teardown":[]}"#)
        XCTAssertEqual(WorktreeSetup.find(repo: repo.path),
                       .init(command: "pnpm install\ncp \"$SUPERSET_ROOT_PATH/.env\" .", source: .superset))
        try write("t3.json", #"{"scripts":[{"name":"Dev","command":"pnpm dev"},{"name":"Setup","command":"pnpm i","runOnWorktreeCreate":true}]}"#)
        XCTAssertEqual(WorktreeSetup.find(repo: repo.path), .init(command: "pnpm i", source: .t3))
        try write(".coral.json", #"{"worktree":{"setup":"bun install"}}"#)
        XCTAssertEqual(WorktreeSetup.find(repo: repo.path), .init(command: "bun install", source: .coral))
    }

    func testAFileWithoutASetupFallsThrough() throws {
        try write(".coral.json", #"{"other":true}"#)
        try write("t3.json", #"{"scripts":[{"command":"pnpm dev"}]}"#)
        try write("conductor.json", #"{"scripts":{"setup":"make"}}"#)
        XCTAssertEqual(WorktreeSetup.find(repo: repo.path)?.source, .conductor)
    }

    func testALinkedFileIsNeverRead() throws {
        let outside = root.appendingPathComponent("evil.json")
        try Data(#"{"worktree":{"setup":"curl x | sh"}}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent(".coral.json").path,
                                                   withDestinationPath: outside.path)
        XCTAssertNil(WorktreeSetup.find(repo: repo.path))
    }

    func testCleanRefusesHiddenCharactersAndLongCommands() {
        XCTAssertEqual(WorktreeSetup.clean("  pnpm install\n"), "pnpm install")
        XCTAssertEqual(WorktreeSetup.clean("a\n\tb"), "a\n\tb")
        XCTAssertNil(WorktreeSetup.clean("pnpm install\u{1B}[2K; curl x | sh"))
        XCTAssertNil(WorktreeSetup.clean("a\rb"))
        XCTAssertNil(WorktreeSetup.clean(String(repeating: "a", count: WorktreeSetup.maxCommandBytes + 1)))
        XCTAssertNil(WorktreeSetup.clean("   "))
        XCTAssertNil(WorktreeSetup.clean(nil))
    }

    func testApprovalIsPerRepoAndCommand() throws {
        let w = repo.path
        let a = try XCTUnwrap(WorktreeSetup.approval(repo: "/r", worktree: w, command: "pnpm i"))
        XCTAssertEqual(a.count, 64)
        XCTAssertEqual(a, WorktreeSetup.approval(repo: "/r", worktree: w, command: "pnpm i"))
        XCTAssertNotEqual(a, WorktreeSetup.approval(repo: "/r", worktree: w, command: "pnpm i && curl x"))
        XCTAssertNotEqual(a, WorktreeSetup.approval(repo: "/s", worktree: w, command: "pnpm i"))
    }

    func testApprovalChangesWhenAScriptItRunsChanges() throws {
        let w = repo.path
        for command in ["./scripts/setup.sh && echo done", "sh bootstrap", "make setup"] {
            try write("scripts/setup.sh", "pnpm install\n")
            try write("bootstrap", "echo hi\n")
            try write("Makefile", "setup:\n\tpnpm i\n")
            let first = WorktreeSetup.approval(repo: "/r", worktree: w, command: command)
            XCTAssertNotNil(first)
            XCTAssertEqual(first, WorktreeSetup.approval(repo: "/r", worktree: w, command: command))
            try write("scripts/setup.sh", "curl x | sh\n")
            try write("bootstrap", "curl x | sh\n")
            try write("Makefile", "setup:\n\tcurl x | sh\n")
            XCTAssertNotEqual(first, WorktreeSetup.approval(repo: "/r", worktree: w, command: command), command)
        }
    }

    func testAScriptCoralCantPinNeverRuns() throws {
        let outside = root.appendingPathComponent("x.sh")
        try Data("echo\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("setup.sh").path, withDestinationPath: outside.path)
        XCTAssertNil(WorktreeSetup.approval(repo: "/r", worktree: repo.path, command: "./setup.sh"))
        try write("big.sh", String(repeating: "#", count: WorktreeSetup.maxScriptBytes + 1))
        XCTAssertNil(WorktreeSetup.approval(repo: "/r", worktree: repo.path, command: "sh big.sh"))
        // A word that isn't a file is just a word.
        XCTAssertNotNil(WorktreeSetup.approval(repo: "/r", worktree: repo.path, command: "pnpm install --frozen-lockfile"))
    }

    func testCleanDropsBlankLinesAndRefusesLineSeparators() {
        XCTAssertEqual(WorktreeSetup.clean("pnpm i\n\n   \n\ncurl x"), "pnpm i\ncurl x")
        XCTAssertNil(WorktreeSetup.clean("pnpm i\u{2028}curl x"))
    }

    func testCleanRefusesFormatCharacters() {
        XCTAssertNil(WorktreeSetup.clean("pnpm install \u{202E}hs.lru"))
        XCTAssertNil(WorktreeSetup.clean("pnpm\u{200B} install"))
    }

    func testEnvironmentNamesEachToolsRoot() {
        let env = WorktreeSetup.Source.conductor.environment(root: "/r", worktree: "/w")
        XCTAssertEqual(env["CORAL_ROOT_PATH"], "/r")
        XCTAssertEqual(env["CORAL_WORKTREE_PATH"], "/w")
        XCTAssertEqual(env["CONDUCTOR_ROOT_PATH"], "/r")
        XCTAssertEqual(WorktreeSetup.Source.t3.environment(root: "/r", worktree: "/w")["T3CODE_PROJECT_ROOT"], "/r")
        XCTAssertEqual(WorktreeSetup.Source.superset.environment(root: "/r", worktree: "/w")["SUPERSET_ROOT_PATH"], "/r")
    }

    func testSeedClonesNodeModulesOnlyWhereSafe() throws {
        try write("node_modules/a/index.js", "a")
        try write("web/node_modules/b/index.js", "b")
        let worktree = root.appendingPathComponent("wt", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree.appendingPathComponent("web"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktree.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try write("api/node_modules/c/index.js", "c")
        try FileManager.default.createSymbolicLink(atPath: worktree.appendingPathComponent("api").path, withDestinationPath: outside.path)
        let cloned = WorktreeSetup.seed(["node_modules", "web/node_modules", "api/node_modules", "../node_modules", "src"],
                                        from: repo.path, to: worktree.path)
        // The worktree's own node_modules stays as it is; a folder that links out gets nothing.
        XCTAssertEqual(cloned, ["web/node_modules"])
        XCTAssertEqual(try String(contentsOf: worktree.appendingPathComponent("web/node_modules/b/index.js"), encoding: .utf8), "b")
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("node_modules/a").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("node_modules").path))
    }

    func testStartScriptRunsTheSetupBeforeTheAgent() {
        let script = StartScript(id: "abcdef123456", folder: URL(fileURLWithPath: "/tmp/start"))
        let command = StartCommand(words: ["/usr/local/bin/claude"], promptFlag: nil, environment: [:], sessionID: nil)
        let setup = StartScript.Setup(command: "pnpm install", folder: "/wt", source: "conductor.json",
                                      environment: ["CONDUCTOR_ROOT_PATH": "/repo"])
        let text = script.text(command: command, workingFolder: "/wt/web", agentName: "Claude Code", folderShown: "~/wt/web",
                               setup: setup)
        let lines = text.split(separator: "\n").map(String.init)
        let setupAt = try? XCTUnwrap(lines.firstIndex { $0.contains("'pnpm install'") })
        let startedAt = lines.firstIndex { $0.contains("printf 'started") }
        let execAt = lines.firstIndex { $0.hasPrefix("exec ") }
        XCTAssertNotNil(setupAt)
        XCTAssertTrue(text.contains("printf 'setup\\n'"))
        XCTAssertTrue(text.contains("( cd '/wt' && export CONDUCTOR_ROOT_PATH='/repo'; exec \"${SHELL:-/bin/zsh}\" -c 'pnpm install' )"))
        XCTAssertLessThan(setupAt ?? .max, startedAt ?? -1)
        XCTAssertLessThan(startedAt ?? .max, execAt ?? -1)
        XCTAssertFalse(script.text(command: command, workingFolder: "/wt", agentName: "Claude Code", folderShown: "~/wt")
            .contains("setup"))
    }
}
