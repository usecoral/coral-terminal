import CoralKit
import XCTest
@testable import CoralTerminal

/// A workspace built from plain pieces, so each test says only what it needs.
private struct FakeSource: WorkspaceSource {
    var projects: [Project]
    var tabs: [TabItem] = []
    var asks: [String: AskRequest] = [:]
    var inspectors: [String: TabInspector] = [:]
    var sessionHits: [SessionHit] = []

    func snapshot() -> WorkspaceSnapshot {
        WorkspaceSnapshot(projects: projects, groups: [], tabs: tabs, asks: asks, inspectors: inspectors,
                          sessionHits: sessionHits)
    }
}

private func project(_ id: String, pinned: Bool = false) -> Project {
    Project(id: id, name: id, path: "~/code/\(id)", color: RGB(hex: 0x8E8E93), pinned: pinned)
}

private func tab(_ id: String, in project: String, _ title: String, status: AgentStatus = .idle,
                 kind: CoralTerminal.AgentKind = .claudeCode, name: String = "Claude 1", branch: String = "main") -> TabItem {
    TabItem(id: id, projectID: project, groupID: nil, title: title, kind: kind, agentName: name, model: nil,
            branch: branch, status: status, detail: "", last: "", next: nil, lastSeen: "")
}

private func inspector(running: [TabInspector.Row]) -> TabInspector {
    TabInspector(thisTurn: [], changes: [], contextUsed: 0, handOffAt: 0.8, running: running)
}

@MainActor
final class SidebarScopeTests: XCTestCase {
    /// The project you're in leads the list, the rest by last use; ⌃1 to ⌃9 never move.
    func testProjectsListLeadsWithTheCurrentAndKeepsEachKey() {
        let model = WorkspaceModel(source: FakeSource(projects: ["a", "b", "c", "d"].map { project($0) }))
        model.selectProject("c")
        model.selectProject("b")
        model.selectProject("d")
        XCTAssertEqual(model.projectsByRecent.map(\.project.id), ["d", "b", "c", "a"])
        XCTAssertEqual(model.projectsByRecent.map(\.index), [3, 1, 2, 0], "each keeps its own ⌃ key")
        model.selectProject(at: 0)
        XCTAssertEqual(model.selectedProjectID, "a", "⌃1 is still a")
        XCTAssertEqual(model.projectsByRecent.map(\.project.id), ["a", "d", "b", "c"])
    }

    func testPinnedProjectsListFirstAndKeepSourceOrder() {
        let model = WorkspaceModel(source: FakeSource(projects: [
            project("a"), project("b", pinned: true), project("c"), project("d", pinned: true),
        ]))
        XCTAssertEqual(model.projects.map(\.id), ["b", "d", "a", "c"])
        XCTAssertEqual(model.selectedProjectID, "b")
        model.selectProject(at: 2)
        XCTAssertEqual(model.selectedProjectID, "a")
        model.reload(from: FakeSource(projects: [project("x"), project("y", pinned: true)]))
        XCTAssertEqual(model.projects.map(\.id), ["y", "x"])
    }

    func testNeedsYouItemsStartWithTheSelectedProject() {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        model.selectProject("web-app")
        let items = model.needsYouItems()
        XCTAssertEqual(items.map(\.tab.id), ["claude-3", "claude-1"])
        XCTAssertEqual(items.map(\.project.id), ["web-app", "core-api"])
    }

    func testNeedsYouLineUsesTheAskSummaryElseTheTitle() {
        let ask = AskRequest(id: "q", agent: AskAgent(kind: .claudeCode, name: "Claude 1"),
                             content: .command(QueueItem.Permission(title: "Bash", detail: "rm -rf src/", reason: "")))
        let model = WorkspaceModel(source: FakeSource(
            projects: [project("p")],
            tabs: [tab("a", in: "p", "With ask", status: .needsYou), tab("b", in: "p", "No ask", status: .needsYou),
                   tab("c", in: "p", "Fine", status: .done)],
            asks: ["a": ask]))
        let items = model.needsYouItems()
        XCTAssertEqual(items.map(\.line), ["Run rm -rf src/", "No ask"])
        model.reload(from: FakeSource(projects: [project("p")], tabs: [tab("c", in: "p", "Fine")]))
        XCTAssertEqual(model.needsYouItems().count, 0)
    }

    func testServerGroups() {
        let model = WorkspaceModel(source: FakeSource(
            projects: [project("one"), project("two"), project("three")],
            tabs: [tab("t1", in: "one", "A", name: "Claude 1"), tab("t2", in: "two", "B", name: "zsh"),
                   tab("t3", in: "three", "C")],
            inspectors: [
                "t1": inspector(running: [.init(label: ":3000", value: "api")]),
                "t2": inspector(running: [.init(label: ":5173", value: "vite"), .init(label: "watcher", value: "tsc")]),
                "t3": inspector(running: [.init(label: "watcher", value: "tsc")]),
            ]))
        model.selectProject("two")
        let groups = model.serverGroups()
        XCTAssertEqual(groups.map(\.project.id), ["two", "one"])
        XCTAssertEqual(groups[0].servers, [ServerItem(id: "t2:5173", port: ":5173", label: "vite", tabID: "t2", owner: "zsh")])
        XCTAssertEqual(model.serverCount, 2)
        model.selectProject("three")
        XCTAssertEqual(model.serverGroups().map(\.project.id), ["one", "two"])
    }

    func testEmptySearchListsTheOpenProjectsFirstTabs() {
        let tabs = (1...7).map { tab("t\($0)", in: "p", "Tab \($0)") } + [tab("o", in: "q", "Other")]
        let model = WorkspaceModel(source: FakeSource(projects: [project("p"), project("q")], tabs: tabs))
        for query in ["", "   "] {
            let results = model.search(query)
            XCTAssertEqual(results.tabsHere.map(\.id), ["t1", "t2", "t3", "t4", "t5"])
            XCTAssertTrue(results.tabsElsewhere.isEmpty && results.projects.isEmpty && results.sessions.isEmpty)
        }
    }

    func testRankingPrefixThenWordStartThenBaseOrder() {
        let model = WorkspaceModel(source: FakeSource(projects: [project("p")], tabs: [
            tab("a", in: "p", "Fix p95"), tab("b", in: "p", "p95 budget"), tab("c", in: "p", "Speed up p95"),
            tab("d", in: "p", "Other", branch: "wt/p95-branch"),
        ]))
        XCTAssertEqual(model.search("p95").tabsHere.map(\.id), ["b", "a", "c", "d"])
    }

    func testHereVersusElsewhereAndTheCap() {
        let model = WorkspaceModel(source: FakeSource(projects: [project("p"), project("q")], tabs: [
            tab("a", in: "p", "Cache one"), tab("b", in: "q", "Cache two"), tab("c", in: "p", "Cache three"),
            tab("d", in: "q", "Cache four"),
        ]))
        let results = model.search("cache")
        XCTAssertEqual(results.tabsHere.map(\.id), ["a", "c"])
        XCTAssertEqual(results.tabsElsewhere.map(\.id), ["b", "d"])
        let capped = model.search("cache", limit: 1)
        XCTAssertEqual(capped.tabsHere.map(\.id), ["a"])
        XCTAssertEqual(capped.tabsElsewhere.map(\.id), ["b"])
        XCTAssertEqual(results.order, [.tab("a"), .tab("c"), .tab("b"), .tab("d")])
    }

    func testProjectsAndSessionsMatchIgnoringCase() {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        let results = model.search("P95")
        XCTAssertEqual(results.sessions.map(\.id), ["hit-1", "hit-2"])
        XCTAssertFalse(results.tabsHere.isEmpty)
        let byName = model.search("core")
        XCTAssertEqual(byName.projects.map(\.id), ["core-api"])
        XCTAssertTrue(model.search("zzzz").isEmpty)
    }

    func testBusySample() {
        let model = WorkspaceModel(source: SampleWorkspace(busy: true))
        XCTAssertEqual(model.projects.count, 14)
        XCTAssertEqual(model.projects.prefix(3).map(\.pinned), [true, true, true])
        XCTAssertEqual(model.projects.map(\.id).prefix(4), ["core-api", "web-app", "data-pipeline", "support-tools"])
        XCTAssertEqual(model.groups(in: "core-api").count, 6)
        let api = model.tabs(in: "core-api")
        XCTAssertEqual(api.count, 22)
        XCTAssertEqual(api.count { $0.status == .needsYou }, 3)
        XCTAssertEqual(api.count { $0.status == .working }, 5)
        XCTAssertGreaterThanOrEqual(model.needsYouItems().count, 5)
        XCTAssertEqual(Set(model.tabs.map(\.id)).count, model.tabs.count)
        XCTAssertGreaterThanOrEqual(model.serverGroups().count, 2)
        XCTAssertEqual(model.sessionHits.count, 5)
    }

    func testRegularSampleHasServersInTwoProjects() {
        let model = WorkspaceModel(source: SampleWorkspace(busy: false))
        XCTAssertEqual(model.serverGroups().map(\.project.id), ["core-api", "web-app"])
    }

    func testAskSummary() {
        let long = String(repeating: "x", count: 80)
        let command = AskContent.command(QueueItem.Permission(title: "Bash", detail: long, reason: ""))
        XCTAssertEqual(command.summary, "Run " + String(repeating: "x", count: 60) + "…")
        for fixture in AskFixtures.all {
            let summary = fixture.request.content.summary
            XCTAssertFalse(summary.contains("—") || summary.contains("–"), summary)
            XCTAssertFalse(summary.hasSuffix("."), summary)
        }
        XCTAssertEqual(AskFixtures.a2.request.content.summary, "Edit README.md")
        XCTAssertEqual(AskFixtures.a3.request.content.summary, "Open supabase.com")
    }
}
