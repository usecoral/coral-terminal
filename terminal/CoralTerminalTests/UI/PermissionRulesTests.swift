import XCTest
@testable import CoralTerminal

/// The permission switches as data: what a tool's switch does to its actions, names, and what can be switched.
final class PermissionRulesTests: XCTestCase {
    func testToolOffThenOnRestoresEachActionsOwnState() {
        var rules = PermissionRules()
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setTool("supabase", on: false)
        XCTAssertFalse(rules.isToolOn("supabase"))
        XCTAssertFalse(rules.isActionAllowed(server: "supabase", action: "list_tables"))
        XCTAssertTrue(rules.isActionChecked(server: "supabase", action: "list_tables"))
        XCTAssertFalse(rules.isActionChecked(server: "supabase", action: "execute_sql"))

        rules.setTool("supabase", on: true)
        XCTAssertTrue(rules.isActionAllowed(server: "supabase", action: "list_tables"))
        XCTAssertFalse(rules.isActionAllowed(server: "supabase", action: "execute_sql"))
        XCTAssertEqual(rules.offActions, ["supabase": ["execute_sql"]])
    }

    func testCheckingTheLastActionDropsTheServerAndEmptyMeansNothingOff() {
        var rules = PermissionRules()
        XCTAssertTrue(rules.isEmpty)
        rules.set(.action(server: "s", name: "a"), on: false)
        rules.set(.cli("gh"), on: false)
        XCTAssertFalse(rules.isEmpty)
        rules.set(.action(server: "s", name: "a"), on: true)
        rules.set(.cli("gh"), on: true)
        XCTAssertEqual(rules.offActions, [:])
        XCTAssertTrue(rules.isEmpty)
    }

    func testCodableRoundTripWritesSortedLists() throws {
        let rules = PermissionRules(offTools: ["vercel", "figma"], offActions: ["s": ["b", "a"], "t": []],
                                    offCLIs: ["gh"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(rules), as: UTF8.self)
        XCTAssertEqual(json, #"{"offActions":{"s":["a","b"]},"offCLIs":["gh"],"offSecrets":[],"offTools":["figma","vercel"]}"#)
        var expected = rules
        expected.offActions["t"] = nil
        XCTAssertEqual(try JSONDecoder().decode(PermissionRules.self, from: Data(json.utf8)), expected)
        XCTAssertEqual(try JSONDecoder().decode(PermissionRules.self, from: Data("{}".utf8)), PermissionRules())
    }

    func testSecretsSwitchRoundTripAndAnOldFileHasNone() throws {
        var rules = PermissionRules()
        XCTAssertTrue(rules.allows(.secret("GEMINI_API_KEY")))
        rules.set(.secret("GEMINI_API_KEY"), on: false)
        rules.setSecret("OPENAI_API_KEY", on: false)
        XCTAssertFalse(rules.isEmpty)
        XCTAssertFalse(rules.allows(.secret("GEMINI_API_KEY")))
        XCTAssertFalse(rules.isSecretOn("OPENAI_API_KEY"))
        // The name as written: another case is another variable.
        XCTAssertTrue(rules.allows(.secret("gemini_api_key")))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(rules), as: UTF8.self)
        XCTAssertEqual(json,
                       #"{"offActions":{},"offCLIs":[],"offSecrets":["GEMINI_API_KEY","OPENAI_API_KEY"],"offTools":[]}"#)
        XCTAssertEqual(try JSONDecoder().decode(PermissionRules.self, from: Data(json.utf8)), rules)

        // A permissions.json written before secrets existed.
        let old = #"{"offActions":{"s":["a"]},"offCLIs":["gh"],"offTools":["figma"]}"#
        let decoded = try JSONDecoder().decode(PermissionRules.self, from: Data(old.utf8))
        XCTAssertEqual(decoded, PermissionRules(offTools: ["figma"], offActions: ["s": ["a"]], offCLIs: ["gh"]))
        XCTAssertEqual(decoded.offSecrets, [])

        rules.set(.secret("GEMINI_API_KEY"), on: true)
        rules.set(.secret("OPENAI_API_KEY"), on: true)
        XCTAssertTrue(rules.isEmpty)
    }

    func testStrength() {
        for kind in [AgentKind.claudeCode, .codex, .copilot, .openCode] {
            XCTAssertEqual(PermissionStrength.of(.tool("s"), kind: kind), .strong)
            XCTAssertEqual(PermissionStrength.of(.action(server: "s", name: "a"), kind: kind), .strong)
            XCTAssertEqual(PermissionStrength.of(.cli("gh"), kind: kind), .partial)
            XCTAssertEqual(PermissionStrength.of(.secret("GEMINI_API_KEY"), kind: kind), .partial)
        }
        XCTAssertEqual(PermissionStrength.of(.tool("s"), kind: .shell), .none)
        XCTAssertEqual(PermissionStrength.of(.cli("gh"), kind: .shell), .none)
        XCTAssertEqual(PermissionStrength.of(.secret("GEMINI_API_KEY"), kind: .shell), .none)
        XCTAssertEqual([PermissionStrength.strong, .partial, .none].map(\.title), ["Strong", "Partial", "None"])
    }

    func testNormalizedNames() {
        XCTAssertEqual(GuardNames.normalized("claude.ai Figma"), "claude_ai_Figma")
        XCTAssertEqual(GuardNames.normalized("my-server_2"), "my-server_2")
        XCTAssertEqual(GuardNames.normalized("é"), "_")
        // Outside the BMP: two UTF-16 units, two underscores, as JavaScript's replace does it.
        XCTAssertEqual(GuardNames.normalized("a🙂b"), "a__b")
    }

    func testWhatIsSwitchable() {
        XCTAssertTrue(GuardNames.isSwitchable(.cli("gh")))
        XCTAssertTrue(GuardNames.isSwitchable(.cli("supabase")))
        XCTAssertTrue(GuardNames.isSwitchable(.cli("a" + String(repeating: "b", count: 63))))
        for name in ["GH", "g h", "", "-gh", "_gh", "gh;rm", String(repeating: "a", count: 65)] {
            XCTAssertFalse(GuardNames.isSwitchable(.cli(name)), name)
        }
        XCTAssertTrue(GuardNames.isSwitchable(.tool("claude.ai Figma")))
        XCTAssertTrue(GuardNames.isSwitchable(.tool(String(repeating: "a", count: 128))))
        for name in ["", "   ", "...", "_", String(repeating: "a", count: 129)] {
            XCTAssertFalse(GuardNames.isSwitchable(.tool(name)), name)
        }
        XCTAssertTrue(GuardNames.isSwitchable(.action(server: "s", name: "execute_sql")))
        XCTAssertFalse(GuardNames.isSwitchable(.action(server: "s", name: " ")))
        XCTAssertFalse(GuardNames.isSwitchable(.action(server: "", name: "a")))
        for name in ["GEMINI_API_KEY", "_x", "a", "lower_case9", "_" + String(repeating: "A", count: 127)] {
            XCTAssertTrue(GuardNames.isSwitchable(.secret(name)), name)
        }
        for name in ["", "9KEY", "A-B", "A B", "A=B", "$KEY", "KEY;rm", "KÉY", "-u",
                     "_" + String(repeating: "A", count: 128)] {
            XCTAssertFalse(GuardNames.isSwitchable(.secret(name)), name)
        }
    }

    func testToolNamesPerAgent() {
        XCTAssertEqual(GuardNames.toolPrefix(kind: .claudeCode, server: "claude.ai Figma"), "mcp__claude_ai_Figma__")
        XCTAssertEqual(GuardNames.toolPrefix(kind: .codex, server: "s"), "mcp__s__")
        XCTAssertEqual(GuardNames.toolPrefix(kind: .openCode, server: "s"), "s_")
        XCTAssertEqual(GuardNames.toolPrefix(kind: .copilot, server: "s"), "s-")
        XCTAssertNil(GuardNames.toolPrefix(kind: .shell, server: "s"))
        XCTAssertEqual(GuardNames.toolName(kind: .codex, server: "supabase", action: "execute_sql"),
                       "mcp__supabase__execute_sql")
        XCTAssertEqual(GuardNames.toolName(kind: .openCode, server: "a.b", action: "c d"), "a_b_c_d")
        XCTAssertEqual(GuardNames.toolName(kind: .copilot, server: "a", action: "b"), "a-b")
        XCTAssertNil(GuardNames.toolName(kind: .shell, server: "a", action: "b"))
    }
}
