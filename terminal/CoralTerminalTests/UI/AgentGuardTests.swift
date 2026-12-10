import XCTest
@testable import CoralTerminal

/// The guard folder: what install writes and how safely, each agent's rules file, and the guard script run for
/// real against hook payloads.
final class AgentGuardTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AgentGuardTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    // MARK: Install

    func testInstallWritesPrivateFilesAndCreatesNewParentsPrivate() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("new/parent/guard"))
        try guardFiles.install()
        XCTAssertEqual(try mode(root.appendingPathComponent("new")), 0o700)
        XCTAssertEqual(try mode(root.appendingPathComponent("new/parent")), 0o700)
        XCTAssertEqual(try mode(guardFiles.folder), 0o700)
        for folder in [guardFiles.copilotFolder, guardFiles.openCodeFolder, guardFiles.agentsFolder] {
            XCTAssertEqual(try mode(folder), 0o700, folder.path)
        }
        for file in guardFiles.files {
            let url = guardFiles.folder.appendingPathComponent(file.path)
            XCTAssertEqual(try text(url), file.contents, file.path)
            XCTAssertEqual(try mode(url), 0o600, file.path)
        }
        XCTAssertEqual(try text(guardFiles.scriptURL), AgentGuard.script)
        XCTAssertTrue(AgentGuard.script.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(AgentGuard.script.hasSuffix("exit 0\n"))
        XCTAssertTrue(AgentGuard.openCodePlugin.hasSuffix("export default { id: \"coral-guard\", setup }\n"))
        XCTAssertEqual(try text(guardFiles.copilotFolder.appendingPathComponent("plugin.json")),
                       #"{"name":"coral-guard","version":"1.0.0","description":"Coral Terminal: blocks what you turned off for this agent"}"#)
    }

    func testInstallRewritesOnlyWhatDiffers() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        let script = guardFiles.scriptURL
        let settings = guardFiles.claudeSettingsURL
        let inode = { (url: URL) throws -> Int in
            try (FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.intValue ?? -1
        }
        let scriptInode = try inode(script)
        try Data("changed".utf8).write(to: settings)
        try guardFiles.install()
        XCTAssertEqual(try inode(script), scriptInode)
        XCTAssertEqual(try text(settings), guardFiles.files.first { $0.path == "claude-settings.json" }?.contents)
        XCTAssertEqual(try mode(settings), 0o600)
    }

    func testSymlinkedGuardFolderThrowsAndWritesNothing() throws {
        let target = root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("guard")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let guardFiles = AgentGuard(folder: link)
        XCTAssertThrowsError(try guardFiles.install())
        XCTAssertThrowsError(try guardFiles.writeRules(agentID: "A1", kind: .codex, rules: PermissionRules()))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testSymlinkedFileInTheFolderThrowsAndWritesNothing() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        let victim = root.appendingPathComponent("victim")
        try Data("mine".utf8).write(to: victim)
        try FileManager.default.removeItem(at: guardFiles.claudeSettingsURL)
        try FileManager.default.createSymbolicLink(at: guardFiles.claudeSettingsURL, withDestinationURL: victim)
        try Data("old".utf8).write(to: guardFiles.scriptURL)
        XCTAssertThrowsError(try guardFiles.install())
        XCTAssertEqual(try text(victim), "mine")
        XCTAssertEqual(try text(guardFiles.scriptURL), "old")

        let agent = guardFiles.agentsFolder.appendingPathComponent("A1")
        try FileManager.default.createSymbolicLink(at: agent, withDestinationURL: root)
        XCTAssertThrowsError(try guardFiles.writeRules(agentID: "A1", kind: .codex, rules: PermissionRules()))
        XCTAssertThrowsError(try guardFiles.removeAgent("A1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("rules").path))
    }

    // MARK: Rules files

    func testWriteRulesAndRemoveAgent() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        var rules = PermissionRules()
        rules.setTool("vercel", on: false)
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setCLI("gh", on: false)
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: rules)
        let url = guardFiles.rulesURL(agentID: "A1")
        XCTAssertEqual(try text(url),
                       "cli gh\nprefix mcp__vercel__ vercel\ntool mcp__supabase__execute_sql execute_sql\n")
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try mode(guardFiles.folder), 0o700)

        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: PermissionRules())
        XCTAssertEqual(try text(url), "")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["rules"])

        try guardFiles.removeAgent("A1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        XCTAssertNoThrow(try guardFiles.removeAgent("A1"))
    }

    func testInvalidAgentIDThrowsAndWritesNothing() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        for id in ["../x", "", String(repeating: "a", count: 65), "a/b", "a b", "a.b"] {
            XCTAssertFalse(AgentGuard.isValidAgentID(id), id)
            XCTAssertThrowsError(try guardFiles.writeRules(agentID: id, kind: .codex, rules: PermissionRules()), id)
            XCTAssertThrowsError(try guardFiles.removeAgent(id), id)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.folder.path))
        XCTAssertTrue(AgentGuard.isValidAgentID(String(repeating: "a", count: 64)))
        XCTAssertTrue(AgentGuard.isValidAgentID("8F1C-a2"))
    }

    func testLinesSkipActionsOfAToolThatIsOff() {
        var rules = PermissionRules()
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setTool("supabase", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .codex, rules: rules), ["prefix mcp__supabase__ supabase"])
    }

    func testLinesPerAgentKindAndNormalizedNames() {
        var rules = PermissionRules()
        rules.setTool("claude.ai Figma", on: false)
        rules.setAction(server: "my.db", action: "run query", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .claudeCode, rules: rules),
                       ["prefix mcp__claude_ai_Figma__ claude_ai_Figma", "tool mcp__my_db__run_query run_query"])
        XCTAssertEqual(GuardRules.lines(kind: .openCode, rules: rules),
                       ["prefix claude_ai_Figma_ claude_ai_Figma", "tool my_db_run_query run_query"])
        XCTAssertEqual(GuardRules.lines(kind: .copilot, rules: rules),
                       ["prefix claude_ai_Figma- claude_ai_Figma", "tool my_db-run_query run_query"])
        XCTAssertEqual(GuardRules.lines(kind: .shell, rules: rules), [])
    }

    func testCLINamesThatCantBeMatchedAreLeftOut() {
        var rules = PermissionRules()
        rules.setCLI("GH", on: false)
        rules.setCLI("g h", on: false)
        rules.setTool("...", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .claudeCode, rules: rules), [])
        rules.setCLI("vercel", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .claudeCode, rules: rules), ["cli vercel"])
    }

    func testSecretLinesAreLowercasedSortedAndOnlyForAgents() {
        var rules = PermissionRules()
        rules.setSecret("GEMINI_API_KEY", on: false)
        rules.setSecret("Aws_Token", on: false)
        rules.setSecret("not a name", on: false)
        rules.setSecret("9KEY", on: false)
        rules.setCLI("gh", on: false)
        for kind in [AgentKind.claudeCode, .codex, .copilot, .openCode] {
            XCTAssertEqual(GuardRules.lines(kind: kind, rules: rules),
                           ["cli gh", "secret aws_token", "secret gemini_api_key"], "\(kind)")
        }
        XCTAssertEqual(GuardRules.lines(kind: .shell, rules: rules), [])
    }

    func testTheEmbeddedGuardKnowsSecrets() {
        XCTAssertTrue(AgentGuard.script.contains("\tsecret)\n"))
        XCTAssertTrue(AgentGuard.script.contains("grep -Eq '^(cli|secret) '"))
        XCTAssertTrue(AgentGuard.openCodePlugin.contains(#"verb === "secret" && /^[a-z0-9_]+$/"#))
    }

    // MARK: The guard, run for real

    private struct Run {
        var out: String
        var status: Int32
    }

    private func run(_ executable: String, _ arguments: [String], input: String,
                     environment: [String: String]) throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = root
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // The guard may exit before reading: a late write must fail, not raise SIGPIPE in the test host.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(out: String(decoding: out, as: UTF8.self), status: process.terminationStatus)
    }

    private func installedGuard(_ folder: URL) throws -> AgentGuard {
        let guardFiles = AgentGuard(folder: folder)
        try guardFiles.install()
        var rules = PermissionRules()
        rules.setAction(server: "supabase", action: "execute_sql", on: false)
        rules.setCLI("gh", on: false)
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: rules)
        try guardFiles.writeRules(agentID: "C1", kind: .copilot, rules: rules)
        return guardFiles
    }

    private func guardRun(_ guardFiles: AgentGuard, _ kind: String, _ payload: String,
                          agent: String? = "A1") throws -> Run {
        let environment = agent.map { [PermissionLaunch.agentVariable: $0] } ?? [:]
        return try run("/bin/sh", [guardFiles.scriptURL.path, kind], input: payload, environment: environment)
    }

    func testGuardScriptRefusesWhatIsOffAndLetsTheRestThrough() throws {
        let guardFiles = try installedGuard(root.appendingPathComponent("guard"))
        let sql = #"{"tool_name":"mcp__supabase__execute_sql","tool_input":{"query":"select 1"}}"#
        let blocked = try guardRun(guardFiles, "claude", sql)
        XCTAssertEqual(blocked.status, 0)
        XCTAssertTrue(blocked.out.contains(#""permissionDecision":"deny""#), blocked.out)
        XCTAssertTrue(blocked.out.contains("execute_sql is turned off"), blocked.out)
        let json = try JSONSerialization.jsonObject(with: Data(blocked.out.utf8)) as? [String: Any]
        XCTAssertNotNil(json?["hookSpecificOutput"])

        let other = #"{"tool_name":"mcp__supabase__list_tables","tool_input":{}}"#
        XCTAssertEqual(try guardRun(guardFiles, "claude", other).out, "")

        let gh = #"{"tool_name":"Bash","tool_input":{"command":"bash -c 'gh pr list'"}}"#
        XCTAssertTrue(try guardRun(guardFiles, "codex", gh).out.contains(#""permissionDecision":"deny""#))
        let pages = #"{"tool_name":"Bash","tool_input":{"command":"git checkout gh-pages"}}"#
        XCTAssertEqual(try guardRun(guardFiles, "claude", pages).out, "")

        XCTAssertEqual(try guardRun(guardFiles, "claude", sql, agent: nil).out, "")
        XCTAssertEqual(try guardRun(guardFiles, "claude", sql, agent: "nobody").out, "")
    }

    func testGuardScriptReadsCopilotArgumentsAsObjectOrString() throws {
        let guardFiles = try installedGuard(root.appendingPathComponent("guard"))
        let object = #"{"toolName":"bash","toolArgs":{"command":"gh pr list"}}"#
        let string = #"{"toolName":"bash","toolArgs":"{\"command\":\"gh pr list\"}"}"#
        for payload in [object, string] {
            let out = try guardRun(guardFiles, "copilot", payload, agent: "C1").out
            let json = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]
            XCTAssertEqual(json?["permissionDecision"] as? String, "deny", payload)
        }
        let allowed = #"{"toolName":"bash","toolArgs":{"command":"git status"}}"#
        XCTAssertEqual(try guardRun(guardFiles, "copilot", allowed, agent: "C1").out, "")
    }

    func testHookCommandsQuoteAFolderWithASpaceAndAQuote() throws {
        let guardFiles = try installedGuard(root.appendingPathComponent("Coral Te'rminal/guard"))
        let sql = #"{"tool_name":"mcp__supabase__execute_sql","tool_input":{}}"#
        let env = [PermissionLaunch.agentVariable: "A1"]

        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: guardFiles.claudeSettingsURL))
        let preToolUse = ((settings as? [String: Any])?["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
        let claudeHook = (preToolUse?.first?["hooks"] as? [[String: Any]])?.first
        XCTAssertEqual(preToolUse?.first?["matcher"] as? String, "*")
        XCTAssertEqual(claudeHook?["timeout"] as? Int, 30)
        let claudeCommand = try XCTUnwrap(claudeHook?["command"] as? String)
        XCTAssertEqual(claudeCommand, "/bin/sh '\(root.path)/Coral Te'\\''rminal/guard/guard.sh' claude")
        XCTAssertTrue(try run("/bin/sh", ["-c", claudeCommand], input: sql, environment: env).out
            .contains(#""permissionDecision":"deny""#))

        let hooks = try JSONSerialization.jsonObject(
            with: Data(contentsOf: guardFiles.copilotFolder.appendingPathComponent("hooks.json"))) as? [String: Any]
        XCTAssertEqual(hooks?["version"] as? Int, 1)
        let copilotHook = ((hooks?["hooks"] as? [String: Any])?["preToolUse"] as? [[String: Any]])?.first
        XCTAssertEqual(copilotHook?["timeoutSec"] as? Int, 30)
        let copilotCommand = try XCTUnwrap(copilotHook?["bash"] as? String)
        XCTAssertTrue(copilotCommand.hasSuffix(" copilot"))
        let payload = #"{"toolName":"bash","toolArgs":{"command":"gh pr list"}}"#
        XCTAssertTrue(try run("/bin/sh", ["-c", copilotCommand], input: payload, environment: env).out
            .contains(#""permissionDecision":"deny""#))
    }

    func testGuardFailsClosedOnACallItCantReadWhileARuleIsSet() throws {
        let guardFiles = try installedGuard(root.appendingPathComponent("guard"))
        let deep = String(repeating: "[", count: 513) + String(repeating: "]", count: 513)
        for (tool, refused) in [("mcp__supabase__execute_sql", true), ("mcp__supabase__list_tables", false)] {
            let nested = #"{"tool_name":"\#(tool)","tool_input":{"a":\#(deep)}}"#
            let zero = #"{"tool_name":"\#(tool)","tool_input":{"query":"a\u0000b"}}"#
            for payload in [nested, zero] {
                let out = try guardRun(guardFiles, "claude", payload).out
                XCTAssertEqual(out.contains(#""permissionDecision":"deny""#), refused, "\(tool): \(out)")
                if refused { XCTAssertTrue(out.contains("execute_sql is turned off"), out) }
            }
        }
        // Not JSON at all: refused while any rule is set, with a reason that says the guard couldn't check.
        let garbage = try guardRun(guardFiles, "claude", "not json {")
        XCTAssertTrue(garbage.out.contains(#""permissionDecision":"deny""#), garbage.out)
        XCTAssertTrue(garbage.out.contains("couldn't check this call"), garbage.out)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(garbage.out.utf8)))
        XCTAssertTrue(try guardRun(guardFiles, "copilot", "not json {", agent: "C1").out.contains(#""deny""#))
        // An empty rules file: nothing is off, so nothing is refused.
        try guardFiles.writeRules(agentID: "E1", kind: .claudeCode, rules: PermissionRules())
        XCTAssertEqual(try guardRun(guardFiles, "claude", "not json {", agent: "E1").out, "")
    }

    func testGuardRefusesShellCommandsThatNameAHiddenSecret() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        var rules = PermissionRules()
        rules.setSecret("GEMINI_API_KEY", on: false)
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: rules)
        try guardFiles.writeRules(agentID: "C1", kind: .copilot, rules: rules)
        XCTAssertEqual(try text(guardFiles.rulesURL(agentID: "A1")), "secret gemini_api_key\n")
        func refused(_ command: String, kind: String = "claude") throws -> Bool {
            let payload = kind == "copilot"
                ? #"{"toolName":"bash","toolArgs":{"command":"\#(command)"}}"#
                : #"{"tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#
            let out = try guardRun(guardFiles, kind, payload, agent: kind == "copilot" ? "C1" : "A1").out
            if out.contains(#""permissionDecision":"deny""#) {
                XCTAssertTrue(out.contains("gemini_api_key is turned off"), out)
                return true
            }
            XCTAssertEqual(out, "")
            return false
        }
        for command in ["echo $GEMINI_API_KEY", "echo ${GEMINI_API_KEY}", "printenv GEMINI_API_KEY",
                        "env | grep gemini_api_key", "curl -H \\\"x-goog-api-key: $GEMINI_API_KEY\\\" x"] {
            XCTAssertTrue(try refused(command), command)
            XCTAssertTrue(try refused(command, kind: "codex"), command)
            XCTAssertTrue(try refused(command, kind: "copilot"), command)
        }
        // Only letters, digits and _ continue a name: a program's or a shell's use of it is refused.
        for command in ["node -e 'console.log(process.env.GEMINI_API_KEY)'", "echo $GEMINI_API_KEY-x",
                        "echo $GEMINI_API_KEY.", "echo GEMINI_API_KEY"] {
            XCTAssertTrue(try refused(command), command)
            XCTAssertTrue(try refused(command, kind: "codex"), command)
            XCTAssertTrue(try refused(command, kind: "copilot"), command)
        }
        for command in ["echo GEMINI_API_KEY_OLD", "echo $MY_GEMINI_API_KEY", "echo MY_GEMINI_API_KEY",
                        "git status"] {
            XCTAssertFalse(try refused(command), command)
            XCTAssertFalse(try refused(command, kind: "codex"), command)
            XCTAssertFalse(try refused(command, kind: "copilot"), command)
        }
        // Codex can send its command as an argument list: matched on its JSON text, not plutil's count.
        func refusedList(_ argv: [String]) throws -> Bool {
            let list = String(decoding: try JSONSerialization.data(withJSONObject: argv), as: UTF8.self)
            let payload = #"{"tool_name":"shell","tool_input":{"command":\#(list)}}"#
            return try guardRun(guardFiles, "codex", payload).out.contains(#""permissionDecision":"deny""#)
        }
        XCTAssertTrue(try refusedList(["bash", "-lc", "echo $GEMINI_API_KEY"]))
        XCTAssertTrue(try refusedList(["node", "-e", "console.log(process.env.GEMINI_API_KEY)"]))
        XCTAssertTrue(try refusedList(["printenv", "GEMINI_API_KEY"]))
        XCTAssertFalse(try refusedList(["printenv", "GEMINI_API_KEY_OLD"]))
        XCTAssertFalse(try refusedList(["git", "status"]))
        // Not a shell call: a secret rule says nothing about it.
        let read = #"{"tool_name":"Read","tool_input":{"file_path":"/x"}}"#
        XCTAssertEqual(try guardRun(guardFiles, "claude", read).out, "")
    }

    func testAPayloadItCantReadWithACommandIsRefusedWhileASecretIsHidden() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        var rules = PermissionRules()
        rules.setSecret("GEMINI_API_KEY", on: false)
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: rules)
        // plutil refuses \u0000, so the command can't be read: refused, saying the guard couldn't check.
        let zero = #"{"tool_name":"Bash","tool_input":{"command":"echo a\u0000b"}}"#
        let out = try guardRun(guardFiles, "claude", zero).out
        XCTAssertTrue(out.contains(#""permissionDecision":"deny""#), out)
        XCTAssertTrue(out.contains("couldn't check this call"), out)
        // Same payload without a command: nothing to check against a secret.
        let noCommand = #"{"tool_name":"Read","tool_input":{"file_path":"a\u0000b"}}"#
        XCTAssertEqual(try guardRun(guardFiles, "claude", noCommand).out, "")
    }

    func testGuardRefusesInputOverItsLimit() throws {
        let guardFiles = try installedGuard(root.appendingPathComponent("guard"))
        let padding = String(repeating: "x", count: 16 * 1024 * 1024)
        let payload = #"{"tool_name":"mcp__supabase__list_tables","tool_input":{"a":"\#(padding)"}}"#
        XCTAssertTrue(try guardRun(guardFiles, "claude", payload).out.contains(#""permissionDecision":"deny""#))
    }

    func testGuardMatchesNamesIgnoringCase() throws {
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        var rules = PermissionRules()
        rules.setTool("Supabase", on: false)
        rules.setAction(server: "Linear", action: "Create_Issue", on: false)
        rules.setCLI("gh", on: false)
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: rules)
        func refused(_ payload: String) throws -> Bool {
            try guardRun(guardFiles, "claude", payload).out.contains(#""permissionDecision":"deny""#)
        }
        XCTAssertTrue(try refused(#"{"tool_name":"MCP__supabase__list_tables","tool_input":{}}"#))
        XCTAssertTrue(try refused(#"{"tool_name":"mcp__LINEAR__create_issue","tool_input":{}}"#))
        XCTAssertFalse(try refused(#"{"tool_name":"mcp__linear__list_issues","tool_input":{}}"#))
        XCTAssertTrue(try refused(#"{"tool_name":"Bash","tool_input":{"command":"GH pr list"}}"#))
    }

    func testKeepLetsAnOnServerThroughUnderAnOffPrefix() throws {
        var rules = PermissionRules()
        rules.setTool("GitHub", on: false)
        let servers: Set<String> = ["github", "github-enterprise", "github_tools"]
        XCTAssertEqual(GuardRules.lines(kind: .copilot, rules: rules, servers: servers),
                       ["keep github-enterprise-", "prefix github- github"])
        XCTAssertEqual(GuardRules.lines(kind: .openCode, rules: rules, servers: servers),
                       ["keep github_tools_", "prefix github_ github"])
        // Claude Code's prefixes end in "__", so no server's starts like another's.
        XCTAssertEqual(GuardRules.lines(kind: .claudeCode, rules: rules, servers: servers),
                       ["prefix mcp__github__ github"])

        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        try guardFiles.install()
        var simple = PermissionRules()
        simple.setTool("github", on: false)
        try guardFiles.writeRules(agentID: "C1", kind: .copilot, rules: simple, servers: ["github", "github-enterprise"])
        XCTAssertEqual(try text(guardFiles.rulesURL(agentID: "C1")), "keep github-enterprise-\nprefix github- github\n")
        func refused(_ tool: String) throws -> Bool {
            try guardRun(guardFiles, "copilot", #"{"toolName":"\#(tool)","toolArgs":{}}"#, agent: "C1").out
                .contains(#""deny""#)
        }
        XCTAssertTrue(try refused("github-list_issues"))
        XCTAssertFalse(try refused("github-enterprise-list_issues"))
        XCTAssertFalse(try refused("GitHub-Enterprise-list_issues"))
    }

    func testAnOnServerWhosePrefixAnOffOneStartsLikeGetsNoKeep() {
        // "a-b" on would keep "a-b-", which "a-b-c-" (off) starts like: its calls must stay refused.
        var rules = PermissionRules()
        rules.setTool("a", on: false)
        rules.setTool("a-b-c", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .copilot, rules: rules, servers: ["a", "a-b", "a-b-c"]),
                       ["prefix a- a", "prefix a-b-c- a-b-c"])
    }

    func testLinesUseTheAgentsOwnSpelling() {
        var rules = PermissionRules()
        rules.setTool("Supabase", on: false)
        rules.setAction(server: "Linear", action: "create_issue", on: false)
        XCTAssertEqual(GuardRules.lines(kind: .codex, rules: rules, servers: ["supabase", "linear"]),
                       ["prefix mcp__supabase__ supabase", "tool mcp__linear__create_issue create_issue"])
        XCTAssertEqual(GuardRules.lines(kind: .codex, rules: rules),
                       ["prefix mcp__Supabase__ Supabase", "tool mcp__Linear__create_issue create_issue"])
    }

    func testQuoting() {
        XCTAssertEqual(GuardQuote.shell("a'b c"), #"'a'\''b c'"#)
        XCTAssertEqual(GuardQuote.json("a\"b\\c\nd"), #""a\"b\\c\nd""#)
        XCTAssertEqual(GuardQuote.toml("x\u{1}"), #""x\u0001""#)
        XCTAssertEqual(GuardQuote.tomlKey("supabase-2_x"), "supabase-2_x")
        XCTAssertEqual(GuardQuote.tomlKey("claude.ai Figma"), #""claude.ai Figma""#)
        XCTAssertEqual(GuardQuote.tomlKey(""), #""""#)
    }
}
