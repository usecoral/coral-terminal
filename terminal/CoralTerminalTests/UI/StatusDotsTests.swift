import SwiftUI
import XCTest
@testable import CoralTerminal

/// Many agents in one group: the header's dots turn into a count per state, so the line always fits the sidebar.
/// One dot per tab made it wider than the column, and every row's start went out of sight.
@MainActor
final class StatusDotsTests: XCTestCase {
    private func tabs(_ statuses: [AgentStatus]) -> [TabItem] {
        statuses.enumerated().map { i, status in
            TabItem(id: "t\(i)", projectID: "p", groupID: "g", title: "Critic \(i)", kind: .claudeCode,
                    agentName: "Claude \(i)", branch: "main", status: status, detail: "", last: "", lastSeen: "")
        }
    }

    /// How wide `view` draws when it is offered `room`.
    private func width(_ view: some View, in room: CGFloat) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: room, height: 60)).width
    }

    func testAFewTabsKeepADotEach() {
        XCTAssertNil(StatusDots.tallies([.working, .done, .idle, .idle, .idle, .idle, .idle, .idle]))
        XCTAssertNil(StatusDots.tallies(Array(repeating: .working, count: StatusDots.most)))
    }

    func testManyTabsCountPerStateWhatNeedsYouFirst() {
        let statuses = Array(repeating: AgentStatus.done, count: 40) + Array(repeating: .working, count: 30)
            + [.idle, .needsYou]
        XCTAssertEqual(StatusDots.tallies(statuses), [.init(status: .needsYou, count: 1),
                                                      .init(status: .working, count: 30),
                                                      .init(status: .done, count: 40)])
    }

    func testAHeaderOfManyBusyAgentsFitsTheSidebar() {
        let many = tabs((0..<300).map { [.needsYou, .working, .done][$0 % 3] })
        let header = GroupHeaderLabel(dot: .red, tabs: many, collapsed: false) { Text("UX").lineLimit(1) }
        let hovered = Sidebar.width - 28 - 56  // its padding, and the + button on hover
        XCTAssertLessThanOrEqual(width(header, in: hovered), hovered)
        let column = Sidebar.width - 8
        XCTAssertLessThanOrEqual(width(PutAwayFoldHeader(tabs: many, open: false) {}, in: column), column)
    }

    /// The whole sidebar with 60 busy agents in one group: a row's mark still starts inside the column.
    func testTheSidebarKeepsItsRowsInSightWithManyAgents() throws {
        struct Many: WorkspaceSource {
            let tabs: [TabItem]
            func snapshot() -> WorkspaceSnapshot {
                WorkspaceSnapshot(projects: [Project(id: "p", name: "coral", path: "~/coral", color: RGB(hex: 0xFF7A66))],
                                  groups: [TabGroup(id: "g", projectID: "p", name: "UX critics", tint: .blue)],
                                  tabs: tabs, asks: [:], inspectors: [:])
            }
        }
        struct Host: View {
            let actions: CoralActions, ui: WorkspaceUI, starter: TabStarter
            @Namespace private var marks
            var body: some View {
                Sidebar(actions: actions, ui: ui, menus: TabMenus(actions: actions, ui: ui),
                        starter: starter, marks: marks)
                    .background(Theme.chrome)
            }
        }
        let model = WorkspaceModel(source: Many(tabs: tabs((0..<60).map { [.working, .working, .done, .needsYou][$0 % 4] })))
        let suite = "StatusDotsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        // Nothing starts here: no agents, no git.
        let seams = TabStarter.Seams(
            home: home, catalog: AgentCatalog(readers: .init(find: { [] }, models: { _ in [:] })),
            permissions: PermissionsStore(fileURL: home.appendingPathComponent("permissions.json"), guard: nil),
            servers: { _, _ in [] }, codexTrust: { _ in nil },
            createWorktree: { repo, _ in Worktree(repo: repo, path: repo, branch: "") },
            repoTop: { _ in nil }, currentBranch: { _ in nil }, uncommitted: { _ in nil }, removeWorktree: { _ in false },
            lastStarts: LastStarts(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        let starter = TabStarter(actions: model.actions, surfaces: SurfaceStore(), seams: seams)
        let hosting = NSHostingView(rootView: Host(actions: model.actions, ui: ui, starter: starter))
        hosting.frame = CGRect(x: 0, y: 0, width: Sidebar.width, height: 700)
        let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        if let path = ProcessInfo.processInfo.environment["STATUS_DOTS_SHOT"] {
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        let row = try XCTUnwrap(ui.rowFrames["t0"])
        XCTAssertGreaterThanOrEqual(row.minX, 0)
        XCTAssertLessThanOrEqual(row.maxX, Sidebar.width)
    }
}
