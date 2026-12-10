import XCTest
@testable import CoralTerminal

/// Plan F.3: the window is filled from a layout description, checked as it loads; a debug layout moves the
/// sidebar to the right with no view changes.
@MainActor
final class CoralLayoutTests: XCTestCase {
    private let gap = WorkspaceView.gap
    private let size = CGSize(width: 1320, height: 812)

    private func file(_ layout: CoralLayout) throws -> Data { try JSONEncoder().encode(layout) }

    private func assertRefused(_ layout: CoralLayout, _ expected: CoralLayout.LoadError,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try layout.check(), file: file, line: line) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, expected, file: file, line: line)
        }
    }

    // MARK: The built-in layouts

    func testCoralsOwnLoadsAndIsWhatTheWindowStartsWith() throws {
        XCTAssertNoThrow(try CoralLayout.coral.check())
        XCTAssertEqual(try CoralLayout.load(file(.coral)), .coral, "a layout survives its file")
        XCTAssertEqual(CoralLayout.launch(.side), .coral, "no -SampleLayout in tests")
        XCTAssertEqual(CoralLayout.launch(.top), .tabsOnTop, "Settings › Appearance › Tabs: On top")
        let suite = "CoralLayoutTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        XCTAssertEqual(WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))).layout, .coral)
        XCTAssertEqual(CoralLayout.coral.columns, [.sidebar, .canvas, .inspector])
        XCTAssertEqual(CoralLayout.coral.topbar.center, [.search])
    }

    /// P8.8: herdr writes `cloned_from` as `{ "name", "version" }`. Its name is kept when it is a layout's file
    /// name, dropped when it isn't; Coral's string still reads; only the string is ever written.
    func testClonedFromReadsHerdrsObjectAndWritesTheString() throws {
        func cloned(_ said: String) throws -> String? {
            var text = String(decoding: try file(.coral), as: UTF8.self)
            text.removeLast()
            return try CoralLayout.load(Data((text + #", "cloned_from": \#(said) }"#).utf8)).clonedFrom
        }
        XCTAssertEqual(try cloned(#"{ "name": "main", "version": "0.1.10" }"#), "main")
        XCTAssertNil(try cloned(#"{ "name": "Main Layout", "version": "0.1.10" }"#), "not a layout's name: dropped")
        XCTAssertNil(try cloned(#"{ "version": "0.1.10" }"#))
        XCTAssertNil(try cloned("null"))
        XCTAssertEqual(try cloned(#""coral""#), "coral")
        XCTAssertThrowsError(try cloned("3"))
        XCTAssertThrowsError(try cloned(#""../coral""#), "the string form is held to a file's name, as before")
        let layout = try CoralLayout.load(Data(String(decoding: try file(.coral), as: UTF8.self).replacingOccurrences(
            of: #""name":"coral""#, with: #""cloned_from":{"name":"main","version":"0.1.10"},"name":"coral""#).utf8))
        XCTAssertEqual(layout.clonedFrom, "main")
        let written = String(decoding: try file(layout), as: UTF8.self)
        XCTAssertTrue(written.contains(#""cloned_from":"main""#), written)
    }

    /// T2.8: the strip is built, so tabs on top loads, from code and from its file.
    func testTabsOnTopLoadsWithItsStripUnderTheBar() throws {
        let layout = CoralLayout.tabsOnTop
        XCTAssertNoThrow(try layout.check())
        XCTAssertFalse(layout.columns.contains(.sidebar))
        XCTAssertEqual(layout.tabbar, [.tabStrip])
        XCTAssertEqual(layout.topbar.leading, [.sidebarToggle], "the bar's button lists the projects")
        XCTAssertEqual(try CoralLayout.load(file(layout)), layout)
        XCTAssertEqual(try CoralLayout.debug("tabs-on-top"), layout, "the file says the same as the code")
        XCTAssertEqual(CoralLayout.for(.side), .coral)
        XCTAssertEqual(CoralLayout.for(.top), layout)
        XCTAssertEqual(CoralLayout.coral.tabbar, [], "Coral's own has no strip")
    }

    /// The strip goes only under the bar, and is the way to switch tabs without a sidebar.
    func testTheStripHasItsOwnSlot() throws {
        var bar = CoralLayout.tabsOnTop
        bar.tabbar = []
        bar.topbar.leading.append(.tabStrip)
        assertRefused(bar, .misplaced(.tabStrip, .topbar))
        var none = CoralLayout.tabsOnTop
        none.tabbar = []
        assertRefused(none, .missing(.switching))
        var sideways = CoralLayout.tabsOnTop
        sideways.tabbar = [.search]
        sideways.topbar.center = []
        assertRefused(sideways, .misplaced(.search, .tabbar))
    }

    /// The window starts below the strip when there is one: the columns, the composer and the trust layer
    /// follow `columnsTop`.
    func testTheColumnsStartUnderTheStrip() throws {
        let suite = "CoralLayoutTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(WorkspaceUI(defaults: defaults).columnsTop, TopBar.height)
        let ui = WorkspaceUI(defaults: defaults, layout: .tabsOnTop)
        XCTAssertEqual(ui.columnsTop, TopBar.height + TabStrip.height + gap)
        ui.setLayout(.coral)
        XCTAssertEqual(ui.layout, .coral, "switching back takes the sidebar again")
        XCTAssertEqual(ui.columnsTop, TopBar.height)
    }

    // MARK: The debug layout

    func testDebugLayoutPutsTheSidebarOnTheRight() throws {
        let layout = try CoralLayout.debug("sidebar-right")
        XCTAssertEqual(layout.columns.last, .sidebar)
        XCTAssertEqual(layout.sidebar, CoralLayout.coral.sidebar)
        XCTAssertEqual(layout.topbar, CoralLayout.coral.topbar)

        let columns = LayoutColumns(layout.columns, widths: [.sidebar: Sidebar.width, .inspector: 248],
                                    size: size, gap: gap, top: TopBar.height)
        let sidebar = try XCTUnwrap(columns[.sidebar])
        let canvas = try XCTUnwrap(columns[.canvas])
        let inspector = try XCTUnwrap(columns[.inspector])
        XCTAssertEqual(sidebar.maxX, size.width - gap, "against the window's right edge")
        XCTAssertEqual(canvas.minX, gap)
        XCTAssertEqual(inspector.minX, canvas.maxX + gap)
        XCTAssertEqual(sidebar.minX, inspector.maxX + gap)
        XCTAssertFalse(layout.sidebarLeads)
        XCTAssertEqual(LayoutColumns.band(sidebar, windowWidth: size.width, gap: gap), sidebar.minX..<size.width)
    }

    func testAnUnknownDebugLayoutIsRefused() {
        XCTAssertThrowsError(try CoralLayout.debug("sideways"))
    }

    // MARK: Required elements

    func testALayoutWithoutNeedsYouRefusesToLoad() throws {
        var layout = CoralLayout.coral
        layout.topbar.trailing.removeAll { $0 == .needsYou }
        XCTAssertThrowsError(try CoralLayout.load(file(layout))) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .missing(.needsYou))
        }
    }

    func testALayoutWithoutSearchOrSwitchingRefusesToLoad() {
        var layout = CoralLayout.coral
        layout.topbar.center = []
        assertRefused(layout, .missing(.search))

        layout = .coral
        layout.sidebar.removeAll { $0 == .projects }
        assertRefused(layout, .missing(.switching))

        layout = .coral
        layout.columns.removeAll { $0 == .sidebar }
        layout.sidebar = []
        assertRefused(layout, .missing(.switching))
    }

    // MARK: Shape

    func testBadShapesAreRefused() {
        var layout = CoralLayout.coral
        layout.columns.removeAll { $0 == .canvas }
        assertRefused(layout, .noCanvas)

        layout = .coral
        layout.topbar.leading.append(.search)
        assertRefused(layout, .repeated(.search))

        layout = .coral
        layout.columns.append(.needsYou)
        assertRefused(layout, .misplaced(.needsYou, .columns))

        layout = .coral
        layout.statusbar = [.servers]
        layout.topbar.trailing.removeAll { $0 == .servers }
        assertRefused(layout, .misplaced(.servers, .statusbar))

        layout = .coral
        layout.sidebar = [.tabs, .overview, .projects]
        assertRefused(layout, .sectionsApart)

        layout = .coral
        layout.columns = [.canvas, .inspector]
        layout.tabbar = [.tabStrip]
        assertRefused(layout, .noSidebar)

        layout = .coral
        layout.sidebar = []
        layout.tabbar = [.tabStrip]
        assertRefused(layout, .emptySidebar)

        layout = .coral
        layout.api = 3
        assertRefused(layout, .api(3))
    }

    /// A newer file is refused for its version, even when it names elements this build doesn't know.
    func testANewerFileIsRefusedForItsVersion() {
        let newer = #"{"name":"x","api":3,"columns":["coral/canvas","coral/tab-groups"],"topbar":{}}"#
        XCTAssertThrowsError(try CoralLayout.load(Data(newer.utf8))) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .api(3))
        }
    }

    /// The tree an api 1 file means is Coral's own: what is wrong with the file's list is said in the list's words.
    func testAListIsRefusedInItsOwnWords() {
        let bars = #""topbar":{"center":["coral/search"],"trailing":["coral/needs-you"]},"tabbar":["coral/tab-strip"]"#
        XCTAssertThrowsError(try CoralLayout.load(Data(#"{"name":"x","api":1,"columns":[],\#(bars)}"#.utf8))) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .noCanvas)
        }
        let many = Array(repeating: #""coral/canvas""#, count: 80).joined(separator: ",")
        XCTAssertThrowsError(try CoralLayout.load(Data(#"{"name":"x","api":1,"columns":[\#(many)],\#(bars)}"#.utf8))) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .repeated(.canvas))
        }
    }

    func testAFileLeavesOutWhatItDoesntFill() throws {
        let file = #"{"name":"lean","api":1,"columns":["coral/sidebar","coral/canvas"],"#
            + #""sidebar":["coral/tabs","coral/projects"],"#
            + #""topbar":{"center":["coral/search"],"trailing":["coral/needs-you"]}}"#
        let layout = try CoralLayout.load(Data(file.utf8))
        XCTAssertEqual(layout.topbar.leading, [])
        XCTAssertEqual(layout.statusbar, [])
        XCTAssertEqual(layout.floating, [])
    }

    /// A closed column leaves no gap, wherever it sits, and the status strip takes its room off the bottom.
    func testClosedColumnsLeaveNoGapAndTheStripTakesItsRoom() throws {
        let columns = LayoutColumns([.inspector, .canvas, .sidebar], widths: [.sidebar: 252, .inspector: 0],
                                    size: size, gap: gap, top: TopBar.height, bottom: 36)
        let canvas = try XCTUnwrap(columns[.canvas])
        XCTAssertEqual(canvas.minX, gap)
        XCTAssertEqual(canvas.maxX + gap, try XCTUnwrap(columns[.sidebar]).minX)
        XCTAssertEqual(canvas.height, size.height - TopBar.height - gap - 36)
        XCTAssertEqual(columns.canvasAndInspector, canvas)
        XCTAssertEqual(LayoutStrip.room([]), 0)
    }

    func testUnreadableFilesAreRefused() {
        let unknown = #"{"name":"x","api":1,"columns":["coral/canvas","coral/teleporter"],"topbar":{"leading":[],"center":[],"trailing":[]}}"#
        XCTAssertThrowsError(try CoralLayout.load(Data(unknown.utf8))) {
            guard case .unreadable(let why)? = $0 as? CoralLayout.LoadError else { return XCTFail("\($0)") }
            XCTAssertTrue(why.contains("coral/teleporter"), why)
        }
        XCTAssertThrowsError(try CoralLayout.load(Data("[]".utf8)))
    }

    // MARK: Geometry

    /// Coral's own layout places the canvas, the composer's spread and the sidebar's click band where the
    /// window placed them before layouts.
    func testCoralsColumnsMatchTheFixedOnes() throws {
        for inspector in [248.0, 0] {
            for sidebar in [Sidebar.width, AgentRail.width] {
                let columns = LayoutColumns(CoralLayout.coral.columns,
                                            widths: [.sidebar: sidebar, .inspector: inspector],
                                            size: size, gap: gap, top: TopBar.height)
                let left = gap + sidebar + gap
                let reserved = inspector > 0 ? inspector + gap : 0
                let height = size.height - TopBar.height - gap
                XCTAssertEqual(columns[.canvas],
                               CGRect(x: left, y: TopBar.height, width: size.width - left - gap - reserved,
                                      height: height))
                XCTAssertEqual(columns.canvasAndInspector,
                               CGRect(x: left, y: TopBar.height, width: size.width - left - gap, height: height))
                XCTAssertTrue(CoralLayout.coral.sidebarLeads)
                let band = LayoutColumns.band(try XCTUnwrap(columns[.sidebar]), windowWidth: size.width, gap: gap)
                XCTAssertEqual(band, 0..<(gap + sidebar))
            }
        }
    }

    func testSidebarSectionsShareTheirRoom() {
        XCTAssertEqual(Sidebar.pieces(CoralLayout.coral.sidebar), [
            .section(.projectHeader), .section(.newAgent), .section(.overview), .room([.tabs, .projects]),
        ])
        XCTAssertEqual(Sidebar.pieces([.projects, .tabs, .overview]), [.room([.projects, .tabs]), .section(.overview)])
    }
}
