import XCTest
@testable import CoralTerminal

/// The first launch's folder list (empty state B): folders read from Claude Code and Codex history under a temp home,
/// newest first, one per folder, with gone, home and scratch folders left out.
final class AgentFoldersTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-folders-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func folder(_ name: String) throws -> String {
        let url = home.appendingPathComponent("code/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Worktrees.canonical(url.path)
    }

    private func write(_ text: String, to path: String, age: TimeInterval) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func claude(_ cwd: String, slug: String, file: String = "s.jsonl", age: TimeInterval) throws {
        try write("""
            {"type":"summary","summary":"x"}
            {"type":"user","cwd":"\(cwd)","message":{"content":"secret words"}}

            """, to: ".claude/projects/\(slug)/\(file)", age: age)
    }

    private func codex(_ cwd: String, daysAgo: Int, age: TimeInterval) throws {
        let day = Calendar(identifier: .gregorian).date(byAdding: .day, value: -daysAgo, to: now)!
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: day)
        let path = String(format: ".codex/sessions/%04d/%02d/%02d/rollout-1.jsonl", c.year!, c.month!, c.day!)
        try write("""
            {"type":"session_meta","payload":{"id":"x","cwd":"\(cwd)","instructions":"long"}}

            """, to: path, age: age)
    }

    func testNewestFirstOnePerFolderFromBothAgents() throws {
        let api = try folder("core-api"), web = try folder("web-app")
        try claude(api, slug: "a", age: 7200)
        try claude(api, slug: "a", file: "old.jsonl", age: 86_400 * 5)
        try codex(web, daysAgo: 1, age: 86_400)
        try codex(api, daysAgo: 0, age: 60)
        let found = AgentFolders.scan(home: home, environment: [:], now: now)
        XCTAssertEqual(found.map(\.path), [api, web])
        // The folder's latest session decides the agent.
        XCTAssertEqual(found.map(\.agent), [.codex, .codex])
    }

    func testOldGoneHomeAndScratchFoldersAreLeftOut() throws {
        let api = try folder("core-api")
        try claude(api, slug: "old", age: AgentFolders.maxAge + 60)
        try claude(home.appendingPathComponent("code/gone").path, slug: "gone", age: 60)
        try claude(home.path, slug: "home", age: 60)
        let scratch = home.appendingPathComponent("Library/Application Support/x")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try claude(scratch.path, slug: "lib", age: 60)
        try claude("relative/path", slug: "rel", age: 60)
        XCTAssertEqual(AgentFolders.scan(home: home, environment: [:], now: now), [])
    }

    func testAtMostTheLimit() throws {
        for i in 0..<(AgentFolders.limit + 3) {
            try claude(try folder("p\(i)"), slug: "p\(i)", age: TimeInterval(60 * (i + 1)))
        }
        let found = AgentFolders.scan(home: home, environment: [:], now: now)
        XCTAssertEqual(found.count, AgentFolders.limit)
        XCTAssertEqual(found.first?.path, try folder("p0"))
    }

    func testHiddenFoldersUnderHomeAreAgentCopies() throws {
        let api = try folder("core-api")
        let worktree = home.appendingPathComponent(".codex/worktrees/ab12/core-api")
        let inRepo = home.appendingPathComponent("code/core-api/.claude/worktrees/fix")
        for url in [worktree, inRepo] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try claude(worktree.path, slug: "w1", age: 60)
        try claude(inRepo.path, slug: "w2", age: 60)
        try claude(api, slug: "a", age: 120)
        XCTAssertEqual(AgentFolders.scan(home: home, environment: [:], now: now).map(\.path), [api])
    }

    func testAnOlderSessionNamesTheFolderWhenTheNewestDoesnt() throws {
        let api = try folder("core-api")
        try write("{\"type\":\"summary\"}\n", to: ".claude/projects/a/new.jsonl", age: 60)
        try claude(api, slug: "a", file: "old.jsonl", age: 3600)
        XCTAssertEqual(AgentFolders.scan(home: home, environment: [:], now: now).map(\.path), [api])
    }

    func testCodexHomeAndClaudeConfigDirAreHonored() throws {
        let api = try folder("core-api"), web = try folder("web-app")
        let codexHome = home.appendingPathComponent("elsewhere/codex"), claudeDir = home.appendingPathComponent("elsewhere/claude")
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
        try write("{\"type\":\"session_meta\",\"payload\":{\"cwd\":\"\(api)\"}}\n",
                  to: String(format: "elsewhere/codex/sessions/%04d/%02d/%02d/rollout-1.jsonl", day.year!, day.month!, day.day!),
                  age: 60)
        try write("{\"cwd\":\"\(web)\"}\n", to: "elsewhere/claude/projects/w/s.jsonl", age: 120)
        let found = AgentFolders.scan(home: home, environment: ["CODEX_HOME": codexHome.path,
                                                                "CLAUDE_CONFIG_DIR": claudeDir.path], now: now)
        XCTAssertEqual(found.map(\.path), [api, web])
    }

    func testGuardedFoldersAreNeverLookedUp() {
        let path = home.path + "/Documents/app"
        // Not on disk, yet offered as written: looking it up could make macOS ask.
        XCTAssertEqual(AgentFolders.usable(path, home: home), Worktrees.canonical(home.path) + "/Documents/app")
        XCTAssertEqual(AgentFolders.usable("/Volumes/USB/proj", home: home), "/Volumes/USB/proj")
    }

    func testNoHistoryIsEmpty() {
        XCTAssertEqual(AgentFolders.scan(home: home, environment: [:], now: now), [])
    }
}
