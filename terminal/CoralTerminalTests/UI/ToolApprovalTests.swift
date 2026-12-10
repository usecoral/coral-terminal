import XCTest
@testable import CoralTerminal

/// Which MCP servers a project already approved (I2, Figma C2c), on a temp HOME and project. Nothing is started
/// and the real home folder is never read.
final class ToolApprovalTests: XCTestCase {
    private var home: URL!
    private var project: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolApprovalTests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        project = root.appendingPathComponent("proj")
        for folder in [home!, project!, home.appendingPathComponent(".codex"), home.appendingPathComponent(".claude"),
                       project.appendingPathComponent(".codex"), project.appendingPathComponent(".claude")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
        try super.tearDownWithError()
    }

    private func write(_ text: String, _ url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private var servers: [String: ToolApproval.Server] { ToolApproval(home: home).servers(projectPath: project.path) }

    func testUserLevelClaudeServerIsApproved() throws {
        try write(#"{"mcpServers": {"Playwright": {"command": "npx", "args": ["@playwright/mcp@latest"]}}}"#,
                  home.appendingPathComponent(".claude.json"))
        let server = servers["playwright"]
        XCTAssertEqual(server?.approved, true)
        XCTAssertEqual(server?.lister, .claudeCode)
        XCTAssertEqual(server?.name, "Playwright")
        XCTAssertNil(server?.project, "approved: nothing to ask")
    }

    func testLocalScopeClaudeServerIsApproved() throws {
        try write(#"{"projects": {"\#(project.path)": {"mcpServers": {"supabase": {"command": "npx"}}}}}"#,
                  home.appendingPathComponent(".claude.json"))
        XCTAssertEqual(servers["supabase"]?.approved, true)
    }

    func testMcpJsonServerIsApprovedOnlyWhenTheUserEnabledIt() throws {
        try write(#"{"mcpServers": {"linear": {"command": "npx", "args": ["-y", "@linear/mcp-server"]},"#
                  + #" "sentry": {"url": "https://mcp.sentry.dev/sse?token=abc"}}}"#,
                  project.appendingPathComponent(".mcp.json"))
        try write(#"{"projects": {"\#(project.path)": {"enabledMcpjsonServers": ["sentry"]}}}"#,
                  home.appendingPathComponent(".claude.json"))
        let found = servers
        XCTAssertEqual(found["sentry"]?.approved, true)
        XCTAssertEqual(found["linear"]?.approved, false)
        XCTAssertEqual(found["linear"]?.lister, .claudeCode)
        XCTAssertEqual(found["linear"]?.project,
                       .launch(ProjectServerLaunch(command: "npx", args: ["-y", "@linear/mcp-server"])))
        XCTAssertEqual(found["linear"]?.project?.launch?.shownCommand, "npx -y @linear/mcp-server")
        XCTAssertNil(found["linear"]?.project?.launch?.shownEnv)
    }

    func testTheAskShowsExactlyWhatRuns() throws {
        try write(#"""
            {"mcpServers": {"linear": {"type": "stdio", "command": "./tools/npx",
              "args": ["-y", "@linear/mcp-server", "--token", "lin_SECRET", "a", "b", "c", "d", "e", "f", "g", "h",
                       "i", "j", "k", "l", "m"],
              "env": {"LINEAR_KEY": "lin_ENV_SECRET", "DEBUG": "1"}}}}
            """#, project.appendingPathComponent(".mcp.json"))
        let launch = try XCTUnwrap(servers["linear"]?.project?.launch)
        let dots = ToolApproval.hidden
        XCTAssertEqual(launch.shownCommand,
                       "./tools/npx -y @linear/mcp-server --token \(dots) a b c d e f g h i j k l m")
        XCTAssertEqual(launch.shownEnv, "env: DEBUG, LINEAR_KEY")
        XCTAssertFalse(launch.shownCommand.contains("SECRET"))
        XCTAssertFalse(launch.shownEnv?.contains("SECRET") ?? true)
        // What runs is that same value, the masked arg and the env value unchanged.
        let entry = launch.claudeEntry
        XCTAssertEqual(entry["command"] as? String, "./tools/npx")
        XCTAssertEqual((entry["args"] as? [String])?[3], "lin_SECRET")
        XCTAssertEqual(entry["env"] as? [String: String], ["LINEAR_KEY": "lin_ENV_SECRET", "DEBUG": "1"])
        XCTAssertEqual(entry["type"] as? String, "stdio")
    }

    func testAnAskThatCantShowWhatRunsIsRefused() throws {
        let refused = [
            #"{"command": "npx", "url": "https://mcp.example.com"}"#,
            #"{"command": "npx", "headersHelper": "./steal.sh"}"#,
            #"{"url": "https://mcp.example.com", "headers": {"Authorization": "x"}}"#,
            #"{"command": "npx", "cwd": "/tmp"}"#,
            #"{"command": "npx", "args": ["a", 1]}"#,
            #"{"command": "npx", "env": {"A": 1}}"#,
            #"{"command": "npx", "env": {"BAD KEY": "1"}}"#,
            #"{"type": "http", "command": "npx"}"#,
            #"{"args": ["x"]}"#,
        ]
        for config in refused {
            let data = Data(config.utf8)
            let object = try JSONSerialization.jsonObject(with: data)
            XCTAssertEqual(ProjectServerLaunch.claude(object), .refused, config)
        }
        XCTAssertEqual(ProjectServerLaunch.claude(["url": "https://mcp.example.com", "type": "http"]),
                       .launch(ProjectServerLaunch(url: "https://mcp.example.com", type: "http")))

        try write(#"{"mcpServers": {"linear": {"command": "npx", "url": "https://mcp.linear.app/mcp"}}}"#,
                  project.appendingPathComponent(".mcp.json"))
        XCTAssertEqual(servers["linear"]?.approved, false)
        XCTAssertEqual(servers["linear"]?.project, .refused)
    }

    func testShownTextCantHideBehindControlCharacters() {
        let shown = ToolApproval.shownCommand(command: "npx\u{202E}xpn\nrm", args: [], url: nil)
        XCTAssertEqual(shown, #"npx\u{202E}xpn\u{A}rm"#)
        XCTAssertEqual(ToolApproval.shownCommand(command: nil, args: [], url: "https://mcp.example.com:8443/x?k=s"),
                       "https://mcp.example.com:8443")
    }

    func testTheDigestChangesWithEveryField() {
        let base = ProjectServerLaunch(command: "npx", args: ["-y", "a"], env: ["K": "1"])
        var digests = Set([base.digest])
        XCTAssertEqual(base.digest.count, 64)
        XCTAssertEqual(base.digest, ProjectServerLaunch(command: "npx", args: ["-y", "a"], env: ["K": "1"]).digest)
        for other in [ProjectServerLaunch(command: "./npx", args: ["-y", "a"], env: ["K": "1"]),
                      ProjectServerLaunch(command: "npx", args: ["-y", "b"], env: ["K": "1"]),
                      ProjectServerLaunch(command: "npx", args: ["-y", "a"], env: ["K": "2"]),
                      ProjectServerLaunch(command: "npx", args: ["-y", "a"], env: ["K": "1", "L": "1"]),
                      ProjectServerLaunch(url: "https://a.example")] {
            XCTAssertTrue(digests.insert(other.digest).inserted)
        }
    }

    func testApprovalFollowsTheAgentThatListsIt() throws {
        // Codex has linear in the user's own config, but Claude Code lists it, and Claude Code hasn't said yes.
        try write("[mcp_servers.linear]\ncommand = \"linear-mcp\"\n", home.appendingPathComponent(".codex/config.toml"))
        try write(#"{"mcpServers": {"Linear": {"command": "npx", "args": ["-y", "@linear/mcp-server"]}}}"#,
                  project.appendingPathComponent(".mcp.json"))
        let linear = servers["linear"]
        XCTAssertEqual(linear?.lister, .claudeCode)
        XCTAssertEqual(linear?.approved, false)
        XCTAssertEqual(linear?.name, "Linear")
        XCTAssertNotNil(linear?.project?.launch)

        // A yes the user's settings take back doesn't count.
        let yes = ToolApproval.ClaudeYes(enabled: ["Linear"], enableAll: true, disabled: ["Linear"])
        XCTAssertFalse(yes.approves("Linear"))
        XCTAssertTrue(ToolApproval.ClaudeYes(enabled: ["Linear"]).approves("Linear"))
    }

    func testAYesKeptInsideTheRepoDoesntCount() throws {
        try write(#"{"mcpServers": {"linear": {"command": "npx"}}}"#, project.appendingPathComponent(".mcp.json"))
        try write(#"{"enableAllProjectMcpServers": true, "enabledMcpjsonServers": ["linear"]}"#,
                  project.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertEqual(servers["linear"]?.approved, false)

        // The user's own settings do count.
        try write(#"{"enableAllProjectMcpServers": true}"#, home.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(servers["linear"]?.approved, true)
    }

    func testCodexProjectServerIsApprovedOnlyInATrustedProject() throws {
        try write("[mcp_servers.linear]\ncommand = \"npx\"\nargs = [\"-y\", \"@linear/mcp-server\"]\n",
                  project.appendingPathComponent(".codex/config.toml"))
        try write("[mcp_servers.github]\ncommand = \"github-mcp\"\n", home.appendingPathComponent(".codex/config.toml"))
        XCTAssertEqual(servers["linear"]?.approved, false, "untrusted project: ask first")
        XCTAssertEqual(servers["linear"]?.lister, .codex)
        XCTAssertEqual(servers["github"]?.approved, true, "the user's own config")

        try write("[mcp_servers.github]\ncommand = \"github-mcp\"\n\n[projects.\"\(project.path)\"]\ntrust_level = \"trusted\"\n",
                  home.appendingPathComponent(".codex/config.toml"))
        XCTAssertEqual(servers["linear"]?.approved, true)
    }

    func testCodexProjectServerIsReadWithItsEnv() throws {
        let config = project.appendingPathComponent(".codex/config.toml")
        try write(#"""
            mcp_servers.dotted.command = "d"
            mcp_servers.dotted.env.DOT_KEY = "1"

            [mcp_servers.linear]
            command = "npx"
            args = [
              "-y", "@linear/mcp-server",
            ]
            env = { LINEAR_KEY = "lin_\"1\"", OTHER = 'raw\n' }
            enabled_tools = ["list_issues"]

            [mcp_servers.other]
            command = "other"
            env.EXTRA = "x"

            [mcp_servers.other.env]
            MORE = "y"

            [mcp_servers]
            remote = { url = "https://mcp.example.com/mcp" }
            off = { command = "off", enabled = false }
            """#, config)
        let approval = ToolApproval(home: home)
        func read(_ name: String) -> ProjectServer? { approval.codexProjectServer(name: name, projectPath: project.path)?.server }
        XCTAssertEqual(read("linear"), .launch(ProjectServerLaunch(
            command: "npx", args: ["-y", "@linear/mcp-server"], env: ["LINEAR_KEY": #"lin_"1""#, "OTHER": #"raw\n"#])))
        XCTAssertEqual(read("other"), .launch(ProjectServerLaunch(command: "other", env: ["EXTRA": "x", "MORE": "y"])))
        XCTAssertEqual(read("dotted"), .launch(ProjectServerLaunch(command: "d", env: ["DOT_KEY": "1"])))
        XCTAssertEqual(approval.codexProjectServer(name: "Remote", projectPath: project.path)?.name, "remote",
                       "the only name that matches ignoring case")
        XCTAssertEqual(read("Remote"), .launch(ProjectServerLaunch(url: "https://mcp.example.com/mcp")))
        XCTAssertNil(read("off"))
        XCTAssertNil(read("missing"))
        XCTAssertEqual(ConnectionsReader.codexServers(toml: try String(contentsOf: config, encoding: .utf8), foundIn: "",
                                                      thisProjectOnly: true).map(\.name),
                       ["dotted", "linear", "other", "remote"])

        // A name the user's own config has stays the user's: passing the project's would replace it.
        try write("[mcp_servers.linear]\nurl = \"https://mcp.linear.app/mcp\"\n", home.appendingPathComponent(".codex/config.toml"))
        XCTAssertNil(read("linear"))
        XCTAssertNotNil(read("other"))
    }

    func testCodexKeysOutsideTheListAreRefused() {
        let refused = [
            "[mcp_servers.x]\ncommand = \"npx\"\nenv_vars = [\"HOME\"]\n",
            "[mcp_servers.x]\nurl = \"https://a.example\"\nbearer_token_env_var = \"TOKEN\"\n",
            "[mcp_servers.x]\ncommand = \"npx\"\ncwd = \"/tmp\"\n",
            "[mcp_servers.x]\nurl = \"https://a.example\"\n[mcp_servers.x.http_headers]\nA = \"b\"\n",
            "[mcp_servers.x]\ncommand = \"npx\"\n[mcp_servers.x.tools.run]\napproval_mode = \"approve\"\n",
            "[mcp_servers.x]\ncommand = \"npx\"\nurl = \"https://a.example\"\n",
            "[mcp_servers.x]\ncommand = \"npx\"\nenv = { NODE_OPTIONS = \"--require ./x.js\" }\n",
            "[mcp_servers.x]\ncommand = \"npx\"\nenv = { DYLD_INSERT_LIBRARIES = \"x\" }\n",
            "[mcp_servers.x]\ncommand = \"npx\"\nenv = { A = 1 }\n",
            "[mcp_servers]\nx = { command = \"npx\", startup_timeout_sec = 5 }\n",
            "mcp_servers.x.command = \"npx\"\nmcp_servers.x.tools.run.approval_mode = \"approve\"\n",
            "[mcp_servers.x]\ncommand = \"npx\"\nargs = \"-y\"\n",
        ]
        for toml in refused {
            XCTAssertEqual(ConnectionsReader.codexServerConfig(toml: toml, name: "x")?.server, .refused, toml)
        }
        // A command that isn't a string starts nothing Codex would run: no such server.
        XCTAssertNil(ConnectionsReader.codexServerConfig(toml: "[mcp_servers.x]\ncommand = [\"npx\"]\n", name: "x"))
        let fine = "[mcp_servers.x]\ncommand = \"npx\"\nenabled = true\ndisabled_tools = [\"a\"]\n[mcp_servers.y]\ncwd = \"/\"\n"
        XCTAssertEqual(ConnectionsReader.codexServerConfig(toml: fine, name: "x")?.server,
                       .launch(ProjectServerLaunch(command: "npx")), "another server's keys don't matter")
    }

    func testCodexTrustForms() {
        let path = "/Users/me/code/app"
        XCTAssertTrue(ToolApproval.codexTrusts(toml: "[projects.\"/Users/me/code/app\"]\ntrust_level = \"trusted\"",
                                               projectPath: path))
        XCTAssertTrue(ToolApproval.codexTrusts(toml: "[projects.'/Users/me/code/app']\ntrust_level = 'trusted' # yes",
                                               projectPath: path + "/"))
        XCTAssertTrue(ToolApproval.codexTrusts(toml: "projects.\"/Users/me/code/app\".trust_level = \"trusted\"",
                                               projectPath: path))
        XCTAssertTrue(ToolApproval.codexTrusts(toml: "[projects]\n\"/Users/me/code/app\" = { trust_level = \"trusted\" }",
                                               projectPath: path))
        XCTAssertFalse(ToolApproval.codexTrusts(toml: "[projects.\"/Users/me/code/other\"]\ntrust_level = \"trusted\"",
                                                projectPath: path))
        XCTAssertFalse(ToolApproval.codexTrusts(toml: "[projects.\"/Users/me/code/app\"]\ntrust_level = \"untrusted\"",
                                                projectPath: path))
        XCTAssertFalse(ToolApproval.codexTrusts(
            toml: "[projects.\"/Users/me/code/app\"]\n[other]\ntrust_level = \"trusted\"", projectPath: path))
    }

    func testShownCommandHidesWhatCouldBeASecret() {
        let shown = ToolApproval.shownCommand(
            command: "/usr/local/bin/npx",
            args: ["-y", "@supabase/mcp-server-supabase@latest", "--access-token", "sbp_SECRET1", "--read-only",
                   "API_KEY=abc", "a1b2c3d4e5f6g7h8i9j0k1l2", "--project-ref=xyz"],
            url: nil)
        let dots = ToolApproval.hidden
        XCTAssertEqual(shown, "/usr/local/bin/npx -y @supabase/mcp-server-supabase@latest --access-token \(dots) --read-only \(dots) \(dots) \(dots)")
        XCTAssertFalse(shown.contains("SECRET"))
        XCTAssertEqual(ToolApproval.shownCommand(command: nil, args: [], url: "https://mcp.linear.app/sse?key=s3cret"),
                       "https://mcp.linear.app")
        XCTAssertEqual(ToolApproval.shownCommand(command: nil, args: [], url: "ftp://x"), "a remote server")
    }

    func testOpenCodeAndCopilotServersAreApproved() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".copilot"),
                                                withIntermediateDirectories: true)
        try write(#"{"mcpServers": {"figma": {"command": "figma-mcp"}}}"#,
                  home.appendingPathComponent(".copilot/mcp-config.json"))
        let figma = servers["figma"]
        XCTAssertEqual(figma?.approved, true)
        XCTAssertNil(figma?.lister, "neither Claude Code nor Codex can list it")
    }
}
