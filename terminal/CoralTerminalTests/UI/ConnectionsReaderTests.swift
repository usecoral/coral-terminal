import XCTest
@testable import CoralTerminal

/// Connections reader (T6.5): the config and CLI parsers, the grouping, and one end to end check on a temp HOME.
/// No test starts a real CLI, and none reads the real home folder.
@MainActor
final class ConnectionsReaderTests: XCTestCase {
    private typealias Reader = ConnectionsReader
    private var temp: URL!

    override func setUp() {
        super.setUp()
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("ConnectionsReaderTests-\(UUID())")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: temp)
        super.tearDown()
    }

    private func data(_ text: String) -> Data { Data(text.utf8) }

    /// Every shown field of a server: all but `matchText`.
    private func shown(_ s: Reader.MCPServer) -> [String] {
        [s.name, s.transport, s.foundIn, s.note ?? ""]
    }

    /// Every shown field of an item.
    private func shown(_ i: ConnectionItem) -> [String] {
        [i.id, i.name, i.source, i.can, i.short] + i.foundIn
    }

    private func server(_ name: String, agent: AgentKind = .claudeCode, only: Bool = false, readOnly: Bool = false,
                        oneProject: Bool = false, text: String? = nil) -> Reader.MCPServer {
        Reader.MCPServer(name: name, agent: agent, thisProjectOnly: only, transport: "npx",
                         matchText: text ?? name, readOnly: readOnly, oneProject: oneProject,
                         foundIn: "~/.claude.json", note: nil)
    }

    // MARK: Claude

    func testClaudeReadsGlobalAndProjectServersWithoutLeakingSecrets() {
        let json = """
        {"mcpServers": {"playwright": {"command": "npx", "args": ["@playwright/mcp@latest"]}},
         "projects": {"/p": {"mcpServers": {"supabase": {"command": "npx",
            "args": ["-y", "@supabase/mcp-server-supabase@latest", "--access-token", "sbp_SECRET1"],
            "env": {"SUPABASE_ACCESS_TOKEN": "sbp_SECRET2"}}}}}}
        """
        let servers = Reader.claudeServers(claudeJSON: data(json), mcpJSON: nil, projectPath: "/p", home: temp)
        XCTAssertEqual(servers.count, 2)
        let playwright = servers.first { $0.name == "playwright" }
        let supabase = servers.first { $0.name == "supabase" }
        XCTAssertEqual(playwright?.thisProjectOnly, false)
        XCTAssertEqual(supabase?.thisProjectOnly, true)
        XCTAssertEqual(supabase?.transport, "@supabase/mcp-server-supabase")
        for s in servers { XCTAssertFalse(shown(s).contains { $0.contains("sbp_SECRET") }) }
    }

    func testClaudeMcpJsonHonoursDisabledAndWaitingServers() {
        let claude = #"{"projects": {"/p": {"disabledMcpjsonServers": ["off"], "enabledMcpjsonServers": ["ok"]}}}"#
        let mcp = #"{"mcpServers": {"off": {"command": "a"}, "ok": {"command": "b"}, "new": {"command": "c"}}}"#
        let servers = Reader.claudeServers(claudeJSON: data(claude), mcpJSON: data(mcp), projectPath: "/p", home: temp)
        XCTAssertEqual(servers.map(\.name).sorted(), ["new", "ok"])
        XCTAssertNil(servers.first { $0.name == "ok" }?.note)
        XCTAssertEqual(servers.first { $0.name == "new" }?.note, "Waits for your OK in Claude Code")
    }

    func testClaudeEnableAllProjectServersRemovesTheNote() {
        let claude = #"{"projects": {"/p": {"enableAllProjectMcpServers": true}}}"#
        let mcp = #"{"mcpServers": {"new": {"command": "c"}}}"#
        let servers = Reader.claudeServers(claudeJSON: data(claude), mcpJSON: data(mcp), projectPath: "/p", home: temp)
        XCTAssertEqual(servers.count, 1)
        XCTAssertNil(servers[0].note)
    }

    func testClaudeProjectKeyWithTrailingSlashStillMatches() {
        let claude = #"{"projects": {"/p/": {"mcpServers": {"s": {"command": "c"}}}}}"#
        let servers = Reader.claudeServers(claudeJSON: data(claude), mcpJSON: nil, projectPath: "/p", home: temp)
        XCTAssertEqual(servers.map(\.name), ["s"])
        XCTAssertEqual(servers.first?.thisProjectOnly, true)
    }

    func testUrlServerShowsOnlyTheHostAndKeepsReadOnly() {
        let json = #"{"mcpServers": {"remote": {"url": "https://mcp.example.com/sse?api_key=abc&read_only=true"}}}"#
        let servers = Reader.claudeServers(claudeJSON: data(json), mcpJSON: nil, projectPath: "/p", home: temp)
        XCTAssertEqual(servers.first?.transport, "mcp.example.com")
        XCTAssertEqual(servers.first?.readOnly, true)
        XCTAssertFalse(servers.flatMap(shown).contains { $0.contains("abc") })
    }

    // MARK: Codex

    func testCodexTomlReadsEnabledServersAndNeverShowsEnvValues() {
        let toml = """
        [mcp_servers.linear]
        url = "https://mcp.linear.app/mcp"

        [mcp_servers."my.tool"]
        command = "npx"
        args = [
          "-y",
          # a comment line
          "my-tool-mcp",
        ]

        [mcp_servers.linear.env]
        API_KEY = "sk-abc"

        [mcp_servers.off]
        command = "x"
        enabled = false

        [profiles.x]
        model = "gpt"
        """
        let servers = Reader.codexServers(toml: toml, foundIn: "~/.codex/config.toml", thisProjectOnly: false)
        XCTAssertEqual(servers.map(\.name), ["linear", "my.tool"])
        XCTAssertTrue(servers.allSatisfy { $0.agent == .codex })
        XCTAssertFalse(servers.flatMap(shown).contains { $0.contains("sk-abc") })
        XCTAssertEqual(servers.last?.transport, "my-tool-mcp")
    }

    func testCodexInlineTablesAndDottedKeysAreRead() {
        let toml = """
        mcp_servers.dotted.command = "npx"
        mcp_servers.dotted.args = ["-y", "@acme/dotted-mcp"]
        mcp_servers.inroot = { url = "https://mcp.root.dev/sse?token=rootSECRET" }

        [mcp_servers]
        supabase = { command = "npx", args = ["-y", "@supabase/mcp-server-supabase"], env = { SUPABASE_ACCESS_TOKEN = "sbp_inlineSECRET" } }
        off = { command = "x", enabled = false }
        linear.url = "https://mcp.linear.app/sse"

        [profiles.work]
        model = "o3"
        """
        let servers = Reader.codexServers(toml: toml, foundIn: "~/.codex/config.toml", thisProjectOnly: false)
        XCTAssertEqual(servers.map(\.name), ["dotted", "inroot", "supabase", "linear"])
        XCTAssertEqual(servers.first { $0.name == "supabase" }?.transport, "@supabase/mcp-server-supabase")
        XCTAssertEqual(servers.first { $0.name == "inroot" }?.transport, "mcp.root.dev")
        XCTAssertEqual(servers.first { $0.name == "dotted" }?.transport, "@acme/dotted-mcp")
        for s in servers {
            XCTAssertFalse(shown(s).contains { $0.contains("SECRET") })
        }
    }

    func testClaudeSettingsFilesHoldTheProjectServerAnswer() {
        let mcp = #"{"mcpServers": {"off": {"command": "a"}, "new": {"command": "c"}}}"#
        let local = #"{"enableAllProjectMcpServers": true, "disabledMcpjsonServers": ["off"]}"#
        let servers = Reader.claudeServers(claudeJSON: nil, mcpJSON: data(mcp), settings: [data(local)],
                                           projectPath: "/p", home: temp)
        XCTAssertEqual(servers.map(\.name), ["new"])
        XCTAssertNil(servers[0].note)
    }

    func testCodexGarbageGivesNoServers() {
        XCTAssertEqual(Reader.codexServers(toml: "]]] = = [[\n\u{0}\u{1}garbage", foundIn: "x", thisProjectOnly: false).count, 0)
    }

    // MARK: OpenCode and Copilot

    func testOpenCodeAllowsCommentsAndTrailingCommasAndSkipsDisabled() {
        let jsonc = """
        {
          // servers
          "mcp": {
            "ctx": {"type": "local", "command": ["npx", "context7-mcp"],},
            "gone": {"type": "remote", "url": "https://x.dev", "enabled": false},
          },
        }
        """
        let servers = Reader.openCodeServers(json: data(jsonc), foundIn: "~/o.jsonc", thisProjectOnly: false)
        XCTAssertEqual(servers.map(\.name), ["ctx"])
        XCTAssertEqual(servers.first?.agent, .openCode)
    }

    func testCopilotServersBelongToCopilot() {
        let json = #"{"mcpServers": {"gh": {"command": "gh-mcp"}}}"#
        let servers = Reader.copilotServers(json: data(json), foundIn: "~/.copilot/mcp-config.json")
        XCTAssertEqual(servers.map(\.name), ["gh"])
        XCTAssertEqual(servers.first?.agent, .copilot)
    }

    // MARK: tools

    func testSameToolInTwoAgentsBecomesOneItemSortedBeforeUnflagged() {
        let servers = [server("linear", agent: .codex),
                       server("supabase", agent: .claudeCode), server("supabase", agent: .codex)]
        let items = Reader.tools(servers)
        XCTAssertEqual(items.map(\.name), ["supabase", "linear"])
        XCTAssertEqual(items[0].agents, [.claudeCode, .codex])
        XCTAssertEqual(items[0].source, "Claude Code and Codex · all projects")
        XCTAssertEqual(items[0].flag, .fullAccount)
        XCTAssertNil(items[1].flag)
    }

    func testReadOnlySupabaseIsUnflagged() {
        let items = Reader.tools([server("supabase", readOnly: true), server("supabase", agent: .codex, readOnly: true)])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].can, "Reads your Supabase projects")
        XCTAssertNil(items[0].flag)
    }

    func testUnknownToolSaysCoralCannotListIt() {
        XCTAssertEqual(Reader.tools([server("mystery")]).first?.can, "Tools Coral can't list yet")
    }

    // MARK: Logins

    private let ghOutput = """
    github.com
      ✓ Logged in to github.com account maya-d (keyring)
      - Token: gho_************
      - Token scopes: 'gist', 'read:org', 'repo', 'workflow'
    """

    func testGhLoginReadsUserAndScopes() {
        let item = Reader.ghLogin(CLIResult(out: "", err: ghOutput, status: 0))
        XCTAssertEqual(item?.source, "gh · signed in as maya-d")
        XCTAssertEqual(item?.can, "Read and write code, run workflows, gists")
        XCTAssertNil(item?.flag)
        XCTAssertFalse(item.map(shown)?.contains { $0.contains("gho_") } ?? true)
    }

    func testGhLoginWithoutScopesLineIsFullAccount() {
        let out = "github.com\n  ✓ Logged in to github.com account maya-d (keyring)\n  - Token: gho_************"
        let item = Reader.ghLogin(CLIResult(out: out, err: "", status: 0))
        XCTAssertEqual(item?.flag, .fullAccount)
        XCTAssertEqual(item?.can, "Everything your GitHub account can do")
    }

    func testGhLoginWithDeleteRepoScopeIsFullAccount() {
        let out = ghOutput.replacingOccurrences(of: "'workflow'", with: "'delete_repo'")
        XCTAssertEqual(Reader.ghLogin(CLIResult(out: out, err: "", status: 0))?.flag, .fullAccount)
    }

    func testGhLoginWhenSignedOutIsNil() {
        let result = CLIResult(out: "", err: "You are not logged into any GitHub hosts. To log in, run: gh auth login",
                               status: 1)
        XCTAssertNil(Reader.ghLogin(result))
    }

    func testGhLoginWithABadUsernameDropsTheName() {
        let out = "github.com\n  ✓ Logged in to github.com account maya$d (keyring)"
        XCTAssertEqual(Reader.ghLogin(CLIResult(out: "", err: out, status: 0))?.source, "gh · signed in")
    }

    func testSupabaseLoginCountsProjects() {
        let item = Reader.supabaseLogin(CLIResult(out: "[{},{},{}]", err: "", status: 0))
        XCTAssertEqual(item?.can, "Every project in your account (3)")
    }

    func testSupabaseLoginFailsQuietly() {
        XCTAssertNil(Reader.supabaseLogin(CLIResult(out: "[{}]", err: "", status: 1)))
        XCTAssertNil(Reader.supabaseLogin(CLIResult(out: "not json", err: "", status: 0)))
    }

    func testVercelLoginNamesTheUserOnlyWhenWhoamiIsClean() {
        XCTAssertEqual(Reader.vercelLogin(signedIn: true, whoami: CLIResult(out: "maya\n", err: "", status: 0))?.source,
                       "vercel · signed in as maya")
        XCTAssertEqual(Reader.vercelLogin(signedIn: true, whoami: CLIResult(out: "error: <html>", err: "", status: 0))?.source,
                       "vercel · signed in")
        // After `vercel logout` auth.json stays but whoami fails: no login.
        XCTAssertNil(Reader.vercelLogin(signedIn: true, whoami: CLIResult(out: "", err: "Error: not logged in", status: 1)))
        // No vercel binary to ask: the auth file alone still counts.
        XCTAssertEqual(Reader.vercelLogin(signedIn: true, whoami: nil)?.source, "vercel · signed in")
        XCTAssertNil(Reader.vercelLogin(signedIn: false, whoami: nil))
    }

    // MARK: Secrets

    func testExportedSecretNamesSkipCommentsAndPlainNames() {
        let text = """
        export STRIPE_SECRET_KEY=sk_live_X
        # export OLD_TOKEN=1
        export PATH=/x
        set -gx OPENAI_API_KEY abc
        export SSH_AUTH_SOCK=/tmp/s
        export DATABASE_URL=postgres://u:p@h/db
        """
        XCTAssertEqual(Reader.exportedSecretNames(in: text), ["STRIPE_SECRET_KEY", "OPENAI_API_KEY", "DATABASE_URL"])
    }

    func testNamesTheUserMarkedAsSecretsAreSecrets() {
        let text = "export MY_THING=1\nexport EDITOR=vim\n"
        XCTAssertEqual(Reader.exportedSecretNames(in: text), [])
        XCTAssertEqual(Reader.exportedSecretNames(in: text, marked: ["MY_THING"]), ["MY_THING"])

        // C1 reads them from the names file the terminal settings keep.
        let home = temp.appendingPathComponent("home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: home.appendingPathComponent(".zshrc"))
        let names = SecretNames(file: temp.appendingPathComponent("support/secret-names.json"))
        XCTAssertEqual(Reader(home: home).shellSecrets().map(\.name), [], "a temp home reads no names file")
        XCTAssertNoThrow(try names.record("MY_THING"))
        XCTAssertEqual(Reader(home: home, secretNames: names).shellSecrets().map(\.name), ["MY_THING"])
        XCTAssertNil(Reader(home: home).secretNames)
    }

    func testIsSecretName() {
        let table: [(String, Bool)] = [
            ("STRIPE_SECRET_KEY", true), ("GH_TOKEN", true), ("SSH_AUTH_SOCK", false), ("PATH", false),
            ("KEYCHAIN_PATH", false), ("OPENAI_API_KEY", true), ("DATABASE_URL", true), ("GITHUB_CLIENT_ID", false),
            ("SLACK_WEBHOOK", true), ("SENTRY_DSN", true), ("SESSION_COOKIE", true), ("JWT_PRIVATE", true),
            ("SIGNING_SALT", true), ("NEXTAUTH_SECRET", true), ("OPENAI", true), ("ANTHROPIC", true), ("GEMINI", true),
            ("GROQ", true), ("MISTRAL", true), ("COHERE", true), ("HF", true), ("OPENAI_BASE_URL", false),
            ("OPENAI_MODEL", false), ("PRIVATE_KEY_PATH", false), ("HF_HOME", false),
        ]
        for (name, expected) in table {
            XCTAssertEqual(Reader.isSecretName(name), expected, name)
        }
    }

    func testSameSecretInTwoFilesIsOneItem() {
        let items = Reader.secrets([("STRIPE_SECRET_KEY", "~/.zshrc"), ("STRIPE_SECRET_KEY", "~/.zshenv")])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].foundIn, ["~/.zshrc", "~/.zshenv"])
        XCTAssertEqual(items[0].source, "set in your terminal settings")
        XCTAssertEqual(items[0].flag, .secret)
        XCTAssertTrue(items[0].agents.contains(.shell))
    }

    // MARK: End to end

    func testCheckOnATempHomeReturnsLoginsThenToolsThenSecrets() async throws {
        let fm = FileManager.default
        let home = temp.appendingPathComponent("home")
        let bin = temp.appendingPathComponent("bin")
        for dir in [home, home.appendingPathComponent(".codex"), home.appendingPathComponent(".aws"), bin] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try #"{"mcpServers": {"playwright": {"command": "npx", "args": ["@playwright/mcp@latest"]}}}"#
            .write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try "[mcp_servers.linear]\nurl = \"https://mcp.linear.app/mcp\"\n"
            .write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try "export STRIPE_SECRET_KEY=sk_live_X\n"
            .write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: home.appendingPathComponent(".aws/credentials").path, contents: Data())
        let gh = bin.appendingPathComponent("gh")
        try "#!/bin/sh\n".write(to: gh, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)

        let out = "github.com\n  ✓ Logged in to github.com account maya-d (keyring)"
        let reader = Reader(home: home, run: { _, _, _ in CLIResult(out: "", err: out, status: 0) }, binDirs: [bin])
        let items = await reader.check(projectPath: temp.appendingPathComponent("proj").path)

        XCTAssertEqual(items.map(\.kind), [.login, .login, .tool, .tool, .secret])
        XCTAssertEqual(items.map(\.name), ["GitHub", "AWS", "linear", "playwright", "STRIPE_SECRET_KEY"])
        let paths = items.filter { $0.id != "login:gh" }.flatMap(\.foundIn).filter { $0.contains(".") && !$0.hasPrefix("Runs") }
        XCTAssertFalse(paths.isEmpty)
        for path in paths { XCTAssertTrue(path.hasPrefix("~/"), path) }
    }
}
