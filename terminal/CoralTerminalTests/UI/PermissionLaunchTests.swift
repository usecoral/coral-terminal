import XCTest
@testable import CoralTerminal

/// What each agent kind gets at start: its own flags that hide what is off, and the guard that refuses calls
/// mid-session.
final class PermissionLaunchTests: XCTestCase {
    private let folder = "/Users/me/Library/Application Support/Coral Terminal/guard"
    private var guardFiles: AgentGuard { AgentGuard(folder: URL(fileURLWithPath: folder)) }
    private let trust = CodexHookTrust.Entry(key: "/<session-flags>/config.toml:pre_tool_use:0:0", hash: "sha256:ab")

    /// supabase's execute_sql unchecked, vercel off (with a kept unchecked action), gh off.
    private var rules: PermissionRules {
        var rules = PermissionRules()
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setAction(server: "supabase", action: "delete_branch", on: false)
        rules.setAction(server: "vercel", action: "deploy", on: false)
        rules.setTool("vercel", on: false)
        rules.setCLI("gh", on: false)
        return rules
    }

    private func make(_ kind: AgentKind, _ rules: PermissionRules, servers: Set<String> = ["supabase", "vercel"],
                      trust: CodexHookTrust.Entry? = nil) -> PermissionLaunch {
        PermissionLaunch.make(kind: kind, agentID: "A1", rules: rules, guard: guardFiles, servers: servers,
                              codexTrust: trust)
    }

    func testClaudeCode() {
        let launch = make(.claudeCode, rules)
        XCTAssertEqual(launch.arguments, [
            "--settings", "\(folder)/claude-settings.json",
            "--disallowedTools=mcp__vercel,mcp__supabase__delete_branch,mcp__supabase__execute_sql,Bash(gh:*)",
        ])
        XCTAssertEqual(launch.environment, ["CORAL_GUARD_AGENT": "A1"])
        XCTAssertTrue(launch.liveGuard)

        let nothingOff = make(.claudeCode, PermissionRules())
        XCTAssertEqual(nothingOff.arguments, ["--settings", "\(folder)/claude-settings.json"])
    }

    func testClaudeSettingsFileRunsTheGuard() {
        let settings = guardFiles.files.first { $0.path == "claude-settings.json" }?.contents
        XCTAssertEqual(settings, #"{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/bin/sh '"#
            + folder + #"/guard.sh' claude","timeout":30}]}],"SessionStart":[{"hooks":[{"type":"command","command":"/bin/sh '"#
            + folder + #"/guard.sh' claude brief","timeout":10}]}]}}"#)
        let hooks = guardFiles.files.first { $0.path == "copilot/hooks.json" }?.contents
        XCTAssertEqual(hooks, #"{"version":1,"hooks":{"preToolUse":[{"type":"command","bash":"/bin/sh '"#
            + folder + #"/guard.sh' copilot","timeoutSec":30}]}}"#)
    }

    func testCodexWithTrust() {
        let launch = make(.codex, rules, trust: trust)
        XCTAssertEqual(launch.arguments, [
            "-c", CodexHookTrust.hookOverride(guard: guardFiles),
            "-c", #"hooks.state={"/<session-flags>/config.toml:pre_tool_use:0:0"={trusted_hash="sha256:ab"}}"#,
            "-c", "mcp_servers.vercel.enabled=false",
            "-c", #"mcp_servers.supabase.disabled_tools=["delete_branch","execute_sql"]"#,
        ])
        XCTAssertEqual(launch.environment, ["CORAL_GUARD_AGENT": "A1"])
        XCTAssertTrue(launch.liveGuard)
    }

    func testCodexWithoutTrustHasNoHookButKeepsTheServerFlags() {
        let launch = make(.codex, rules, trust: nil)
        XCTAssertFalse(launch.liveGuard)
        XCTAssertFalse(launch.arguments.contains { $0.hasPrefix("hooks.") })
        XCTAssertEqual(launch.arguments, [
            "-c", "mcp_servers.vercel.enabled=false",
            "-c", #"mcp_servers.supabase.disabled_tools=["delete_branch","execute_sql"]"#,
        ])
    }

    func testAnActionOfAToolThatIsOffGetsNoDisabledTools() {
        var rules = PermissionRules()
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setTool("supabase", on: false)
        XCTAssertEqual(make(.codex, rules).arguments, ["-c", "mcp_servers.supabase.enabled=false"])
        XCTAssertEqual(make(.copilot, rules).arguments,
                       ["--plugin-dir", "\(folder)/copilot", "--disable-mcp-server=supabase"])
        XCTAssertEqual(make(.claudeCode, rules).arguments.last, "--disallowedTools=mcp__supabase")
    }

    func testServerNamesThatNeedQuotingOrNormalizing() {
        var rules = PermissionRules()
        rules.setTool("claude.ai Figma", on: false)
        rules.setAction(server: "my.db", action: "run \"it\"", on: false)
        let servers: Set<String> = ["claude.ai Figma", "my.db"]
        // Codex splits a `-c` key at every ".", so these get no start flag; the guard alone blocks them.
        XCTAssertEqual(make(.codex, rules, servers: servers).arguments, [])
        XCTAssertFalse(PermissionLaunch.codexFlags("my.db"))
        XCTAssertTrue(PermissionLaunch.codexFlags("supa_2-x"))
        XCTAssertEqual(make(.claudeCode, rules, servers: servers).arguments.last,
                       "--disallowedTools=mcp__claude_ai_Figma,mcp__my_db__run__it_")
        XCTAssertEqual(make(.copilot, rules, servers: servers).arguments, [
            "--plugin-dir", "\(folder)/copilot", "--disable-mcp-server=claude.ai Figma",
            "--excluded-tools=my_db-run__it_",
        ])
        let config = make(.openCode, rules).environment["OPENCODE_CONFIG_CONTENT"] ?? ""
        let permission = json(config)["permission"] as? [String: String]
        XCTAssertEqual(permission, ["claude_ai_Figma_*": "deny", "my_db_run__it_": "deny"])
    }

    func testOffToolsMissingFromServersGetNoServerFlagsButStayInRulesAndClaude() {
        let launch = make(.codex, rules, servers: ["supabase"], trust: trust)
        XCTAssertFalse(launch.arguments.contains { $0.contains("vercel") })
        let disabled = #"mcp_servers.supabase.disabled_tools=["delete_branch","execute_sql"]"#
        XCTAssertTrue(launch.arguments.contains(disabled))
        XCTAssertEqual(make(.codex, rules, servers: []).arguments.filter { $0.hasPrefix("mcp_servers") }, [])
        let copilot = make(.copilot, rules, servers: [])
        XCTAssertEqual(copilot.arguments, ["--plugin-dir", "\(folder)/copilot", "--deny-tool=shell(gh:*)"])
        XCTAssertTrue(make(.claudeCode, rules, servers: []).arguments.last?.hasPrefix("--disallowedTools=mcp__vercel,") ?? false)
        XCTAssertTrue(GuardRules.lines(kind: .codex, rules: rules).contains("prefix mcp__vercel__ vercel"))
    }

    func testCopilot() {
        let launch = make(.copilot, rules)
        XCTAssertEqual(launch.arguments, [
            "--plugin-dir", "\(folder)/copilot",
            "--disable-mcp-server=vercel",
            "--excluded-tools=supabase-delete_branch",
            "--excluded-tools=supabase-execute_sql",
            "--deny-tool=shell(gh:*)",
        ])
        XCTAssertEqual(launch.environment, ["CORAL_GUARD_AGENT": "A1"])
        XCTAssertTrue(launch.liveGuard)
    }

    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    func testOpenCode() throws {
        let launch = make(.openCode, rules)
        XCTAssertEqual(launch.arguments, ["--standalone"])
        XCTAssertEqual(launch.environment["CORAL_GUARD_AGENT"], "A1")
        XCTAssertTrue(launch.liveGuard)
        let config = try XCTUnwrap(launch.environment["OPENCODE_CONFIG_CONTENT"])
        XCTAssertFalse(config.contains("\n"))
        let object = json(config)
        XCTAssertEqual(object["plugin"] as? [String],
                       ["file:///Users/me/Library/Application%20Support/Coral%20Terminal/guard/opencode/"])
        let permission = try XCTUnwrap(object["permission"] as? [String: Any])
        XCTAssertEqual(permission["vercel_*"] as? String, "deny")
        XCTAssertEqual(permission["supabase_execute_sql"] as? String, "deny")
        XCTAssertEqual(permission["supabase_delete_branch"] as? String, "deny")
        XCTAssertNil(permission["vercel_deploy"])
        XCTAssertEqual(permission["bash"] as? [String: String], ["gh *": "deny"])

        let empty = json(make(.openCode, PermissionRules()).environment["OPENCODE_CONFIG_CONTENT"] ?? "")
        XCTAssertEqual(Set(empty.keys), ["plugin"])
    }

    func testEachKindUsesItsOwnSpellingOfAServer() throws {
        var rules = PermissionRules()
        rules.setTool("Supabase", on: false)
        rules.setAction(server: "Linear", action: "create_issue", on: false)
        let servers: Set<String> = ["supabase", "linear"]
        XCTAssertEqual(make(.claudeCode, rules, servers: servers).arguments.last,
                       "--disallowedTools=mcp__supabase,mcp__linear__create_issue")
        XCTAssertEqual(make(.codex, rules, servers: servers).arguments, [
            "-c", "mcp_servers.supabase.enabled=false",
            "-c", #"mcp_servers.linear.disabled_tools=["create_issue"]"#,
        ])
        XCTAssertEqual(make(.copilot, rules, servers: servers).arguments, [
            "--plugin-dir", "\(folder)/copilot", "--disable-mcp-server=supabase", "--excluded-tools=linear-create_issue",
        ])
        let config = make(.openCode, rules, servers: servers).environment["OPENCODE_CONFIG_CONTENT"] ?? ""
        XCTAssertEqual(json(config)["permission"] as? [String: String],
                       ["supabase_*": "deny", "linear_create_issue": "deny"])
        // A name the agent doesn't have keeps the switch's own spelling.
        XCTAssertEqual(make(.claudeCode, rules, servers: []).arguments.last,
                       "--disallowedTools=mcp__Supabase,mcp__Linear__create_issue")

        XCTAssertTrue(PermissionLaunch.flagsServer("Supabase", kind: .codex, servers: servers))
        XCTAssertFalse(PermissionLaunch.flagsServer("vercel", kind: .codex, servers: servers))
        XCTAssertFalse(PermissionLaunch.flagsServer("my.db", kind: .codex, servers: ["my.db"]))
        XCTAssertTrue(PermissionLaunch.flagsServer("my.db", kind: .copilot, servers: ["My.DB"]))
        XCTAssertTrue(PermissionLaunch.flagsServer("anything", kind: .claudeCode, servers: []))
    }

    func testShellGetsNothing() {
        var rules = self.rules
        rules.setSecret("GEMINI_API_KEY", on: false)
        XCTAssertEqual(make(.shell, rules),
                       PermissionLaunch(arguments: [], environment: [:], liveGuard: false, unsetVariables: []))
        XCTAssertEqual(PermissionLaunch.withoutGuard(kind: .shell, rules: rules, servers: []),
                       PermissionLaunch(arguments: [], environment: [:], liveGuard: false, unsetVariables: []))
    }

    func testAHiddenSecretIsUnsetAtStartForEveryAgentKind() {
        var rules = PermissionRules()
        rules.setSecret("OPENAI_API_KEY", on: false)
        rules.setSecret("GEMINI_API_KEY", on: false)
        rules.setSecret("not a name", on: false)
        let expected = ["GEMINI_API_KEY", "OPENAI_API_KEY"]
        for kind in [AgentKind.claudeCode, .codex, .copilot, .openCode] {
            for trust in [self.trust, nil] {
                let launch = make(kind, rules, trust: trust)
                XCTAssertEqual(launch.unsetVariables, expected, "\(kind)")
                // The guard's rules and the agent's own flags carry nothing for a secret.
                XCTAssertFalse(launch.arguments.contains { $0.contains("API_KEY") }, "\(kind)")
                XCTAssertFalse(launch.environment.values.contains { $0.contains("API_KEY") }, "\(kind)")
            }
            XCTAssertEqual(PermissionLaunch.withoutGuard(kind: kind, rules: rules, servers: []).unsetVariables,
                           expected, "\(kind)")
        }
        XCTAssertEqual(make(.claudeCode, rules),
                       PermissionLaunch(arguments: ["--settings", "\(folder)/claude-settings.json"],
                                        environment: ["CORAL_GUARD_AGENT": "A1"], liveGuard: true,
                                        unsetVariables: expected))
        XCTAssertEqual(make(.codex, rules),
                       PermissionLaunch(arguments: [], environment: ["CORAL_GUARD_AGENT": "A1"], liveGuard: false,
                                        unsetVariables: expected))
        let invalid = PermissionLaunch.make(kind: .copilot, agentID: "../x", rules: rules, guard: guardFiles,
                                            servers: [], codexTrust: nil)
        XCTAssertEqual(invalid.unsetVariables, expected)
        XCTAssertEqual(make(.claudeCode, PermissionRules()).unsetVariables, [])
    }

    func testCommandRunsTheAgentThroughEnvWithTheSecretsUnset() {
        let argv = ["/opt/homebrew/bin/claude", "--settings", "/x/claude-settings.json"]
        XCTAssertEqual(PermissionLaunch.command(argv, unsetting: []), argv)
        XCTAssertEqual(PermissionLaunch.command(argv, unsetting: ["GEMINI_API_KEY"]),
                       ["/usr/bin/env", "-u", "GEMINI_API_KEY"] + argv)
        XCTAssertEqual(PermissionLaunch.command(argv, unsetting: ["A", "B_2"]),
                       ["/usr/bin/env", "-u", "A", "-u", "B_2"] + argv)
        // Names that aren't variable names are dropped, so none can become an option or an assignment.
        XCTAssertEqual(PermissionLaunch.command(argv, unsetting: ["-i", "A=B", "", "OK"]),
                       ["/usr/bin/env", "-u", "OK"] + argv)
        XCTAssertEqual(PermissionLaunch.command(argv, unsetting: ["-i"]), argv)
        // An `=` in the agent's path: env would read it as a variable, so a shell runs it.
        let odd = ["/opt/a=b/claude", "--x"]
        XCTAssertEqual(PermissionLaunch.command(odd, unsetting: ["A"]),
                       ["/usr/bin/env", "-u", "A", "/bin/sh", "-c", "exec \"$@\"", "sh"] + odd)
        XCTAssertEqual(PermissionLaunch.command(odd, unsetting: []), odd)
    }

    func testAnAgentWhosePathHasAnEqualsSignRunsWithTheSecretUnset() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("coral-launch-\(UUID().uuidString)/a=b c")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root.deletingLastPathComponent()) }
        let agent = root.appendingPathComponent("agent=1")
        try Data("#!/bin/sh\nprintf 'args:%s|' \"$@\"\n/usr/bin/printenv\n".utf8).write(to: agent)
        XCTAssertEqual(chmod(agent.path, 0o700), 0)

        let command = PermissionLaunch.command([agent.path, "one two", "$HOME"], unsetting: ["CORAL_TEST_SECRET"])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = ["CORAL_TEST_SECRET": "s3cret", "CORAL_TEST_KEPT": "kept", "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(text.hasPrefix("args:one two|args:$HOME|"), text)
        XCTAssertTrue(text.contains("CORAL_TEST_KEPT=kept"), text)
        XCTAssertFalse(text.contains("s3cret"), text)
    }

    func testEnvRemovesTheSecretForReal() throws {
        let command = PermissionLaunch.command(["/usr/bin/printenv"], unsetting: ["CORAL_TEST_SECRET"])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = ["CORAL_TEST_SECRET": "s3cret", "CORAL_TEST_KEPT": "kept"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(text.contains("CORAL_TEST_KEPT=kept"), text)
        XCTAssertFalse(text.contains("s3cret"), text)
    }

    func testAnInvalidAgentIDGetsNoGuard() {
        let launch = PermissionLaunch.make(kind: .claudeCode, agentID: "../x", rules: rules, guard: guardFiles,
                                           servers: [], codexTrust: nil)
        XCTAssertFalse(launch.liveGuard)
        XCTAssertEqual(launch.environment, [:])
        XCTAssertEqual(launch.arguments.first?.hasPrefix("--disallowedTools="), true)
    }
}
