import XCTest
@testable import CoralTerminal

/// The model parsers, ported from the Mac app's AgentModelCatalog with its cases, and the file readers in a
/// temp home. Nothing runs an agent.
final class AgentModelListsTests: XCTestCase {
    // MARK: Claude Code

    /// What `claude -p --input-format stream-json` answers to `initialize`, after a line it sends first.
    static let claudeProbe = """
        {"type":"system","subtype":"hook_started"}
        not json
        {"type":"control_response","response":{"subtype":"success","request_id":"coral-models","response":{"commands":[],"models":[\
        {"value":"default","resolvedModel":"claude-opus-5-5","displayName":"Default (recommended)","description":"Opus 5.5 · Best for everyday, complex tasks"},\
        {"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"For complex work and everyday tasks"},\
        {"value":"fable","resolvedModel":"claude-fable-5-1","displayName":"Fable 5.1","description":"Most capable"},\
        {"value":"sonnet","resolvedModel":"claude-sonnet-5","displayName":"Sonnet 5","description":"Fast"},\
        {"value":"haiku","resolvedModel":"claude-haiku-5","displayName":"Haiku 5","description":"Fastest"},\
        {"value":"claude-opus-5-5","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"Pinned"},\
        {"value":"claude-opus-4-8","resolvedModel":"claude-opus-4-8","displayName":"Opus 4.8","description":"Best for everyday, complex tasks"},\
        {"value":"bad id","resolvedModel":"bad id","displayName":"Bad"}]}}}

        """

    func testClaudeParse() throws {
        let list = try XCTUnwrap(AgentModelLists.claude(probe: Data(Self.claudeProbe.utf8)))
        XCTAssertEqual(list.kind, .claudeCode)
        XCTAssertEqual(list.defaultName, "Opus 5.5")
        XCTAssertEqual(list.options.map(\.id), ["opus", "fable", "sonnet", "haiku", "claude-opus-4-8"])
        XCTAssertEqual(list.options.filter { !$0.more }.map(\.id), ["opus", "fable", "sonnet", "haiku"])
        XCTAssertEqual(list.options.last, ModelOption(id: "claude-opus-4-8", name: "Opus 4.8",
                                                      detail: "Best for everyday, complex tasks", more: true))
        XCTAssertEqual(list.options.first, ModelOption(id: "opus", name: "Opus 5.5",
                                                       detail: "For complex work and everyday tasks", more: false))
        XCTAssertFalse(list.options.contains { $0.id == "default" })
    }

    func testClaudeWithoutDefaultEntry() throws {
        let probe = #"""
            {"type":"control_response","response":{"response":{"models":[{"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5"},{"value":"sonnet","resolvedModel":"claude-sonnet-5"}]}}}
            """#
        let list = try XCTUnwrap(AgentModelLists.claude(probe: Data(probe.utf8)))
        XCTAssertNil(list.defaultName)
        XCTAssertEqual(list.options, [ModelOption(id: "opus", name: "Opus 5.5"), ModelOption(id: "sonnet", name: "sonnet")])
    }

    /// No alias for Default's model: the name comes from its description.
    func testClaudeDefaultFromDescription() {
        let probe = #"""
            {"type":"control_response","response":{"response":{"models":[{"value":"default","resolvedModel":"x","description":"Opus 5.5 · Best"},{"value":"sonnet","resolvedModel":"claude-sonnet-5"}]}}}
            """#
        XCTAssertEqual(AgentModelLists.claude(probe: Data(probe.utf8))?.defaultName, "Opus 5.5")
    }

    func testClaudeWithoutResponseIsNil() {
        XCTAssertNil(AgentModelLists.claude(probe: Data(#"{"type":"system"}"#.utf8)))
        XCTAssertNil(AgentModelLists.claude(probe: Data()))
        let empty = #"{"type":"control_response","response":{"response":{"models":[{"value":"default"}]}}}"#
        XCTAssertNil(AgentModelLists.claude(probe: Data(empty.utf8)))
    }

    func testProbeArgumentsMatchTheMacApp() {
        XCTAssertEqual(AgentModelLists.probeArguments, [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#,
            "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
        ])
    }

    // MARK: Codex

    static let codexCache = #"""
        {"fetched_at":"2026-10-15","models":[
         {"slug":"gpt-6-astra","display_name":"GPT-6 Astra","description":"Frontier","visibility":"list"},
         {"slug":"gpt-6-mini","display_name":"GPT-6 Mini","visibility":"list"},
         {"slug":"gpt-5-codex","display_name":"GPT-5 Codex","visibility":"hide"},
         {"slug":"plain"},
         {"slug":"has space","visibility":"list"}]}
        """#

    func testCodexParse() throws {
        let config = """
            # model = "commented"
            model = "gpt-6-mini" # mine
            approval_policy = "on-request"

            [profiles.fast]
            model = "gpt-6-astra"
            """
        let list = try XCTUnwrap(AgentModelLists.codex(cache: Data(Self.codexCache.utf8), config: config))
        XCTAssertEqual(list.kind, .codex)
        XCTAssertEqual(list.defaultName, "GPT-6 Mini")
        XCTAssertEqual(list.options, [ModelOption(id: "gpt-6-astra", name: "GPT-6 Astra", detail: "Frontier"),
                                      ModelOption(id: "gpt-6-mini", name: "GPT-6 Mini"),
                                      ModelOption(id: "plain", name: "plain")])
    }

    func testCodexDefaultOnlyUnderAProfileIsIgnored() {
        let cache = Data(Self.codexCache.utf8)
        XCTAssertNil(AgentModelLists.codex(cache: cache, config: "[profiles.fast]\nmodel = \"gpt-6-astra\"\n")?.defaultName)
        XCTAssertNil(AgentModelLists.codex(cache: cache, config: nil)?.defaultName)
        // A model the cache doesn't name shows as its slug; a hidden one by its name.
        XCTAssertEqual(AgentModelLists.codex(cache: cache, config: "model = 'o9'")?.defaultName, "o9")
        XCTAssertEqual(AgentModelLists.codex(cache: cache, config: "model = \"gpt-5-codex\"")?.defaultName, "GPT-5 Codex")
        XCTAssertNil(AgentModelLists.codex(cache: cache, config: "model_provider = \"x\"")?.defaultName)
        XCTAssertEqual(AgentModelLists.codexDefaultModel("model=\"a\""), "a")
        XCTAssertNil(AgentModelLists.codexDefaultModel("model = gpt"))
    }

    func testCodexGarbageIsNil() {
        XCTAssertNil(AgentModelLists.codex(cache: Data("nope".utf8), config: nil))
        XCTAssertNil(AgentModelLists.codex(cache: Data(#"{"models":[]}"#.utf8), config: nil))
    }

    func testReadCodexFromItsHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("AgentModelLists-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        XCTAssertNil(AgentModelLists.readCodex(home: home, environment: [:]))
        try Data(Self.codexCache.utf8).write(to: codex.appendingPathComponent("models_cache.json"))
        try Data("model = \"gpt-6-astra\"\n".utf8).write(to: codex.appendingPathComponent("config.toml"))
        let list = try XCTUnwrap(AgentModelLists.readCodex(home: home, environment: [:]))
        XCTAssertEqual(list.defaultName, "GPT-6 Astra")
        XCTAssertEqual(list.options.count, 3)

        // CODEX_HOME wins.
        let other = home.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertNil(AgentModelLists.readCodex(home: home, environment: ["CODEX_HOME": other.path]))
        XCTAssertEqual(AgentModelLists.codexHome(home: home, environment: ["CODEX_HOME": ""]), codex)
    }

    // MARK: OpenCode

    func testOpenCodeParse() throws {
        let list = """
            anthropic/claude-sonnet-5
            google/gemini-2.5-flash
            openai/gpt-6-astra
            opencode/big-pickle
            Some log line
            /nope
            openrouter/meta/llama-4
            """
        let state = #"""
            {"recent":[{"providerID":"openai","modelID":"gpt-6-astra"},{"providerID":"gone","modelID":"x"},
                       {"providerID":"google","modelID":"gemini-2.5-flash"}],
             "favorite":[{"providerID":"google","modelID":"gemini-2.5-flash"}]}
            """#
        let models = try XCTUnwrap(AgentModelLists.openCode(list: list, state: Data(state.utf8)))
        XCTAssertEqual(models.kind, .openCode)
        XCTAssertNil(models.defaultName)
        XCTAssertEqual(models.options.map(\.id), ["google/gemini-2.5-flash", "openai/gpt-6-astra",
                                                  "anthropic/claude-sonnet-5", "opencode/big-pickle",
                                                  "openrouter/meta/llama-4"])
        XCTAssertEqual(models.options.map(\.more), [false, false, true, true, true])
        XCTAssertEqual(models.options[0], ModelOption(id: "google/gemini-2.5-flash", name: "gemini-2.5-flash",
                                                      detail: "google"))
        XCTAssertEqual(models.options[4].name, "meta/llama-4")
        XCTAssertEqual(models.options[4].detail, "openrouter")
    }

    func testOpenCodeWithoutStateIsAllMore() throws {
        let models = try XCTUnwrap(AgentModelLists.openCode(list: "a/b\nc/d\n", state: nil))
        XCTAssertEqual(models.options.map(\.more), [true, true])
        XCTAssertNil(AgentModelLists.openCode(list: "", state: nil))
        XCTAssertNil(AgentModelLists.openCode(list: "no models here\n", state: nil))
    }

    func testOpenCodeStatePlace() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(AgentModelLists.openCodeStateURL(home: home, environment: [:]).path,
                       "/Users/me/.local/state/opencode/model.json")
        XCTAssertEqual(AgentModelLists.openCodeStateURL(home: home, environment: ["XDG_STATE_HOME": "/x/state"]).path,
                       "/x/state/opencode/model.json")
        XCTAssertEqual(AgentModelLists.openCodeStateURL(home: home, environment: ["XDG_STATE_HOME": ""]).path,
                       "/Users/me/.local/state/opencode/model.json")
    }

    // MARK: isSafeID

    func testIsSafeID() {
        for id in ["opus", "claude-opus-4-8[1m]", "google/gemini-2.5-flash", "us.anthropic.claude:0", "a@b#c+d_e"] {
            XCTAssertTrue(AgentModelLists.isSafeID(id), id)
        }
        for id in ["", "has space", "it's", "x\"y", "$(id)", "a;b", "`id`", "a\nb", "é", String(repeating: "a", count: 121),
                   "-m", "--dangerously-skip-permissions"] {
            XCTAssertFalse(AgentModelLists.isSafeID(id), id)
        }
        XCTAssertTrue(AgentModelLists.isSafeID(String(repeating: "a", count: 120)))
    }
}
