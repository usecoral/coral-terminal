import XCTest
@testable import CoralTerminal

/// The permissions page's logic (I2, Figma C2): columns, row order and fold, cell states, the legend, and which
/// state a tool's list is in.
@MainActor
final class PermissionsPageModelTests: XCTestCase {
    private typealias Model = PermissionsPageModel

    private func tab(_ id: String, _ kind: AgentKind, name: String, title: String = "Task") -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: title, kind: kind, agentName: name,
                model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "")
    }

    private var tabs: [TabItem] {
        [tab("c1", .claudeCode, name: "Claude 1", title: "Search p95"),
         tab("x1", .codex, name: "Codex 1", title: "Latency badge"),
         tab("bench", .shell, name: "Terminal", title: "bench --watch"),
         tab("o1", .openCode, name: "OpenCode 1"),
         tab("x4", .codex, name: "Codex 4", title: "Update SDK")]
    }

    private func tool(_ name: String = "supabase", agents: Set<AgentKind> = [.claudeCode, .codex],
                      flag: ConnectionItem.Flag? = nil) -> ConnectionItem {
        ConnectionItem(id: "tool:\(name)", kind: .tool, name: name, source: "", can: "", short: "", flag: flag,
                       agents: agents, foundIn: [])
    }

    private var vercel: ConnectionItem {
        ConnectionItem(id: "login:vercel", kind: .login, name: "Vercel", source: "vercel · team core", can: "",
                       short: "", flag: .production, agents: ConnectionItem.everyAgent.union([.shell]), foundIn: [])
    }

    // MARK: Columns

    func testColumnsAreTheTabsWhoseKindCanUseTheToolInSidebarOrderThenNewAgents() {
        let columns = Model.columns(item: tool(), tabs: tabs)
        XCTAssertEqual(columns.map(\.id), ["c1", "x1", "x4", Model.newAgentsID])
        XCTAssertEqual(columns.map(\.name), ["Claude", "Codex", "Codex", "New agents"])
        XCTAssertEqual(columns.first?.subtitle, "Search p95")
        XCTAssertEqual(columns.last?.subtitle, "the default")
        XCTAssertEqual(columns.last?.column, .newAgents)
        XCTAssertEqual(columns.first?.column, .agent("c1"))
    }

    func testShellsAreColumnsOnlyForLogins() {
        let login = Model.columns(item: vercel, tabs: tabs)
        XCTAssertEqual(login.map(\.id), ["c1", "x1", "bench", "o1", "x4", Model.newAgentsID])
        let bench = login[2]
        XCTAssertEqual(bench.name, "bench")
        XCTAssertEqual(bench.subtitle, "Terminal")
        XCTAssertTrue(bench.isShell)
        XCTAssertFalse(Model.mainEnabled(bench))
        XCTAssertTrue(Model.mainEnabled(login[0]))

        // A tool every agent and the shell could reach still has no shell column.
        let everyone = tool(agents: ConnectionItem.everyAgent.union([.shell]))
        XCTAssertFalse(Model.columns(item: everyone, tabs: tabs).contains(where: \.isShell))
    }

    func testNewAgentsIsTheOnlyColumnWithNoTabThatCanUseIt() {
        let columns = Model.columns(item: tool(agents: [.copilot]), tabs: tabs)
        XCTAssertEqual(columns.map(\.id), [Model.newAgentsID])
    }

    func testMainTargetIsTheToolOrTheLoginsCommand() {
        XCTAssertEqual(Model.mainTarget(tool()), .tool("supabase"))
        XCTAssertEqual(Model.mainTarget(vercel), .cli("vercel"))
        XCTAssertEqual(Model.strength(vercel, column: Model.columns(item: vercel, tabs: tabs)[0]), .partial)
        XCTAssertEqual(Model.strength(vercel, column: Model.columns(item: vercel, tabs: tabs)[2]), PermissionStrength.none)
        XCTAssertNil(Model.strength(vercel, column: Model.columns(item: vercel, tabs: tabs).last!))
    }

    // MARK: Rows

    func testActionsNotMarkedReadOnlyComeFirstProductionFirstOfAll() {
        let list = ToolList(server: "s", actions: [
            ToolAction(name: "a_read", readOnly: true), ToolAction(name: "b_write", readOnly: false),
            ToolAction(name: "c_unknown", readOnly: nil), ToolAction(name: "d_read", readOnly: true),
            ToolAction(name: "e_sql", readOnly: false),
        ], source: .claudeSession, date: Date())
        let rows = Model.rows(list.actions, labels: [ActionLabel(names: ["e_sql"], title: "Run any SQL", production: true)])
        XCTAssertEqual(rows.map(\.id), ["e_sql", "b_write", "c_unknown", "a_read", "d_read"])
        XCTAssertEqual(rows.first?.title, "Run any SQL")
        XCTAssertNil(rows[1].title, "a real action shows its own name")
        XCTAssertEqual(rows.map(\.readOnly), [false, false, false, true, true])
    }

    func testLabelsCanShowSeveralActionsAsOneRow() {
        let actions = ["list_migrations", "list_tables", "get_logs"].map { ToolAction(name: $0, readOnly: true) }
        let rows = Model.rows(actions, labels: [
            ActionLabel(names: ["get_logs"], title: "Read logs"),
            ActionLabel(names: ["list_tables", "list_migrations", "missing"], title: "List tables and migrations"),
        ])
        XCTAssertEqual(rows.map(\.names), [["get_logs"], ["list_tables", "list_migrations"]])
        XCTAssertTrue(rows[1].readOnly)
    }

    func testMoreThanSixReadOnlyRowsFoldToThree() {
        let seven = (0..<7).map { ToolAction(name: "read_\($0)", readOnly: true) }
            + [ToolAction(name: "write", readOnly: false)]
        let rows = Model.rows(seven)
        let closed = Model.fold(rows, open: false)
        XCTAssertEqual(closed.shown.map(\.id), ["write", "read_0", "read_1", "read_2"])
        XCTAssertEqual(closed.folded.count, 4)
        XCTAssertEqual(Model.fold(rows, open: true).folded, [])
        XCTAssertEqual(Model.fold(rows, open: true).shown.count, 8)

        let six = Model.rows((0..<6).map { ToolAction(name: "read_\($0)", readOnly: true) })
        XCTAssertEqual(Model.fold(six, open: false).folded, [], "six read-only rows all show")
    }

    func testTheSampleMatchesFigmaC2() {
        let list = SamplePermissions.lists(now: Date())["supabase"]!
        let rows = Model.rows(list.actions, labels: SamplePermissions.labels["supabase"]!)
        XCTAssertEqual(rows.count, 29)
        let fold = Model.fold(rows, open: false)
        XCTAssertEqual(fold.shown.compactMap(\.title), [
            "Run any SQL", "Change the database", "Deploy an edge function", "Create a branch database",
            "Read logs", "List tables and migrations",
        ])
        XCTAssertEqual(fold.folded.count, 23)
        XCTAssertEqual(Model.subtitle(tool(), rowCount: rows.count),
                       "Connected tool (MCP) · Claude Code and Codex · 29 actions")
    }

    // MARK: Cells

    func testToolOffLocksTheColumnsActionsAndKeepsTheirChecks() {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        store.set(.action(server: "supabase", name: "execute_sql"), on: false, column: .agent("c1"), project: "/p",
                  kind: .claudeCode)
        var rules = store.rules(.agent("c1"), project: "/p")
        XCTAssertTrue(Model.actionsEnabled(RuleSources.merge(person: rules, managed: .none), server: "supabase"))
        XCTAssertEqual(Model.checkState(rules, server: "supabase", names: ["execute_sql"]), .off)

        store.set(.tool("supabase"), on: false, column: .agent("c1"), project: "/p", kind: .claudeCode)
        rules = store.rules(.agent("c1"), project: "/p")
        XCTAssertFalse(Model.actionsEnabled(RuleSources.merge(person: rules, managed: .none), server: "supabase"))
        XCTAssertEqual(Model.checkState(rules, server: "supabase", names: ["execute_sql"]), .off)
        XCTAssertEqual(Model.checkState(rules, server: "supabase", names: ["get_logs"]), .on)
        // Only that column is locked.
        XCTAssertTrue(Model.actionsEnabled(store.effectiveRules(.newAgents, project: "/p"), server: "supabase"))

        store.set(.tool("supabase"), on: true, column: .agent("c1"), project: "/p", kind: .claudeCode)
        rules = store.rules(.agent("c1"), project: "/p")
        XCTAssertTrue(Model.actionsEnabled(RuleSources.merge(person: rules, managed: .none), server: "supabase"))
        XCTAssertEqual(Model.checkState(rules, server: "supabase", names: ["execute_sql"]), .off)
        XCTAssertEqual(Model.checkState(rules, server: "supabase", names: ["get_logs"]), .on)
    }

    func testARowOfSeveralActionsIsMixedWhenSomeAreChecked() {
        var rules = PermissionRules()
        rules.setAction(server: "s", action: "a", on: false)
        XCTAssertEqual(Model.checkState(rules, server: "s", names: ["a", "b"]), .mixed)
        rules.setAction(server: "s", action: "b", on: false)
        XCTAssertEqual(Model.checkState(rules, server: "s", names: ["a", "b"]), .off)
    }

    func testSampleSeedMatchesFigmaSwitches() {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        SamplePermissions.seed(store, project: "/p", tabs: tabs)
        let claude1 = store.rules(.agent("c1"), project: "/p")
        XCTAssertTrue(claude1.isActionAllowed(server: "supabase", action: "execute_sql"))
        XCTAssertFalse(claude1.isActionAllowed(server: "supabase", action: "apply_migration"))
        XCTAssertFalse(store.rules(.agent("x4"), project: "/p").isActionAllowed(server: "supabase", action: "execute_sql"))
        XCTAssertTrue(store.rules(.agent("x4"), project: "/p").isToolOn("supabase"))
        let new = store.rules(.newAgents, project: "/p")
        XCTAssertFalse(new.isToolOn("supabase"))
        XCTAssertFalse(new.isCLIOn("vercel"))
        XCTAssertEqual(Model.checkState(new, server: "supabase", names: ["get_logs"]), .on)
        XCTAssertEqual(store.kind(ofAgent: "bench"), .shell)
    }

    func testSampleTabsReadAsStartedWithTheGuard() {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        SamplePermissions.seed(store, project: "/p", tabs: tabs, servers: ["supabase", "linear", "playwright"])
        let sql = PermissionTarget.action(server: "supabase", name: "execute_sql")
        for id in ["c1", "x1", "o1", "x4"] {
            XCTAssertTrue(store.isGuarded(agent: id, project: "/p"), id)
            for target in [PermissionTarget.tool("supabase"), sql, .action(server: "supabase", name: "create_branch")] {
                XCTAssertEqual(store.enforcement(target, agent: id, project: "/p"), .live(.strong), id)
            }
        }
        XCTAssertFalse(store.isGuarded(agent: "bench", project: "/p"))
        // The one sample "next start" cell comes from the sample itself.
        XCTAssertTrue(SamplePermissions.waitsForNextStart(.action(server: "supabase", name: "create_branch"), agent: "codex-4"))
        XCTAssertEqual(SamplePermissions.approvals["linear"]?.project?.launch?.shownCommand, "npx -y @linear/mcp-server")
    }

    // MARK: Legend

    func testLegendGroupsNamesByStrengthAndSkipsNewAgents() {
        let toolLines = Model.legend(tool(), columns: Model.columns(item: tool(), tabs: tabs), waiting: [])
        XCTAssertEqual(toolLines, [LegendLine(tag: .strength(.strong),
                                              text: "Claude and Codex refuse an unchecked action, right away.")])

        let loginTabs = [tab("c1", .claudeCode, name: "Claude 1"), tab("bench", .shell, name: "Terminal", title: "bench --watch"),
                         tab("x4", .codex, name: "Codex 4", title: "Update SDK")]
        let loginLines = Model.legend(vercel, columns: Model.columns(item: vercel, tabs: loginTabs), waiting: [])
        XCTAssertEqual(loginLines, [
            LegendLine(tag: .strength(.partial),
                       text: "Claude and Codex: Coral stops the vercel command. An agent could still run it another way or read the login file."),
            LegendLine(tag: .strength(PermissionStrength.none),
                       text: "bench: Coral can't stop a plain terminal. Full isolation comes later, with Guard."),
        ])
    }

    func testLegendNamesThatShareAWordReadAsOne() {
        XCTAssertEqual(Model.names(["Codex 1", "Codex 2", "Codex 4"]), "Codex 1, 2 and 4")
        XCTAssertEqual(Model.names(["Claude 1", "Claude 2", "Codex 4"]), "Claude 1, Claude 2 and Codex 4")
        XCTAssertEqual(Model.names(["Codex 4", "Codex 1"]), "Codex 1 and 4")
        XCTAssertEqual(Model.names(["Claude 1"]), "Claude 1")
        XCTAssertEqual(Model.names(["bench", "dev"]), "bench and dev")
    }

    func testLegendAddsNextStartForWaitingColumns() {
        let columns = Model.columns(item: tool(), tabs: tabs)
        let lines = Model.legend(tool(), columns: columns, waiting: ["x4", Model.newAgentsID])
        XCTAssertEqual(lines.last, LegendLine(tag: .nextStart, text: "Update SDK: it started with this off, so turning it back on applies when Coral starts it again."))

        let outside = Model.legend(tool(), columns: columns, waiting: ["c1", "x4"], unguarded: ["c1"])
        XCTAssertEqual(Array(outside.dropFirst()), [
            LegendLine(tag: .nextStart, text: "Claude: started outside Coral or without its guard, so this applies when Coral starts it again."),
            LegendLine(tag: .nextStart, text: "Update SDK: it started with this off, so turning it back on applies when Coral starts it again."),
        ])
    }

    func testLegendSaysNoneWhereNothingHoldsASwitch() {
        let columns = Model.columns(item: tool(), tabs: tabs)
        let lines = Model.legend(tool(), columns: columns, waiting: [], unenforced: ["x1", "x4"])
        XCTAssertEqual(lines, [
            LegendLine(tag: .strength(.strong), text: "Claude refuses an unchecked action, right away."),
            LegendLine(tag: .strength(PermissionStrength.none), text: "Latency badge and Update SDK: Coral can't stop this one for this agent."),
        ])
        XCTAssertEqual(Model.legend(tool(), columns: columns, waiting: []).count, 1, "only when present")
    }

    // MARK: Navigation

    private func makeUI() throws -> WorkspaceUI {
        let suite = "PermissionsPageModelTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testCanReachClearsTheAgentFilterAndAProjectSwitchClosesTheDetail() throws {
        let ui = try makeUI()
        ui.showConnections(agent: "x4")
        ui.showConnectionDetail("tool:supabase")
        XCTAssertEqual(ui.connectionsAgent, "x4", "a C1 row keeps the filter")
        XCTAssertEqual(ui.connectionsDetail, "tool:supabase")

        ui.showConnectionDetail("login:vercel", clearAgent: true)
        XCTAssertNil(ui.connectionsAgent, "Can reach shows all agents under it")
        XCTAssertEqual(ui.connectionsDetail, "login:vercel")

        ui.projectChanged()
        XCTAssertNil(ui.connectionsDetail)
        XCTAssertTrue(ui.connectionsShown, "the new project's Connections page shows")
    }

    // MARK: List state

    func testApprovalDecidesBetweenAskAndNotListed() {
        XCTAssertEqual(Model.status(list: nil, approved: true, askDismissed: false, phase: .idle), .notListed)
        XCTAssertEqual(Model.status(list: nil, approved: false, askDismissed: false, phase: .idle), .ask)
        XCTAssertEqual(Model.status(list: nil, approved: false, askDismissed: true, phase: .idle), .notListed)
        XCTAssertEqual(Model.status(list: nil, approved: false, askDismissed: false, phase: .running), .refreshing)
        XCTAssertEqual(Model.status(list: nil, approved: true, askDismissed: false, phase: .failed), .failed)

        let listed = ToolList(server: "s", actions: [ToolAction(name: "a", readOnly: nil)], source: .claudeSession,
                              date: Date())
        // A saved list wins over the ask: nothing needs starting.
        XCTAssertEqual(Model.status(list: listed, approved: false, askDismissed: false, phase: .idle), .listed)
        let login = ToolList(server: "s", actions: [ToolAction(name: "authenticate", readOnly: nil)],
                             source: .claudeSession, date: Date())
        XCTAssertEqual(Model.status(list: login, approved: true, askDismissed: false, phase: .idle), .needsLogin)
    }

    func testWords() {
        let now = Date()
        let saved = ToolList(server: "s", actions: [], source: .claudeSession, date: now.addingTimeInterval(-7300))
        XCTAssertEqual(Model.listedLine(saved, agentName: "Claude 1", now: now),
                       "Listed from Claude 1's last session, 2 h ago")
        let refreshed = ToolList(server: "s", actions: [], source: .codexRefresh, date: now)
        XCTAssertEqual(Model.listedLine(refreshed, agentName: nil, now: now), "Listed by Codex just now")
        XCTAssertEqual(Model.relative(now.addingTimeInterval(-300), now: now), "5 min ago")
        XCTAssertEqual(Model.relative(now.addingTimeInterval(-90_000), now: now), "yesterday")
        XCTAssertEqual(Model.subtitle(tool(agents: [.codex]), rowCount: nil),
                       "Connected tool (MCP) · Codex · actions not listed yet")
        XCTAssertEqual(Model.subtitle(vercel, rowCount: nil), "Login on this Mac · vercel · team core")
        XCTAssertTrue(Model.showsProduction(tool(flag: .production), rows: []))
        XCTAssertFalse(Model.showsProduction(tool(), rows: []))
    }
}
