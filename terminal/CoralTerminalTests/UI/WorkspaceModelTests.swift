import XCTest
@testable import CoralTerminal

/// A project with no groups, so a started agent has to sit loose.
private struct LooseSource: WorkspaceSource {
    func snapshot() -> WorkspaceSnapshot {
        let project = Project(id: "solo", name: "solo", path: "~/code/solo", color: RGB(hex: 0x8E8E93))
        let shell = TabItem(id: "sh", projectID: "solo", groupID: nil, title: "zsh", kind: .shell, agentName: "zsh",
                            model: nil, branch: "main", status: .idle, detail: "main", last: "", next: nil, lastSeen: "")
        return WorkspaceSnapshot(projects: [project], groups: [], tabs: [shell], asks: [:], inspectors: [:])
    }
}

@MainActor
final class WorkspaceModelTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    // MARK: startAgent

    func testTitleFromTask() {
        XCTAssertEqual(TabNames.title(fromTask: "fix the flaky search test in the api please"),
                       "Fix the flaky search test in")
        XCTAssertEqual(TabNames.title(fromTask: "  speed up   search!!! "), "Speed up search")
        XCTAssertEqual(TabNames.title(fromTask: "make it faster, now."), "Make it faster, now")
        XCTAssertEqual(TabNames.title(fromTask: "rewrite\nthe ranking step:"), "Rewrite the ranking step")
        XCTAssertEqual(TabNames.title(fromTask: "   "), "")
        XCTAssertEqual(TabNames.title(fromTask: "?!"), "")
    }

    func testSlug() {
        XCTAssertEqual(WorkspaceModel.slug("Search p95 under 200 ms"), "search-p95-under-200-ms")
        XCTAssertEqual(WorkspaceModel.slug("Fix the flaky auth test, again"), "fix-the-flaky-auth-test-again")
        XCTAssertEqual(WorkspaceModel.slug("¿Qué?"), "qu")
        XCTAssertEqual(WorkspaceModel.slug("!!!"), "task")
        XCTAssertLessThanOrEqual(WorkspaceModel.slug(String(repeating: "abcdefghij ", count: 10)).count, 40)
        XCTAssertFalse(WorkspaceModel.slug(String(repeating: "abcdefghi ", count: 10)).hasSuffix("-"))
    }

    func testStartAgentMakesAWorkingLooseTabAtTheTopAndSelectsIt() throws {
        let model = sample()
        XCTAssertEqual(model.selectedProjectID, "core-api")
        let before = model.tabs.count
        let id = try XCTUnwrap(model.startAgent(task: "cache hot queries for search", kind: .claudeCode, model: "Opus",
                                                newWorktree: true))
        XCTAssertEqual(model.tabs.count, before + 1)
        let tab = try XCTUnwrap(model.tabs.first { $0.id == id })
        XCTAssertEqual(tab.title, "Cache hot queries for search")
        XCTAssertEqual(tab.kind, .claudeCode)
        XCTAssertEqual(tab.agentName, "Claude 5")
        XCTAssertEqual(tab.model, "Opus")
        XCTAssertEqual(tab.branch, "wt/cache-hot-queries-for-search")
        XCTAssertEqual(tab.status, .working)
        XCTAssertEqual(tab.projectID, "core-api")
        // Not filed: loose, right under Overview, first in the list.
        XCTAssertNil(tab.groupID)
        XCTAssertEqual(model.looseTabs(in: "core-api").map(\.id), [id])
        XCTAssertEqual(model.visibleTabOrder().first, id)
        XCTAssertEqual(model.selectedTabID, id)
        XCTAssertEqual(model.toast?.text, "Started Claude 5 · not filed")
        XCTAssertEqual(model.toast?.action, "Move")
        XCTAssertEqual(model.toast?.key, "⌘M")
        XCTAssertEqual(model.toast?.tabID, id)
    }

    func testStartAgentWithoutWorktreeStaysOnMain() throws {
        let model = sample()
        let id = try XCTUnwrap(model.startAgent(task: "bump the sdk", kind: .codex, model: "GPT-5", newWorktree: false))
        let tab = try XCTUnwrap(model.tabs.first { $0.id == id })
        XCTAssertEqual(tab.branch, "main")
        XCTAssertEqual(tab.agentName, "Codex 5")
        XCTAssertEqual(tab.model, "GPT-5")
    }

    func testAgentNumbersTakeTheLowestFreeOne() throws {
        let model = sample()
        XCTAssertEqual(model.nextAgentName(.claudeCode), "Claude 5")
        XCTAssertEqual(model.nextAgentName(.codex), "Codex 5")
        model.closeTab("claude-2")
        XCTAssertEqual(model.nextAgentName(.claudeCode), "Claude 2")
        let id = try XCTUnwrap(model.startAgent(task: "one", kind: .claudeCode, model: "Opus", newWorktree: false))
        XCTAssertEqual(model.tabs.first { $0.id == id }?.agentName, "Claude 2")
        let next = try XCTUnwrap(model.startAgent(task: "two", kind: .claudeCode, model: "Opus", newWorktree: false))
        XCTAssertEqual(model.tabs.first { $0.id == next }?.agentName, "Claude 5")
    }

    func testStartAgentInAProjectWithoutGroupsSitsLoose() throws {
        let model = WorkspaceModel(source: LooseSource())
        let id = try XCTUnwrap(model.startAgent(task: "write the readme", kind: .claudeCode, model: "Sonnet",
                                                newWorktree: false))
        XCTAssertNil(model.tabs.first { $0.id == id }?.groupID)
        XCTAssertEqual(model.looseTabs(in: "solo").map(\.id), [id, "sh"], "newest first")
        XCTAssertEqual(model.agentNameOfSelected, "Claude 1")
        XCTAssertEqual(model.toast?.text, "Started Claude 1 · not filed")
    }

    func testStartAgentIgnoresAnEmptyTask() {
        let model = sample()
        let before = model.tabs.map(\.id)
        XCTAssertNil(model.startAgent(task: "  \n ", kind: .claudeCode, model: "Opus", newWorktree: true))
        XCTAssertEqual(model.tabs.map(\.id), before)
        XCTAssertEqual(model.selectedTabID, "claude-1")
    }

    func testLooseStartsLandNewestFirstUnderOverviewAndGroupStartsLastInTheGroup() throws {
        let model = sample()
        model.selectProject("data-pipeline")
        XCTAssertEqual(model.sidebarOrder("data-pipeline").map(\.id), ["pipeline-shell", "claude-4"])
        let first = try XCTUnwrap(model.startAgent(task: "one", kind: .claudeCode, model: "Opus", newWorktree: false,
                                                   group: nil))
        let second = try XCTUnwrap(model.startAgent(task: "two", kind: .codex, model: "GPT-5", newWorktree: false,
                                                    group: nil))
        XCTAssertEqual(model.looseTabs(in: "data-pipeline").map(\.id), [second, first, "pipeline-shell"])
        XCTAssertEqual(model.visibleTabOrder(), [second, first, "pipeline-shell", "claude-4"])
        XCTAssertEqual(model.toast?.text, "Started \(try XCTUnwrap(model.selectedTab).agentName) · not filed")

        // A group's start stays last in that group.
        let filed = try XCTUnwrap(model.startAgent(task: "three", kind: .claudeCode, model: nil, newWorktree: false,
                                                   group: "nightly"))
        XCTAssertEqual(model.tabs(inGroup: "nightly").map(\.id), ["claude-4", filed])
        XCTAssertTrue(try XCTUnwrap(model.toast?.text).hasSuffix("· filed under Nightly jobs"))

        // A loose Terminal says so too.
        let shell = try XCTUnwrap(model.openSampleTab(kind: .shell, modelName: nil, in: "data-pipeline", group: nil,
                                                      after: nil))
        XCTAssertEqual(model.looseTabs(in: "data-pipeline").first?.id, shell)
        XCTAssertEqual(model.toast?.text, "Opened Terminal · not filed")
        XCTAssertEqual(model.toast?.action, "Move")
    }

    func testStartAgentOpensAFoldedGroup() throws {
        let model = sample()
        model.toggleGroup("search-speed")
        XCTAssertTrue(model.isCollapsed("search-speed"))
        let id = try XCTUnwrap(model.startAgent(task: "x", kind: .codex, model: "GPT-5", newWorktree: false,
                                                group: "search-speed"))
        XCTAssertFalse(model.isCollapsed("search-speed"))
        XCTAssertTrue(model.visibleTabOrder().contains(id))
    }

    // MARK: Back and forward

    /// Opens each tab as a separate click would: each one settles before the next.
    private func visit(_ model: WorkspaceModel, _ ids: String...) {
        for id in ids {
            model.selectTab(id)
            model.settleVisit()
        }
    }

    func testBackAndForwardWalkTheTabsOpenedAcrossProjects() {
        let model = sample()
        let first = model.selectedTabID
        visit(model, "codex-1", "claude-3", "bench")
        XCTAssertFalse(model.canGoForward)
        XCTAssertTrue(model.goBack())
        XCTAssertEqual(model.selectedTabID, "claude-3")
        XCTAssertEqual(model.selectedProjectID, "web-app")
        XCTAssertTrue(model.goBack())
        XCTAssertEqual(model.selectedTabID, "codex-1")
        // The tab open at launch was never clicked, and is still the first place back.
        XCTAssertTrue(model.goBack())
        XCTAssertEqual(model.selectedTabID, first)
        XCTAssertFalse(model.canGoBack)
        XCTAssertFalse(model.goBack())
        XCTAssertTrue(model.goForward())
        XCTAssertTrue(model.goForward())
        XCTAssertTrue(model.goForward())
        XCTAssertEqual(model.selectedTabID, "bench")
        XCTAssertFalse(model.goForward())
    }

    func testATabOpenedAfterGoingBackDropsTheOnesAhead() {
        let model = sample()
        visit(model, "codex-1", "claude-3", "bench")
        model.goBack()
        model.goBack()
        visit(model, "web-dev")
        XCTAssertFalse(model.canGoForward)
        model.goBack()
        XCTAssertEqual(model.selectedTabID, "codex-1")
    }

    func testRecentlyVisitedListsEachTabOnceNewestFirstWithoutTheOpenOne() {
        let model = sample()
        let first = model.selectedTabID
        visit(model, "codex-1", "claude-3", "codex-1", "bench")
        XCTAssertEqual(model.recentlyVisited(limit: 10).map(\.id), ["codex-1", "claude-3"] + [first].compactMap { $0 })
        XCTAssertEqual(model.recentlyVisited(limit: 1).map(\.id), ["codex-1"])
        model.closeTab("claude-3")
        XCTAssertFalse(model.recentlyVisited(limit: 10).map(\.id).contains("claude-3"))
    }

    func testOneSwitchIsOneVisit() {
        let model = sample()
        visit(model, "codex-1")
        // Two switches in one turn: the tab in between is no visit.
        model.selectTab("claude-3")
        model.selectTab("claude-4")
        model.settleVisit()
        model.goBack()
        XCTAssertEqual(model.selectedTabID, "codex-1")
    }

    func testBackSkipsClosedTabs() {
        let model = sample()
        visit(model, "codex-1", "claude-4", "bench")
        model.closeTab("claude-4")
        XCTAssertTrue(model.goBack())
        XCTAssertEqual(model.selectedTabID, "codex-1")
        XCTAssertTrue(model.goForward())
        XCTAssertEqual(model.selectedTabID, "bench")
    }

    // MARK: Home reads

    func testStatusCountsLeaveOutZeroParts() {
        let model = sample()
        let core = model.statusCounts("core-api")
        XCTAssertEqual(core.map { $0.status }, [.needsYou, .working, .done])
        XCTAssertEqual(core.map { $0.count }, [1, 1, 3])
        let support = model.statusCounts("support-tools")
        XCTAssertTrue(support.isEmpty)
    }

    func testPickUpShowsUpToThreeBusyTabsMostUrgentFirst() {
        let model = sample()
        // Needs you, then working, then the most recently done (12m before 40m and 52m).
        XCTAssertEqual(model.pickUp(in: "core-api").map(\.id), ["claude-1", "codex-1", "codex-2"])
        XCTAssertEqual(WorkspaceModel.minutes("12m"), 12)
        XCTAssertEqual(WorkspaceModel.minutes("2h"), 120)
        XCTAssertEqual(WorkspaceModel.minutes("now"), 0)
        XCTAssertEqual(WorkspaceModel.minutes("soon"), .max)
        XCTAssertEqual(WorkspaceModel.minutes(nil), .max)
        XCTAssertTrue(model.pickUp(in: "support-tools").isEmpty)
    }

    func testRowTimeAndSubtitle() throws {
        let model = sample()
        let codex1 = try XCTUnwrap(model.tabs.first { $0.id == "codex-1" })
        XCTAssertEqual(codex1.subtitle, "Codex 1 · working")
        XCTAssertEqual(codex1.time, "9m")
        let bench = try XCTUnwrap(model.tabs.first { $0.id == "bench" })
        XCTAssertEqual(bench.subtitle, "Terminal · 2 panes")
        XCTAssertNil(bench.time)
        let claude1 = try XCTUnwrap(model.tabs.first { $0.id == "claude-1" })
        XCTAssertEqual(claude1.subtitle, "Claude 1 · needs you")
    }
}

private extension WorkspaceModel {
    var agentNameOfSelected: String? { selectedTab?.agentName }
}
