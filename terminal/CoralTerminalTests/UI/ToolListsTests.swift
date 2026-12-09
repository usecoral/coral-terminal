import XCTest
@testable import CoralTerminal

/// Tool list reader (I2): saved lists from Claude Code transcripts and Copilot's cache, and the refresh parsers fed
/// with fixture replies. No test starts an agent or an MCP server, and none reads the real home folder.
final class ToolListsTests: XCTestCase {
    private var home: URL!
    private let project = "/Users/someone/work/my.app"

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ToolListsTests-\(UUID())")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    // MARK: Fixtures

    private func delta(added: [String] = [], removed: [String] = []) -> String {
        let attachment: [String: Any] = ["type": "deferred_tools_delta", "addedNames": added, "removedNames": removed,
                                         "addedLines": ["secret looking text that must not be kept"]]
        let record: [String: Any] = ["type": "attachment", "cwd": project, "attachment": attachment]
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func transcript(_ name: String, _ lines: [String], age: TimeInterval) -> URL {
        let folder = home.appendingPathComponent(".claude/projects").appendingPathComponent(ToolLists.encodedProjectPath(project))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".jsonl")
        try! Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func names(_ list: ToolList?) -> [String] { list?.actions.map(\.name) ?? [] }

    private func object(_ text: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(text.utf8))) as! [String: Any]
    }

    // MARK: Claude Code transcripts

    func testEncodedProjectPathMatchesClaudeFolders() {
        XCTAssertEqual(ToolLists.encodedProjectPath("/Users/a/coral"), "-Users-a-coral")
        XCTAssertEqual(ToolLists.encodedProjectPath("/private/tmp/claude-501/-Users-a/x_y.z"),
                       "-private-tmp-claude-501--Users-a-x-y-z")
    }

    func testRemovedToolIsGone() {
        transcript("a", [delta(added: ["mcp__supa__execute_sql", "mcp__supa__get_logs", "Read"]),
                         #"{"type":"user","message":"hello"}"#,
                         delta(removed: ["mcp__supa__get_logs"])], age: 10)
        let lists = ToolLists(home: home).saved(projectPath: project, servers: ["supa"])
        XCTAssertEqual(names(lists["supa"]), ["execute_sql"])
        XCTAssertEqual(lists["supa"]?.source, .claudeSession)
        XCTAssertEqual(lists["supa"]?.needsLogin, false)
        XCTAssertEqual(lists["supa"]?.actions.first?.readOnly, nil)
    }

    func testNewerTranscriptWinsPerServer() {
        let old = transcript("old", [delta(added: ["mcp__supa__old_tool", "mcp__figma__get_screenshot"])], age: 500)
        let new = transcript("new", [delta(added: ["mcp__supa__new_tool", "mcp__supa__list_tables"])], age: 5)
        let lists = ToolLists(home: home).saved(projectPath: project, servers: ["supa", "figma"])
        XCTAssertEqual(names(lists["supa"]), ["list_tables", "new_tool"])
        XCTAssertEqual(names(lists["figma"]), ["get_screenshot"])
        let date = { (url: URL) in try! url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate! }
        XCTAssertEqual(lists["supa"]?.date, date(new))
        XCTAssertEqual(lists["figma"]?.date, date(old))
    }

    func testOnlyTheNewestFiveTranscriptsAreRead() {
        transcript("ancient", [delta(added: ["mcp__gone__x"])], age: 1000)
        for i in 0..<5 { transcript("t\(i)", [delta(added: ["mcp__supa__a\(i)"])], age: Double(10 + i)) }
        let lists = ToolLists(home: home).saved(projectPath: project, servers: ["supa", "gone"])
        XCTAssertNil(lists["gone"])
        XCTAssertEqual(names(lists["supa"]), ["a0"])
    }

    func testLoginOnlyServerNeedsLogin() {
        transcript("a", [delta(added: ["mcp__stripe__authenticate", "mcp__stripe__complete_authentication"])], age: 1)
        let list = ToolLists(home: home).saved(projectPath: project, servers: ["stripe"])["stripe"]
        XCTAssertEqual(list?.needsLogin, true)
        XCTAssertEqual(list?.actions, [])
    }

    func testNormalizedNameMapsBackToConfigName() {
        transcript("a", [delta(added: ["mcp__claude_ai_Figma__get_screenshot", "mcp__claude_ai_Figma__get_metadata",
                                       "mcp__other__x"])], age: 1)
        let lists = ToolLists(home: home).saved(projectPath: project, servers: ["claude.ai Figma"])
        XCTAssertEqual(Array(lists.keys), ["claude.ai Figma"])
        XCTAssertEqual(lists["claude.ai Figma"]?.server, "claude.ai Figma")
        XCTAssertEqual(names(lists["claude.ai Figma"]), ["get_metadata", "get_screenshot"])
    }

    func testOneNormalizerCountsUTF16Units() {
        XCTAssertEqual(ToolLists.normalized("a\u{1F642}b"), "a__b")
        XCTAssertEqual(ToolLists.normalized("claude.ai Figma"), GuardNames.normalized("claude.ai Figma"))
        XCTAssertEqual(ToolLists.normalized("\u{E9}"), "_")
    }

    func testLongestKnownServerWinsTheSplit() {
        let split = ToolLists.splitToolName("mcp__plugin_figma_figma__get_code", knownServers: ["plugin", "plugin_figma_figma"])
        XCTAssertEqual(split?.server, "plugin_figma_figma")
        XCTAssertEqual(split?.tool, "get_code")
        XCTAssertNil(ToolLists.splitToolName("mcp__unknown__x", knownServers: ["supa"]))
        XCTAssertEqual(ToolLists.splitToolName("mcp__a__b__c", knownServers: [])?.tool, "b__c")
    }

    func testHugeLineIsSkipped() {
        let huge = #"{"attachment":{"type":"deferred_tools_delta","addedNames":["mcp__supa__huge"]},"pad":""#
            + String(repeating: "x", count: ToolLists.maxLine + 10) + #""}"#
        transcript("a", [delta(added: ["mcp__supa__before"]), huge, delta(added: ["mcp__supa__after"])], age: 1)
        XCTAssertEqual(names(ToolLists(home: home).saved(projectPath: project, servers: ["supa"])["supa"]),
                       ["after", "before"])
    }

    func testLastLineWithoutNewlineIsRead() throws {
        let url = transcript("a", [], age: 1)
        try Data(delta(added: ["mcp__supa__x"]).utf8).write(to: url)
        XCTAssertEqual(names(ToolLists(home: home).saved(projectPath: project, servers: ["supa"])["supa"]), ["x"])
    }

    // MARK: Copilot cache

    private func copilotFile(_ name: String, server: String, tools: [String], age: TimeInterval) {
        let folder = home.appendingPathComponent("Library/Caches/copilot/mcp-tools")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root: [String: Any] = [
            "schemaVersion": 3, "serverName": server, "updatedAt": "2026-10-26T13:46:58.605478Z",
            "tools": tools.map { ["name": $0, "description": "d", "inputSchema": ["type": "object", "properties": [:]],
                                  "annotations": ["readOnlyHint": $0.hasPrefix("list")]] },
        ]
        let url = folder.appendingPathComponent(name + ".json")
        try! JSONSerialization.data(withJSONObject: root).write(to: url)
        try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    func testCopilotCacheNewestFileWins() {
        copilotFile("38f3fbead9", server: "supa", tools: ["execute_sql", "list_tables", "get_logs"], age: 5)
        copilotFile("6993df1f15", server: "supa", tools: ["old"], age: 100)
        copilotFile("aaaaaaaaaa", server: "elsewhere", tools: ["x"], age: 1)
        let lists = ToolLists(home: home).saved(projectPath: project, servers: ["supa"])
        XCTAssertEqual(Array(lists.keys), ["supa"])
        XCTAssertEqual(lists["supa"]?.source, .copilotCache)
        XCTAssertEqual(lists["supa"]?.actions, [ToolAction(name: "execute_sql", readOnly: false),
                                               ToolAction(name: "get_logs", readOnly: false),
                                               ToolAction(name: "list_tables", readOnly: true)])
    }

    func testNewestSourceWinsAcrossClaudeAndCopilot() {
        transcript("a", [delta(added: ["mcp__supa__from_claude"])], age: 50)
        copilotFile("h1", server: "supa", tools: ["from_copilot"], age: 5)
        XCTAssertEqual(names(ToolLists(home: home).saved(projectPath: project, servers: ["supa"])["supa"]), ["from_copilot"])
    }

    // MARK: Claude refresh

    private let claudeStatus = #"""
    {"type":"control_response","response":{"subtype":"success","request_id":"coral-tools-status-1","response":{"mcpServers":[
     {"name":"supa","status":"connected","scope":"user","config":{"type":"http","url":"https://x.example","headers":{"Authorization":"Bearer FAKE-HEADER-SECRET"}},
      "tools":[{"name":"execute_sql","annotations":{}},{"name":"list_tables","annotations":{"readOnly":true}}]},
     {"name":"claude.ai Figma","status":"needs-auth","config":{"env":{"TOKEN":"FAKE-ENV-SECRET"}}},
     {"name":"broken","status":"failed","tools":[]},
     {"name":"slow","status":"pending"}]}}}
    """#.replacingOccurrences(of: "\n", with: "")

    func testClaudeReplyDropsConfig() throws {
        let response = try XCTUnwrap(ToolListRefresh.claudeResponse(Data(claudeStatus.utf8)))
        XCTAssertEqual(response.id, "coral-tools-status-1")
        let body = try XCTUnwrap(response.body)
        XCTAssertFalse(String(describing: body).contains("FAKE"))
        let reply = ToolListRefresh.claudeLists(body, date: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(reply.pending)
        XCTAssertEqual(Set(reply.lists.keys), ["supa", "claude.ai Figma"])
        XCTAssertEqual(reply.lists["supa"]?.actions, [ToolAction(name: "execute_sql", readOnly: nil),
                                                     ToolAction(name: "list_tables", readOnly: true)])
        XCTAssertEqual(reply.lists["claude.ai Figma"]?.needsLogin, true)
        XCTAssertEqual(reply.lists["supa"]?.source, .claudeRefresh)
        XCTAssertFalse(String(describing: reply.lists).contains("FAKE"))
        XCTAssertFalse(String(describing: reply.lists).contains("x.example"))
    }

    func testClaudeTalkAsksAgainWhileServersConnect() throws {
        var talk = ClaudeTalk(date: Date(timeIntervalSince1970: 1))
        let start = Date()
        XCTAssertTrue(String(decoding: talk.opening()[0], as: UTF8.self).contains(#""subtype":"initialize""#))
        let initReply = #"{"type":"control_response","response":{"subtype":"success","request_id":"coral-tools-init","response":{}}}"#
        let ask = talk.hear(Data(initReply.utf8), now: start)
        XCTAssertTrue(String(decoding: ask[0], as: UTF8.self).contains(#""request_id":"coral-tools-status-1""#))
        XCTAssertEqual(talk.hear(Data(claudeStatus.utf8), now: start), [])
        XCTAssertFalse(talk.done)
        XCTAssertEqual(talk.due(now: start), [])
        let again = talk.due(now: start.addingTimeInterval(1))
        XCTAssertTrue(String(decoding: again[0], as: UTF8.self).contains(#""request_id":"coral-tools-status-2""#))
        let final = #"{"type":"control_response","response":{"subtype":"success","request_id":"coral-tools-status-2","response":{"mcpServers":[{"name":"slow","status":"connected","tools":[{"name":"a"}]}]}}}"#
        _ = talk.hear(Data(final.utf8), now: start)
        XCTAssertTrue(talk.done)
        XCTAssertEqual(talk.result?.keys.sorted(), ["slow"])
    }

    func testClaudeArgumentsKeepRepoSettingsOut() throws {
        let file = home.appendingPathComponent("tmp/mcp-1.json")
        let args = ToolListRefresh.claudeArguments(mcpConfig: file)
        let sources = try XCTUnwrap(args.firstIndex(of: "--setting-sources"))
        XCTAssertEqual(args[sources + 1], "user")
        XCTAssertTrue(args.contains(#"{"disableAllHooks":true}"#))
        XCTAssertFalse(args.contains("--strict-mcp-config"))
        let config = try XCTUnwrap(args.firstIndex(of: "--mcp-config"))
        XCTAssertEqual(args[config + 1], file.path)
        XCTAssertFalse(ToolListRefresh.claudeArguments(mcpConfig: nil).contains("--mcp-config"))
    }

    func testClaudeConfigBuildsTheAddedServerFromItsLaunch() throws {
        let launch = ProjectServerLaunch(command: "./tools/npx", args: ["-y", "x"], env: ["K": "secret"])
        let data = try XCTUnwrap(ToolListRefresh.claudeMCPConfig(approved: ["proj": Data(#"{"command":"/bin/x"}"#.utf8)],
                                                                  added: (name: "linear", launch: launch)))
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       #"{"mcpServers":{"linear":{"args":["-y","x"],"command":".\/tools\/npx","env":{"K":"secret"}},"proj":{"command":"\/bin\/x"}}}"#)
        XCTAssertNil(ToolListRefresh.claudeMCPConfig(approved: [:], added: nil))
    }

    /// A stand-in `claude` copies the config file it was given, then hangs until the timeout.
    func testClaudeConfigFileIsPrivateAndGoneAfterTheRunEvenOnATimeout() async throws {
        let folder = home.appendingPathComponent("support/tmp")
        let seen = home.appendingPathComponent("seen")
        let fake = home.appendingPathComponent("claude")
        let script = """
            #!/bin/sh
            while [ "$#" -gt 0 ]; do
              if [ "$1" = --mcp-config ]; then cp "$2" '\(seen.path)'; stat -f %Lp "$2" > '\(seen.path).mode'; fi
              shift
            done
            sleep 30
            """
        try Data(script.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let launch = ProjectServerLaunch(command: "npx", env: ["LINEAR_KEY": "lin_SECRET"])
        let result = await ToolListRefresh.claude(projectPath: home.path, approvedProjectServers: [:],
                                                  added: (name: "linear", launch: launch), claude: fake,
                                                  folder: folder, timeout: 1)
        XCTAssertEqual(result, [:])
        let copied = try String(contentsOf: seen, encoding: .utf8)
        XCTAssertTrue(copied.contains("lin_SECRET"), "the secret rides in the file")
        XCTAssertEqual(try String(contentsOf: seen.appendingPathExtension("mode"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), "600")
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testApprovedServersComeOnlyFromUserFiles() throws {
        let repo = home.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"yes":{"command":"a"},"no":{"command":"b"},"repoSaysYes":{"command":"c"}}}"#.utf8)
            .write(to: repo.appendingPathComponent(".mcp.json"))
        try Data(#"{"enabledMcpjsonServers":["repoSaysYes"],"enableAllProjectMcpServers":true}"#.utf8)
            .write(to: repo.appendingPathComponent(".claude/settings.local.json"))
        let claudeJSON = #"{"projects":{"\#(repo.path)":{"enabledMcpjsonServers":["yes"],"mcpServers":{"mine":{"url":"https://m.example"}}}}}"#
        try Data(claudeJSON.utf8).write(to: home.appendingPathComponent(".claude.json"))
        let servers = ToolListRefresh.claudeApprovedServers(home: home, projectPath: repo.path)
        XCTAssertEqual(servers.keys.sorted(), ["mine", "yes"])
        XCTAssertEqual(servers["yes"], Data(#"{"command":"a"}"#.utf8))
    }

    // MARK: Codex refresh

    private let codexReply = #"""
    {"id":1,"result":{"nextCursor":null,"data":[
     {"name":"broken","authStatus":"unsupported","runtimeStatus":null,"tools":{},"toolsError":"failed to start: boom"},
     {"name":"supa","authStatus":"bearerToken","toolsError":null,"tools":{
       "list_tables":{"name":"list_tables","inputSchema":{},"annotations":{"readOnlyHint":true}},
       "execute_sql":{"name":"execute_sql","inputSchema":{},"annotations":{"readOnlyHint":false}},
       "get_logs":{"name":"get_logs","inputSchema":{}}}},
     {"name":"linear","authStatus":"notLoggedIn","toolsError":"needs login","tools":{}}]}}
    """#.replacingOccurrences(of: "\n", with: "")

    func testCodexToolsErrorGivesNoList() throws {
        let page = try XCTUnwrap(ToolListRefresh.codexPage(object(codexReply), date: Date(timeIntervalSince1970: 2)))
        XCTAssertNil(page.nextCursor)
        XCTAssertNil(page.lists["broken"])
        XCTAssertEqual(page.lists["supa"]?.actions, [ToolAction(name: "execute_sql", readOnly: false),
                                                    ToolAction(name: "get_logs", readOnly: nil),
                                                    ToolAction(name: "list_tables", readOnly: true)])
        XCTAssertEqual(page.lists["supa"]?.source, .codexRefresh)
        XCTAssertEqual(page.lists["linear"]?.needsLogin, true)
        XCTAssertNil(ToolListRefresh.codexPage(object(#"{"id":1,"error":{"message":"x"}}"#), date: Date()))
    }

    func testCodexArgumentsAddOneServerWithItsEnvOnlyByName() {
        XCTAssertEqual(ToolListRefresh.codexArguments(adding: nil), ToolListRefresh.codexArguments)
        let command = ToolListRefresh.CodexServer(
            name: "my.tool",
            launch: ProjectServerLaunch(command: #"/bin/my "mcp""#, args: ["-y", #"C:\dir"#, "two\nlines"],
                                        env: ["TOKEN": #"a"b\c"#, "MY_KEY": "v"]))
        let arguments = ToolListRefresh.codexArguments(adding: command)
        XCTAssertEqual(arguments, [
            "-c", "notify=[]", "-c", "check_for_update_on_startup=false",
            "-c", #"mcp_servers={"my.tool"={command="/bin/my \"mcp\"",args=["-y","C:\\dir","two\nlines"],env_vars=["MY_KEY","TOKEN"]}}"#,
            "app-server",
        ])
        XCTAssertFalse(arguments.joined().contains(#"a"b"#), "no env value in the arguments")
        let environment = ToolListRefresh.codexEnvironment(["PATH": "/usr/bin", "HOME": "/h"], adding: command)
        XCTAssertEqual(environment, ["PATH": "/usr/bin", "HOME": "/h", "TOKEN": #"a"b\c"#, "MY_KEY": "v"])
        XCTAssertEqual(ToolListRefresh.codexEnvironment(["PATH": "/usr/bin"], adding: nil), ["PATH": "/usr/bin"])

        let url = ToolListRefresh.CodexServer(name: "linear",
                                              launch: ProjectServerLaunch(url: #"https://mcp.linear.app/mcp?a="b""#))
        XCTAssertEqual(ToolListRefresh.codexArguments(adding: url).suffix(3),
                       ["-c", #"mcp_servers={linear={url="https://mcp.linear.app/mcp?a=\"b\""}}"#, "app-server"])
        let bare = ToolListRefresh.CodexServer(name: "x_1-y", launch: ProjectServerLaunch(command: "x"))
        XCTAssertEqual(ToolListRefresh.codexArguments(adding: bare)[5], #"mcp_servers={x_1-y={command="x",args=[]}}"#)
    }

    func testCodexEnvKeepsOutWhatWouldChangeCodexItself() {
        for key in ["PATH", "HOME", "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "NODE_OPTIONS", "CODEX_HOME", "OPENAI_BASE_URL",
                    "https_proxy", "SSL_CERT_FILE", "RUST_LOG"] {
            XCTAssertFalse(ToolListRefresh.codexPassesEnv(key), key)
        }
        for key in ["LINEAR_API_KEY", "SUPABASE_ACCESS_TOKEN", "DEBUG"] {
            XCTAssertTrue(ToolListRefresh.codexPassesEnv(key), key)
        }
    }

    func testCodexTalkFollowsPages() {
        var talk = CodexTalk(serverName: "supa", date: Date())
        XCTAssertTrue(String(decoding: talk.opening()[0], as: UTF8.self).contains(#""method":"initialize""#))
        XCTAssertEqual(talk.hear(Data(#"{"method":"configWarning","params":{}}"#.utf8), now: Date()), [])
        let sent = talk.hear(Data(#"{"id":0,"result":{}}"#.utf8), now: Date()).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent[0].contains(#""method":"initialized""#))
        XCTAssertTrue(sent[1].contains(#""serverName":"supa""#) && sent[1].contains(#""detail":"toolsAndAuthOnly""#))
        let first = #"{"id":1,"result":{"nextCursor":"c2","data":[{"name":"a","authStatus":"unsupported","toolsError":null,"tools":{"x":{}}}]}}"#
        let next = talk.hear(Data(first.utf8), now: Date()).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertTrue(next[0].contains(#""cursor":"c2""#) && next[0].contains(#""id":2"#))
        _ = talk.hear(Data(#"{"id":2,"result":{"nextCursor":null,"data":[{"name":"b","tools":{"y":{}}}]}}"#.utf8), now: Date())
        XCTAssertTrue(talk.done)
        XCTAssertEqual(talk.result?.keys.sorted(), ["a", "b"])
        XCTAssertEqual(names(talk.result?["a"]), ["x"])
    }

    func testCodexVersionsCompare() {
        let alpha = ToolListRefresh.codexVersion("codex-cli 0.162.0-alpha.17.2\n")!
        let older = ToolListRefresh.codexVersion("codex-cli 0.137.0-alpha.4")!
        let release = ToolListRefresh.codexVersion("codex-cli 0.162.0")!
        XCTAssertTrue(ToolListRefresh.isNewer(alpha, than: older))
        XCTAssertTrue(ToolListRefresh.isNewer(release, than: alpha))
        XCTAssertFalse(ToolListRefresh.isNewer(older, than: alpha))
        XCTAssertNil(ToolListRefresh.codexVersion("garbage"))
    }

    // MARK: Runner (a shell script stands in for the agent)

    func testRunnerTalksJSONLines() async {
        let script = #"read l; echo '{"id":0,"result":{}}'; read l; read l; echo '{"id":1,"result":{"nextCursor":null,"data":[{"name":"s","authStatus":"unsupported","toolsError":null,"tools":{"t":{}}}]}}'; sleep 30"#
        let started = Date()
        let result = await LineRunner.run(CodexTalk(serverName: nil, date: Date()), executable: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", script], directory: home, environment: ["PATH": "/usr/bin:/bin"],
                                          timeout: 10)
        XCTAssertEqual(names(result?["s"]), ["t"])
        // lint: allow duration-assert: wide bound, half the 10 s timeout it must not use
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testRunnerTimeoutEndsTheWholeGroup() async throws {
        let mark = home.appendingPathComponent("mark")
        let script = "(sleep 2; touch '\(mark.path)') & sleep 30"
        let result = await LineRunner.run(CodexTalk(serverName: nil, date: Date()), executable: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", script], directory: home, environment: ["PATH": "/usr/bin:/bin"],
                                          timeout: 0.3)
        XCTAssertNil(result)
        // lint: allow sleep-then-assert: proves the timed-out group left no write, which only waiting can show
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
    }
}
