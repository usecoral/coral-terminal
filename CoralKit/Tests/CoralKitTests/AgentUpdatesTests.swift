@testable import CoralKit
import XCTest

final class AgentUpdatesTests: XCTestCase {
    let home = "/Users/me"

    func testVersionsCompareByNumberAndPrerelease() {
        XCTAssertTrue(AgentUpdates.isNewer("0.170.0", than: "0.169.0"))
        XCTAssertTrue(AgentUpdates.isNewer("2.1.10", than: "2.1.4"))
        XCTAssertFalse(AgentUpdates.isNewer("2.1.4", than: "2.1.4 (Claude Code)"))
        XCTAssertFalse(AgentUpdates.isNewer("0.162.0-alpha.1", than: "0.162.0"))
        XCTAssertFalse(AgentUpdates.isNewer("garbage", than: "1.0.0"))
    }

    func testEachAgentHasItsPackage() {
        XCTAssertEqual(AgentUpdates.npmPackage(.claudeCode), "@anthropic-ai/claude-code")
        XCTAssertEqual(AgentUpdates.npmPackage(.codex), "@openai/codex")
        XCTAssertEqual(AgentUpdates.npmPackage(.openCode), "opencode-ai")
        XCTAssertNil(AgentUpdates.npmPackage(.grok))
    }

    private func command(_ package: String?, claude: Bool = false, executable: String, resolved: String? = nil,
                         prefix: String? = nil) -> AgentUpdate? {
        AgentUpdates.updateCommand(npmPackage: package, isClaudeCode: claude, executable: executable, resolved: resolved ?? executable,
                                   home: home, npmPrefix: prefix, isExecutable: { _ in false })
    }

    func testTheCommandFollowsWhereTheCLILives() {
        XCTAssertEqual(command("opencode-ai", executable: "/opt/homebrew/bin/opencode",
                               resolved: "/opt/homebrew/Cellar/opencode/2.0.25/bin/opencode")?.command, "brew upgrade opencode")
        XCTAssertEqual(command("@openai/codex", executable: "/usr/local/bin/codex",
                               resolved: "/usr/local/lib/node_modules/@openai/codex/bin/codex.js")?.command,
                       "npm install -g @openai/codex@latest")
        XCTAssertEqual(command("@anthropic-ai/claude-code", claude: true, executable: home + "/.local/bin/claude",
                               resolved: home + "/.local/share/claude/versions/2.1.326")?.command, "'/Users/me/.local/bin/claude' update")
        XCTAssertEqual(command(nil, executable: "/opt/homebrew/bin/x", resolved: "/opt/homebrew/Cellar/x;y/1/bin/x")?.command,
                       "brew upgrade 'x;y'")
        XCTAssertNil(command("@openai/codex", executable: home + "/.bun/bin/codex"))
        XCTAssertTrue(AgentUpdates.needsNpmPrefix(npmPackage: "@openai/codex", isClaudeCode: false, resolved: home + "/.bun/bin/codex", home: home))
    }

    func testTheRegistrySaysWhatIsOut() {
        XCTAssertEqual(AgentUpdates.registryURL("@openai/codex")?.absoluteString, "https://registry.npmjs.org/@openai/codex/latest")
        XCTAssertEqual(AgentUpdates.parseLatest(Data(#"{"name":"x","version":"0.170.0"}"#.utf8)), "0.170.0")
        XCTAssertNil(AgentUpdates.parseLatest(Data(#"{"version":"latest"}"#.utf8)))
        XCTAssertNil(AgentUpdates.parseLatest(Data(#"{"version":"1.2.3; rm -rf ~"}"#.utf8)), "only a bare version")
    }

    func testShellWordsAreQuoted() {
        XCTAssertEqual(AgentUpdates.shellQuote("it's"), #"'it'\''s'"#)
    }
}
