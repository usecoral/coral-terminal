import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.1: a view of the person's own in every slot of the window. The layout file's shape (the built lists grown with
/// `{ "part": … }` entries and sizes), what it refuses, "Move to" writing only that file, the window following it,
/// and the pure parts of each slot's host. The files live in a temp folder; nothing here needs the runner.
@MainActor
final class YoursSlotsTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var toasts: [Toast] = []
    private var said: [String] = []

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "slots.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
            .appendingPathComponent("Coral Terminal", isDirectory: true)
        folder = ConfigFolder(url: root.appendingPathComponent("Parts", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func store() -> YoursLayout {
        let store = YoursLayout(folder: folder)
        store.available = { true }
        return store
    }

    private func make(_ store: YoursLayout, layout: CoralLayout? = nil) throws -> (ui: WorkspaceUI, model: WorkspaceModel) {
        let suite = "YoursSlotsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: layout ?? store.shown)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.yoursLayout = store
        ui.announce = { [weak self] in self?.said.append($0) }
        ui.toastSink = { [weak self] in self?.toasts.append($0) }
        return (ui, model)
    }

    private func load(_ json: String) throws -> CoralLayout { try CoralLayout.load(Data(json.utf8)) }

    private func refusal(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> CoralLayout.LoadError? {
        do {
            _ = try load(json)
            XCTFail("it loaded", file: file, line: line)
            return nil
        } catch {
            return error as? CoralLayout.LoadError
        }
    }

    /// A layout file of the folder as it is on disk: by default the copy a change to Coral's own makes.
    private func editedText(_ name: String = YoursLayout.copyName) throws -> String {
        let url = folder.url.appendingPathComponent("layouts/\(name).json")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Coral's own with one more thing in it, as a file would say it.
    private func coral(sidebar: String = "", trailing: String = "", more: String = "") -> String {
        """
        { "name": "mine", "api": 1,
          "columns": ["coral/sidebar", "coral/canvas", "coral/inspector"],
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", \(sidebar) "coral/projects"],
          "topbar": { "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
                      "trailing": [\(trailing) "coral/pick", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"] }
          \(more) }
        """
    }

    // MARK: The file's shape

    func testAViewIsAnEntryInAListWithItsSizes() throws {
        let layout = try load(coral(sidebar: #"{ "mod": "deploys", "height": 160 },"#, trailing: #"{ "mod": "ci", "width": 300 },"#,
                                    more: #", "statusbar": [{ "mod": "counts", "height": 24 }], "floating": [{ "mod": "api-errors", "width": 420, "height": 200 }], "pane": [{ "mod": "notes" }], "tab": [{ "mod": "pr-board" }]"#))
        XCTAssertEqual(layout.sidebar[4], .yours(LayoutView("deploys", height: 160)))
        XCTAssertEqual(layout.topbar.trailing.first, .yours(LayoutView("ci", width: 300)))
        XCTAssertEqual(layout.views.map(\.part), ["deploys", "ci", "counts", "api-errors", "notes", "pr-board"])
        XCTAssertEqual(layout.slot(of: "deploys"), .sidebar)
        XCTAssertEqual(layout.slot(of: "ci"), .topbar)
        XCTAssertEqual(layout.slot(of: "counts"), .statusbar)
        XCTAssertEqual(layout.slot(of: "api-errors"), .floating)
        XCTAssertEqual(layout.slot(of: "notes"), .pane)
        XCTAssertEqual(layout.slot(of: "pr-board"), .tab)
        XCTAssertNil(layout.slot(of: "nowhere"))
        XCTAssertEqual(layout.views(in: .floating), [LayoutView("api-errors", width: 420, height: 200)])
        // Coral's own still answer to their names beside it.
        XCTAssertTrue(layout.sidebar.contains(.tabs))
        XCTAssertEqual(layout.columns, CoralLayout.coral.columns)
    }

    func testALayoutSurvivesTheFileCoralWrites() throws {
        var layout = try CoralLayout.coral.moving("deploys", to: .sidebar).moving("ci", to: .topbar).moving("counts", to: .statusbar)
        layout.floating = [.yours(LayoutView("api-errors", width: 420.5, height: 200))]
        layout.name = "he said \"mine\""
        let text = layout.fileText
        XCTAssertEqual(try load(text), layout)
        XCTAssertTrue(text.contains(#"{ "mod": "api-errors", "width": 420.5, "height": 200 }"#), text)
        XCTAssertTrue(text.contains(#""sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", { "mod": "deploys" }, "coral/projects"]"#), text)
        XCTAssertFalse(text.contains("tabbar"), "a list it doesn't fill is left out")
        XCTAssertEqual(try load(CoralLayout.coral.fileText), .coral)
        XCTAssertEqual(try load(CoralLayout.tabsOnTop.fileText), .tabsOnTop)
        // And JSONEncoder's form, which `CoralLayoutTests` uses, still loads.
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(layout)), layout)
    }

    /// M1: a file written before mods were called mods says "part". It loads as the same layout, and what Coral writes
    /// back says "mod".
    func testAnEntryFromBeforeTheRenameLoadsTheSame() throws {
        let old = try load(coral(sidebar: #"{ "part": "deploys", "height": 160 },"#, more: #", "floating": [{ "part": "api-errors", "width": 420 }]"#))
        XCTAssertEqual(old, try load(coral(sidebar: #"{ "mod": "deploys", "height": 160 },"#, more: #", "floating": [{ "mod": "api-errors", "width": 420 }]"#)))
        XCTAssertEqual(old.slot(of: "deploys"), .sidebar)
        let written = try XCTUnwrap(String(data: try JSONEncoder().encode(old), encoding: .utf8))
        XCTAssertTrue(written.contains(#""mod":"deploys""#) && !written.contains(#""part""#), written)
    }

    func testAViewsEntryIsReadStrictly() {
        func why(_ entry: String, file: StaticString = #filePath, line: UInt = #line) -> String {
            guard case .unreadable(let why)? = refusal(coral(sidebar: entry + ","), file: file, line: line) else {
                XCTFail("not refused as unreadable", file: file, line: line)
                return ""
            }
            return why
        }
        XCTAssertTrue(why(#"{ "mod": "deploys", "heigth": 160 }"#).contains("heigth"))
        XCTAssertTrue(why(#"{ "height": 160 }"#).contains("needs \"mod\""))
        XCTAssertTrue(why(#"{ "mod": "deploys", "part": "deploys" }"#).contains("not \"part\" too"))
        XCTAssertTrue(why(#"{ "mod": "../../etc" }"#).contains("not a mod's name"))
        XCTAssertTrue(why(#"{ "mod": "Deploys" }"#).contains("not a mod's name"))
        XCTAssertTrue(why(#"{ "mod": "deploys", "height": "tall" }"#).contains("height"))
        XCTAssertTrue(why("12").contains("an entry is a name"))
        XCTAssertTrue(why(#""coral/teleporter""#).contains("coral/teleporter"))
    }

    func testAViewOnlyGoesWhereOneFits() throws {
        let view = LayoutElement.yours(LayoutView("deploys"))
        var layout = CoralLayout.coral
        layout.columns.append(view)
        XCTAssertThrowsError(try layout.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .misplaced(view, .columns)) }
        layout = .tabsOnTop
        layout.tabbar.append(view)
        XCTAssertThrowsError(try layout.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .misplaced(view, .tabbar)) }
        // And Coral's own never go in the two lists that are the person's.
        layout = .coral
        layout.pane = [.servers]
        layout.topbar.trailing.removeAll { $0 == .servers }
        XCTAssertThrowsError(try layout.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .misplaced(.servers, .pane)) }
        // A view is one thing whatever room it asks for: twice is twice, in one list or two.
        layout = .coral
        layout.statusbar = [view]
        layout.floating = [.yours(LayoutView("deploys", width: 300))]
        XCTAssertThrowsError(try layout.check()) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .repeated(.yours(LayoutView("deploys", width: 300))))
        }
    }

    func testASlotHoldsOnlySoManyViews() throws {
        var layout = CoralLayout.coral
        for name in ["a", "b", "c"] { layout = try layout.moving(name, to: .topbar) }
        XCTAssertEqual(layout.views(in: .topbar).map(\.part), ["c", "b", "a"], "the newest sits first, before Coral's own")
        XCTAssertThrowsError(try layout.moving("d", to: .topbar)) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .crowded(.topbar, limit: 3))
        }
        XCTAssertEqual(CoralLayout.limits[.topbar], 3)
        // Every slot a view fits has a limit, so no file fills the window: each one "Move to" offers, and the tree's
        // own blocks (api 2).
        XCTAssertEqual(Set(CoralLayout.limits.keys), Set(LayoutSlot.forViews + [.window]))
    }

    func testAViewBetweenTheTabListAndProjectsIsFineAndCoralsOwnIsNot() throws {
        XCTAssertNoThrow(try load(coral(sidebar: #"{ "mod": "deploys" }, { "mod": "notes" },"#)))
        var layout = CoralLayout.coral
        layout.sidebar = [.tabs, .overview, .projects]
        XCTAssertThrowsError(try layout.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .sectionsApart) }
        // A sidebar of the person's views alone is no sidebar: nothing in it switches agents.
        layout = .coral
        layout.sidebar = [.yours(LayoutView("deploys"))]
        XCTAssertThrowsError(try layout.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .emptySidebar) }
        // The required elements still hold with views all over the window.
        var bare = try CoralLayout.coral.moving("deploys", to: .topbar)
        bare.topbar.trailing.removeAll { $0 == .needsYou }
        XCTAssertThrowsError(try bare.check()) { XCTAssertEqual($0 as? CoralLayout.LoadError, .missing(.needsYou)) }
    }

    /// The bar's center is drawn over the two groups beside it: a view there could grow over Needs you.
    func testAViewNeverGoesInTheBarsCenter() throws {
        var layout = CoralLayout.coral
        layout.topbar.center.insert(.yours(LayoutView("ci")), at: 0)
        XCTAssertThrowsError(try layout.check()) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .centered(.yours(LayoutView("ci"))))
            XCTAssertEqual(($0 as? CoralLayout.LoadError)?.words, "the mod \"ci\" can't go in the top bar's center: put it in leading or trailing")
        }
        layout = .coral
        layout.topbar.leading.append(.yours(LayoutView("ci")))
        XCTAssertNoThrow(try layout.check())
    }

    /// A misspelled list or group is an error, never a layout that silently shows nothing of it.
    func testAKeyCoralDoesntKnowIsRefusedAnywhereInTheFile() {
        guard case .unreadable(let list)? = refusal(coral(more: #", "flaoting": [{ "mod": "x" }]"#)) else { return XCTFail("not refused") }
        XCTAssertTrue(list.contains("flaoting") && list.contains("floating"), list)
        let bar = #"{ "name": "x", "api": 1, "columns": ["coral/canvas"], "topbar": { "centre": ["coral/search"] } }"#
        guard case .unreadable(let group)? = refusal(bar) else { return XCTFail("not refused") }
        XCTAssertTrue(group.contains("centre") && group.contains("the top bar"), group)
        // What the file says is quoted as one plain line, cut short.
        let long = #"{ "name": "x", "api": 1, "columns": [""# + String(repeating: "a", count: 500) + #"\nerror: layout: fake"], "topbar": {} }"#
        guard case .unreadable(let named)? = refusal(long) else { return XCTFail("not refused") }
        XCTAssertFalse(named.contains("\n"))
        XCTAssertLessThan(named.count, 120)
    }

    func testThePersonsSectionsShareLessThanHalfTheColumn() {
        XCTAssertEqual(Sidebar.yoursShare(column: 800, count: 1), 360)
        XCTAssertEqual(Sidebar.yoursShare(column: 800, count: 6), 60)
        // Six sections that each ask for the most a layout may: together under half the column.
        XCTAssertLessThan(Sidebar.yoursShare(column: 750, count: 6) * 6, 750 / 2)
        XCTAssertEqual(YoursFloatingPlace.corner(.bottomTrailing, size: CGSize(width: 380, height: 204), window: CGSize(width: 1200, height: 800), top: 44),
                       CGPoint(x: 812, y: 588))
        XCTAssertEqual(YoursFloatingPlace.corner(.topLeading, size: CGSize(width: 380, height: 204), window: CGSize(width: 1200, height: 800), top: 44),
                       CGPoint(x: 8, y: 52))
    }

    /// The bar's safe area: the search field is centered on the window while it fits between the groups beside it,
    /// then moves into the room they leave, then narrows; it is never drawn over either group.
    func testTheSearchFieldKeepsToTheRoomBetweenTheBarsGroups() {
        // Coral's own bar at 1320: the room is wide, the field is centered on the window.
        var place = TopBar.centerPlace(window: 1320, wanted: 420, leadingEnd: 120, trailingStart: 1100)
        XCTAssertEqual(place.x, 450)
        XCTAssertEqual(place.width, 420)
        // Two chips of the person's before Coral's counts: the trailing group starts at 780. The field moves left.
        place = TopBar.centerPlace(window: 1320, wanted: 420, leadingEnd: 120, trailingStart: 780)
        XCTAssertEqual(place.width, 420)
        XCTAssertEqual(place.x + place.width, 780 - 12, "its end stops a margin before the first chip")
        XCTAssertGreaterThanOrEqual(place.x, 120 + 12)
        // Less room than it wants: it narrows to the room.
        place = TopBar.centerPlace(window: 1000, wanted: 320, leadingEnd: 120, trailingStart: 400)
        XCTAssertEqual(place.x, 132)
        XCTAssertEqual(place.width, 400 - 12 - 132)
        // Never under the least the bar keeps for it (the groups beside it give way first).
        place = TopBar.centerPlace(window: 1000, wanted: 320, leadingEnd: 120, trailingStart: 200)
        XCTAssertEqual(place.width, TopBar.centerLeast)
        XCTAssertEqual(place.x, 132)
        // Whatever the room, it never starts before the leading group's end.
        for trailing in stride(from: CGFloat(0), through: 1320, by: 60) {
            let place = TopBar.centerPlace(window: 1320, wanted: 420, leadingEnd: 120, trailingStart: trailing)
            XCTAssertGreaterThanOrEqual(place.x, 132)
            if trailing - 12 - 132 >= place.width { XCTAssertLessThanOrEqual(place.x + place.width, trailing - 12) }
        }
    }

    func testEveryRefusalSaysWhatToDoInPlainWords() {
        let view = LayoutElement.yours(LayoutView("deploys"))
        let all: [CoralLayout.LoadError] = [.unreadable("x"), .api(3), .misplaced(view, .columns), .repeated(view), .noCanvas, .noSidebar,
                                            .emptySidebar, .sectionsApart, .missing(.search), .missing(.needsYou), .missing(.switching),
                                            .crowded(.topbar, limit: 3), .centered(view), .deep(12), .large(64),
                                            .node("the row \"work\"", "it has no children"), .unplaced(.statusbar, .statusBar),
                                            .away(.needsYou), .misplaced(.tabs, .window)]
        for error in all {
            XCTAssertFalse(error.words.isEmpty)
            XCTAssertFalse(error.words.contains("LoadError"), error.words)
        }
        XCTAssertEqual(CoralLayout.LoadError.misplaced(view, .columns).words, "the mod \"deploys\" can't go in columns")
        XCTAssertTrue(CoralLayout.LoadError.missing(.needsYou).words.contains("coral/needs-you"))
    }

    // MARK: Move to

    func testMoveToPutsAViewWhereTheSlotsDrawingShowsOne() throws {
        var layout = try CoralLayout.coral.moving("deploys", to: .sidebar)
        XCTAssertEqual(layout.sidebar, [.projectHeader, .newAgent, .overview, .tabs, .yours(LayoutView("deploys")), .projects],
                       "under the tab list, over Projects (Figma P1)")
        layout = try layout.moving("ci", to: .topbar)
        XCTAssertEqual(layout.topbar.trailing.first, .yours(LayoutView("ci")), "before Coral's own counts (Figma P2)")
        // Moving again takes it from where it was; nothing is left behind and nothing of Coral's moves.
        layout = try layout.moving("deploys", to: .floating)
        XCTAssertEqual(layout.sidebar, CoralLayout.coral.sidebar)
        XCTAssertEqual(layout.floating, [.yours(LayoutView("deploys"))])
        layout = try layout.moving("deploys", to: .statusbar).moving("deploys", to: .pane).moving("deploys", to: .tab)
        XCTAssertEqual(layout.slot(of: "deploys"), .tab)
        XCTAssertEqual(layout.views.map(\.part).sorted(), ["ci", "deploys"])
        XCTAssertEqual(layout.removing("deploys").removing("ci"), .coral)
        XCTAssertThrowsError(try layout.moving("deploys", to: .columns))
    }

    func testASizeMeantForOnePlaceIsNotCarriedToAnother() throws {
        var layout = CoralLayout.coral
        layout.floating = [.yours(LayoutView("deploys", width: 420, height: 300))]
        XCTAssertEqual(try layout.moving("deploys", to: .sidebar).views, [LayoutView("deploys")])
    }

    func testTabsOnTopOffersNoSidebar() throws {
        XCTAssertEqual(CoralLayout.coral.slotsForViews, [.pane, .tab, .sidebar, .topbar, .statusbar, .floating])
        XCTAssertEqual(CoralLayout.tabsOnTop.slotsForViews, [.pane, .topbar, .statusbar, .floating],
                       "no sidebar, and no tab list for a whole tab's row")
        var top = CoralLayout.tabsOnTop
        top.tab = [.yours(LayoutView("pr-board"))]
        XCTAssertThrowsError(try top.check()) {
            XCTAssertEqual($0 as? CoralLayout.LoadError, .misplaced(.yours(LayoutView("pr-board")), .tab))
            XCTAssertTrue(($0 as? CoralLayout.LoadError)?.words.contains("coral/tabs") == true)
        }
        XCTAssertEqual(LayoutSlot.forViews.map(\.rawValue), PartGuide.slots, "the data's `slot` says one of these")
        XCTAssertTrue(Set(PartGuide.slots).isSubset(of: PartManifest.knownSlots))
        XCTAssertEqual(LayoutSlot.forViews.map(\.title), ["Right pane", "Whole tab", "Sidebar", "Top bar", "Status bar", "Floating panel"])
    }

    func testSizesAreHeldToWhatTheSlotCanGive() {
        XCTAssertEqual(LayoutView("a").height(220, in: 40...480), 220)
        XCTAssertEqual(LayoutView("a", height: 9_000).height(220, in: 40...480), 480)
        XCTAssertEqual(LayoutView("a", height: -5).height(220, in: 40...480), 40)
        XCTAssertEqual(LayoutView("a", width: 300).width(320, in: 220...560), 300)
        XCTAssertEqual(LayoutStrip.height([.yours(LayoutView("a")), .yours(LayoutView("b", height: 40))]), 40)
        XCTAssertEqual(LayoutStrip.height([.yours(LayoutView("a", height: 400))]), 48)
        XCTAssertEqual(LayoutStrip.height([.yours(LayoutView("a"))]), 28)
        XCTAssertEqual(LayoutStrip.room([.yours(LayoutView("a"))]), 28 + WorkspaceView.gap)
        XCTAssertEqual(TopBar.menuWidth(.yours("ci"), in: .coral), YoursPopover.width)
        var layout = CoralLayout.coral
        layout.topbar.trailing.insert(.yours(LayoutView("ci", width: 5_000)), at: 0)
        XCTAssertEqual(TopBar.menuWidth(.yours("ci"), in: layout), 560)
    }

    // MARK: The person's file

    func testCoralsOwnLayoutsAreWrittenForAnAgentToCopy() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let layouts = folder.url.appendingPathComponent("layouts")
        for layout in CoralLayout.builtIn {
            let text = try String(contentsOf: layouts.appendingPathComponent("\(layout.name).json"), encoding: .utf8)
            XCTAssertEqual(try load(text), layout)
        }
        XCTAssertEqual(store.shown, .coral, "with no layout chosen, Coral's own shows")
        XCTAssertEqual(store.entries, [.own])
        XCTAssertFalse(FileManager.default.fileExists(atPath: layouts.appendingPathComponent("my-layout.json").path))
        var attributes = stat()
        XCTAssertEqual(lstat(layouts.path, &attributes), 0)
        XCTAssertEqual(attributes.st_mode & 0o777, 0o700)
    }

    func testAChosenLayoutShowsInPlaceOfCoralsOwnAndABrokenSaveChangesNothing() throws {
        let store = store()
        let layouts = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        let file = layouts.appendingPathComponent("mine.json")
        try coral(sidebar: #"{ "mod": "deploys" },"#).write(to: file, atomically: true, encoding: .utf8)
        store.readAll()
        XCTAssertEqual(store.shown, .coral, "a layout in the folder waits in the list until it is chosen")
        XCTAssertTrue(store.choose("mine", keeping: true))
        let shown = store.shown
        XCTAssertEqual(shown.slot(of: "deploys"), .sidebar)
        XCTAssertEqual(shown.name, "mine", "whatever the file calls itself, it is the layout its file's name says")
        store.own = .tabsOnTop
        XCTAssertEqual(store.shown, shown, "whichever of Coral's own two is Coral's own")
        store.own = .coral
        XCTAssertNil(store.problems["mine"])

        // A save that doesn't load: the last good one stays, and the reason is beside the file.
        try coral(sidebar: #"{ "mod": "deploys" }, { "mod": "deploys" },"#).write(to: file, atomically: true, encoding: .utf8)
        store.readAll()
        XCTAssertEqual(store.shown, shown)
        let reason = try String(contentsOf: layouts.appendingPathComponent("mine.error"), encoding: .utf8)
        XCTAssertEqual(reason, "error: layout: the mod \"deploys\" is there twice: once is all a layout takes\n")
        XCTAssertEqual(store.problems["mine"], "the mod \"deploys\" is there twice: once is all a layout takes")

        // Fixed: it loads and the reason goes.
        try coral(trailing: #"{ "mod": "deploys" },"#).write(to: file, atomically: true, encoding: .utf8)
        store.readAll()
        XCTAssertEqual(store.shown.slot(of: "deploys"), .topbar)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layouts.appendingPathComponent("mine.error").path))

        // Gone: Coral's own again.
        try FileManager.default.removeItem(at: file)
        store.readAll()
        XCTAssertEqual(store.shown, .coral)
    }

    func testALinkOrAnOversizedFileIsNotReadAsALayout() throws {
        let store = store()
        let layouts = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.json")
        try coral(sidebar: #"{ "mod": "deploys" },"#).write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: layouts.appendingPathComponent("mine.json"), withDestinationURL: outside)
        store.readAll()
        XCTAssertFalse(store.choose("mine", keeping: true), "what never loaded can't be chosen")
        XCTAssertEqual(store.shown, .coral)
        XCTAssertEqual(store.entries, [.own], "and is not in the list")
        XCTAssertNotNil(store.problems["mine"])
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("mine.json"))
        try String(repeating: " ", count: PartFiles.layoutBytes + 1).write(to: layouts.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        store.readAll()
        XCTAssertFalse(store.choose("mine", keeping: true))
        XCTAssertEqual(store.shown, .coral)
        XCTAssertTrue(store.problems["mine"]?.contains("larger") == true, store.problems["mine"] ?? "")
    }

    func testABuildWithoutPartsShowsCoralsOwnWhateverTheFolderHolds() throws {
        let store = store()
        let layouts = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        try coral(sidebar: #"{ "mod": "deploys" },"#).write(to: layouts.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        store.readAll()
        store.choose("mine", keeping: true)
        store.available = { false }
        XCTAssertEqual(store.shown, .coral)
        XCTAssertEqual(store.entries, [.own])
        XCTAssertThrowsError(try store.move("deploys", to: .topbar, in: .coral))
    }

    // MARK: The window

    func testMoveToWritesOnlyTheLayoutFileAndTheWindowFollows() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, model) = try make(store)
        // A view's own folder, to see that nothing in it changes.
        let part = try XCTUnwrap(PartFiles.modsURL(in: folder)).appendingPathComponent("deploys", isDirectory: true)
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: false)
        try PartsMenu.sampleManifest("deploys", name: "Deploys").write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try PartsMenu.deploysView.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        func partFiles() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: part.path).map {
                ($0, try Data(contentsOf: part.appendingPathComponent($0)))
            })
        }
        let before = try partFiles()
        let own = try String(contentsOf: folder.url.appendingPathComponent("layouts/coral.json"), encoding: .utf8)

        ui.moveYours("deploys", to: .sidebar, tab: model.selectedTab)
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .sidebar)
        XCTAssertEqual(try load(editedText()), ui.layout)
        XCTAssertTrue(try editedText().contains(#""coral/tabs", { "mod": "deploys" }, "coral/projects""#))
        XCTAssertEqual(said.last, "deploys moved to the sidebar")
        // Every change ends in a toast with Undo (P3.7).
        XCTAssertEqual(toasts.map(\.text), ["deploys moved to the sidebar"])
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(toasts.last?.key, "⌘Z")

        for slot in [LayoutSlot.topbar, .statusbar, .floating, .tab, .pane] {
            ui.moveYours("deploys", to: slot, tab: model.selectedTab)
            XCTAssertEqual(ui.layout.slot(of: "deploys"), slot)
            XCTAssertEqual(try load(editedText()).slot(of: "deploys"), slot)
        }
        XCTAssertEqual(try partFiles(), before, "\"Move to\" changes nothing of the view's own")
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("layouts/coral.json"), encoding: .utf8), own)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("layouts").path).sorted(),
                       [".own.json", "coral.json", "my-layout.json", "tabs-on-top.json"])
        XCTAssertEqual(toasts.count, 6, "one for each move, and nothing else")

        ui.removeYours("deploys")
        XCTAssertNil(ui.layout.slot(of: "deploys"))
        XCTAssertEqual(try load(editedText()).views, [], "the file says so too")
        var emptied = ui.layout
        XCTAssertEqual(emptied.title, "My layout")
        XCTAssertEqual(emptied.clonedFrom, "coral")
        emptied.name = "coral"
        emptied.title = nil
        emptied.clonedFrom = nil
        XCTAssertEqual(emptied, CoralLayout.coral, "and everything of Coral's is where it was")
        // Back to Coral's own: the person's layout stays in the list, as it was.
        let theirs = try editedText()
        XCTAssertTrue(ui.resetLayout())
        XCTAssertEqual(store.shown, .coral)
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertEqual(try editedText(), theirs)
        XCTAssertEqual(store.entries.map(\.title), ["Coral", "My layout"])
    }

    func testAFullSlotRefusesTheMoveAndSaysSo() throws {
        let store = store()
        let (ui, model) = try make(store)
        for name in ["a", "b", "c"] { ui.moveYours(name, to: .topbar, tab: model.selectedTab) }
        ui.closeTopMenu()
        let before = try editedText()
        toasts = []
        ui.moveYours("d", to: .topbar, tab: model.selectedTab)
        XCTAssertEqual(toasts.map(\.text), ["Not moved: topbar holds 3 mods at most."])
        XCTAssertEqual(try editedText(), before)
        XCTAssertNil(ui.layout.slot(of: "d"))
    }

    func testASampleLayoutHasNoFileToMoveIn() throws {
        let store = store()
        let (ui, model) = try make(store, layout: try CoralLayout.debug("sidebar-right"))
        ui.moveYours("deploys", to: .topbar, tab: model.selectedTab)
        XCTAssertEqual(toasts.map(\.text), ["This layout is a sample. Nothing was moved."])
        let made = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("layouts").path)) ?? []
        XCTAssertEqual(made.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }, [], "no file was made for it")
    }

    func testAMoveBringsTheViewInFrontOfThePerson() throws {
        let store = store()
        let (ui, model) = try make(store)
        let tab = try XCTUnwrap(model.selectedTab)

        ui.moveYours("pr-board", to: .tab, tab: tab)
        XCTAssertEqual(ui.yoursTab, "pr-board")
        XCTAssertTrue(ui.homeShown, "the open tab is as hidden as under Overview: no key reaches it")

        ui.moveYours("pr-board", to: .pane, tab: tab)
        XCTAssertNil(ui.yoursTab, "it left the tab slot, so it let go of the canvas")
        XCTAssertFalse(ui.homeShown)
        XCTAssertEqual(ui.partShown[tab.id], "pr-board")

        ui.moveYours("pr-board", to: .topbar, tab: tab)
        XCTAssertNil(ui.partShown[tab.id], "it left the pane")
        XCTAssertEqual(ui.topMenu, .yours("pr-board"))
        XCTAssertEqual(ui.yoursMenu, "pr-board")

        ui.moveYours("pr-board", to: .floating, tab: tab)
        XCTAssertNil(ui.topMenu, "its chip is gone, and what hung from it")

        ui.closeFloating("pr-board")
        XCTAssertEqual(ui.floatingClosed, ["pr-board"])
        ui.showYours("pr-board", tab: tab)
        XCTAssertTrue(ui.floatingClosed.isEmpty)

        ui.moveYours("pr-board", to: .sidebar, tab: tab)
        ui.toggleYoursFold("pr-board")
        XCTAssertEqual(ui.yoursFolded, ["pr-board"])
        ui.showYours("pr-board", tab: tab)
        XCTAssertTrue(ui.yoursFolded.isEmpty, "Show unfolds it")
    }

    func testAWholeTabViewLeavesWhenATabOverviewOrConnectionsOpens() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("pr-board", to: .tab, tab: model.selectedTab)
        XCTAssertEqual(ui.yoursTab, "pr-board")
        ui.hideHome()
        XCTAssertNil(ui.yoursTab)
        XCTAssertFalse(ui.homeShown)

        ui.showYoursTab("pr-board")
        ui.showHome()
        XCTAssertNil(ui.yoursTab)
        XCTAssertTrue(ui.homeShown, "Overview took its place")

        // Connections over it, then closed: what was open before the view took the canvas shows, not Overview.
        ui.hideHome()
        ui.showYoursTab("pr-board")
        ui.showConnections()
        XCTAssertNil(ui.yoursTab)
        ui.hideConnections()
        XCTAssertFalse(ui.homeShown, "the person was on a tab, never on Overview")
        ui.showHome()
        ui.showYoursTab("pr-board")
        ui.showConnections()
        ui.hideConnections()
        XCTAssertTrue(ui.homeShown, "and from Overview, back to Overview")

        // A name the layout doesn't hold as a tab shows nothing.
        ui.showYoursTab("nowhere")
        XCTAssertNil(ui.yoursTab)
    }

    func testAViewsTabFocusOpensTheTabOverAWholeTabViewOrOverview() throws {
        let store = store()
        let (ui, model) = try make(store)
        let other = try XCTUnwrap(model.scopeTabs().first { $0.id != model.selectedTabID })

        // An agent board in a whole tab: a press on a card opens that agent's tab, and the board steps aside.
        ui.moveYours("pr-board", to: .tab, tab: model.selectedTab)
        XCTAssertEqual(ui.yoursTab, "pr-board")
        XCTAssertTrue(ui.openTabForView(other.id))
        XCTAssertEqual(model.selectedTabID, other.id)
        XCTAssertNil(ui.yoursTab)
        XCTAssertFalse(ui.homeShown, "the tab shows, not Overview")

        // Over Overview too.
        let back = try XCTUnwrap(model.scopeTabs().first { $0.id != other.id })
        ui.showHome()
        XCTAssertTrue(ui.openTabForView(back.id))
        XCTAssertEqual(model.selectedTabID, back.id)
        XCTAssertFalse(ui.homeShown)

        // A tab that isn't there changes nothing.
        ui.showYoursTab("pr-board")
        XCTAssertFalse(ui.openTabForView("nowhere"))
        XCTAssertEqual(ui.yoursTab, "pr-board")
    }

    func testFoldsAndPanelPlacesAreKeptForNextTime() throws {
        let suite = "YoursSlotsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        var ui = WorkspaceUI(defaults: defaults)
        ui.toggleYoursFold("deploys")
        ui.placeFloating("api-errors", at: CGPoint(x: 40, y: 120))
        ui = WorkspaceUI(defaults: defaults)
        XCTAssertEqual(ui.yoursFolded, ["deploys"])
        XCTAssertEqual(ui.floatingPlaces, ["api-errors": CGPoint(x: 40, y: 120)])
    }

    func testFloatingPanelsHideAndComeBackTogether() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("api-errors", to: .floating, tab: model.selectedTab)
        ui.moveYours("timer", to: .floating, tab: model.selectedTab)
        said = []
        ui.toggleFloating()
        XCTAssertTrue(ui.floatingHidden)
        XCTAssertEqual(said, ["Floating panels hidden"])
        ui.toggleFloating()
        XCTAssertFalse(ui.floatingHidden)
        // One closed by its ×, one still showing: the key hides what shows, and the next press brings back both.
        ui.closeFloating("timer")
        XCTAssertTrue(ui.floatingShown)
        ui.toggleFloating()
        XCTAssertTrue(ui.floatingHidden)
        ui.toggleFloating()
        XCTAssertFalse(ui.floatingHidden)
        XCTAssertTrue(ui.floatingClosed.isEmpty)
        // Every one closed by its ×: none shows, so the menu says Show and the key shows.
        ui.closeFloating("timer")
        ui.closeFloating("api-errors")
        XCTAssertFalse(ui.floatingShown)
        ui.toggleFloating()
        XCTAssertTrue(ui.floatingShown)
    }

    /// An ask is never covered: when an agent starts to need the person, every floating panel steps aside and says so.
    func testAnAskComingInPutsThePanelsAway() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("api-errors", to: .floating, tab: model.selectedTab)
        toasts = []
        ui.needsCountChanged(from: 2, to: 1)
        XCTAssertFalse(ui.floatingHidden, "one fewer is no ask")
        ui.needsCountChanged(from: 1, to: 2)
        XCTAssertTrue(ui.floatingHidden)
        XCTAssertEqual(toasts.map(\.text), ["Floating panels hidden: an agent needs you. ⌥⌘F shows them."])
        ui.needsCountChanged(from: 2, to: 3)
        XCTAssertEqual(toasts.count, 1, "already away: nothing more to say")
    }

    func testAViewTakenOutOfTheWindowLeavesThePaneToo() throws {
        let store = store()
        let (ui, model) = try make(store)
        let tab = try XCTUnwrap(model.selectedTab)
        ui.moveYours("notes", to: .pane, tab: tab)
        XCTAssertEqual(ui.partShown[tab.id], "notes")
        ui.removeYours("notes")
        XCTAssertNil(ui.layout.slot(of: "notes"))
        XCTAssertNil(ui.partShown[tab.id], "a view no list names shows nowhere")
        // One a layout never placed (Debug: Sample › Parts) is not the layout's to close.
        ui.togglePart("hello", for: tab)
        ui.moveYours("deploys", to: .sidebar, tab: tab)
        XCTAssertEqual(ui.partShown[tab.id], "hello")
    }

    // MARK: Dragging a view into place (D16)

    private let dropWindow = CGSize(width: 1320, height: 812)
    private let dropBar = BarRooms(leadingEnd: 120, centerStart: 450, centerEnd: 870, trailingStart: 1100)
    private func dropZones(_ layout: CoralLayout = .coral, dragging id: String = "deploys") -> [YoursDropZone] {
        YoursDropZone.zones(layout: layout, dragging: id, window: dropWindow, bar: dropBar, sidebar: CGRect(x: 8, y: 44, width: 252, height: 760),
                            rows: CGRect(x: 12, y: 190, width: 244, height: 400), canvas: CGRect(x: 268, y: 44, width: 796, height: 760))
    }

    func testEveryPlaceAViewCanGoIsADropZoneAndNoneCoversSearchOrCoralsOwn() throws {
        let zones = dropZones()
        XCTAssertEqual(zones.map(\.id), ["topbar-leading", "topbar", "tab", "sidebar", "statusbar", "pane", "floating"])
        // The safe areas: no zone reaches into the search field, the leading group or the trailing group.
        let search = CGRect(x: 450, y: 0, width: 420, height: 44)
        for zone in zones {
            XCTAssertFalse(zone.rect.intersects(search), zone.id)
            XCTAssertFalse(zone.full, zone.id)
            XCTAssertGreaterThan(zone.rect.width, 0)
        }
        let bar = zones.filter { $0.slot == .topbar }
        XCTAssertEqual(bar.map(\.rect.minX), [128, 878])
        XCTAssertEqual(bar.map(\.rect.maxX), [442, 1092], "8 pt clear of the groups on both sides")
        // The pane is a strip on the canvas's edge that wins over the floating zone beside it.
        XCTAssertEqual(YoursDropZone.under(CGPoint(x: 1000, y: 400), in: zones)?.slot, .pane)
        XCTAssertEqual(YoursDropZone.under(CGPoint(x: 500, y: 400), in: zones)?.slot, .floating)
        XCTAssertEqual(YoursDropZone.under(CGPoint(x: 140, y: 190), in: zones)?.slot, .tab)
        XCTAssertEqual(YoursDropZone.under(CGPoint(x: 140, y: 560), in: zones)?.slot, .sidebar)
        XCTAssertEqual(YoursDropZone.under(CGPoint(x: 300, y: 22), in: zones)?.leading, true)
        XCTAssertNil(YoursDropZone.under(CGPoint(x: 660, y: 22), in: zones), "over the search field nothing is lit")
        XCTAssertNil(YoursDropZone.under(CGPoint(x: 1200, y: 22), in: zones), "nor over Needs you and Coral's own")
        // Tabs on top: no sidebar and no tab list, so neither of their places. A folded sidebar: the same.
        XCTAssertEqual(YoursDropZone.zones(layout: .tabsOnTop, dragging: "x", window: dropWindow, bar: dropBar, sidebar: nil, rows: .zero,
                                           canvas: CGRect(x: 8, y: 80, width: 1056, height: 724)).map(\.id),
                       ["topbar-leading", "topbar", "statusbar", "pane", "floating"])
        // A bar with no room left on one side lights nothing there.
        let tight = YoursDropZone.zones(layout: .coral, dragging: "x", window: dropWindow, bar: BarRooms(leadingEnd: 120, centerStart: 150, centerEnd: 570, trailingStart: 600),
                                        sidebar: nil, rows: .zero, canvas: CGRect(x: 268, y: 44, width: 796, height: 760))
        XCTAssertFalse(tight.contains { $0.slot == .topbar })
    }

    func testAFullPlaceIsShownAndTakesNoDropButTheViewAlreadyThereMayStay() throws {
        var layout = CoralLayout.coral
        for name in ["a", "b", "c"] { layout = try layout.moving(name, to: .topbar) }
        XCTAssertTrue(dropZones(layout).filter { $0.slot == .topbar }.allSatisfy(\.full))
        XCTAssertFalse(dropZones(layout, dragging: "a").contains { $0.full }, "one of the three can still change sides")
    }

    func testADropMovesTheViewWritesTheFileAndCanBeUndone() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .sidebar, tab: nil)
        let before = try editedText()
        toasts = []
        ui.yoursZones = dropZones(ui.layout)

        // Lifted, carried over the bar's trailing room, let go.
        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        XCTAssertEqual(ui.yoursDrag?.from, .sidebar)
        ui.dragYours("deploys", at: CGPoint(x: 900, y: 22))
        XCTAssertEqual(ui.yoursDrag?.point, CGPoint(x: 900, y: 22))
        XCTAssertTrue(ui.dropYours(at: CGPoint(x: 900, y: 22), tab: model.selectedTab))
        XCTAssertNil(ui.yoursDrag)
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .topbar)
        XCTAssertEqual(ui.layout.topbar.trailing.first, .yours(LayoutView("deploys")))
        XCTAssertEqual(try load(editedText()), ui.layout)
        XCTAssertEqual(toasts.map(\.text), ["deploys moved to the top bar"])
        XCTAssertEqual(toasts.last?.action, "Undo")

        // Undo: the layout as it was, written back.
        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .sidebar)
        XCTAssertEqual(try editedText(), before)

        // The bar's leading side is its own place.
        ui.closeTopMenu()
        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        XCTAssertTrue(ui.dropYours(at: CGPoint(x: 300, y: 22), tab: model.selectedTab))
        XCTAssertEqual(ui.layout.topbar.leading.last, .yours(LayoutView("deploys")))
    }

    func testEscOrADropOnNothingPutsItBack() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .sidebar, tab: nil)
        let before = try editedText()
        toasts = []
        ui.yoursZones = dropZones(ui.layout)

        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        ui.cancelYoursDrag()
        XCTAssertNil(ui.yoursDrag)
        ui.dragYours("deploys", at: CGPoint(x: 900, y: 22))
        XCTAssertNil(ui.yoursDrag, "the gesture goes on under the pointer; nothing more comes of it")
        XCTAssertFalse(ui.dropYours(at: CGPoint(x: 900, y: 22), tab: model.selectedTab))

        // Over the search field: no lit place, no move. Back where it came from: none either.
        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        XCTAssertFalse(ui.dropYours(at: CGPoint(x: 660, y: 22), tab: model.selectedTab))
        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        XCTAssertFalse(ui.dropYours(at: CGPoint(x: 140, y: 560), tab: model.selectedTab))
        XCTAssertEqual(try editedText(), before)
        XCTAssertTrue(toasts.isEmpty)
    }

    func testAViewDroppedOnTheCanvasFloatsWhereItWasLetGo() throws {
        let store = store()
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .sidebar, tab: nil)
        ui.yoursZones = dropZones(ui.layout)
        ui.dragYours("deploys", at: CGPoint(x: 140, y: 560))
        XCTAssertTrue(ui.dropYours(at: CGPoint(x: 500, y: 400), tab: model.selectedTab))
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .floating)
        XCTAssertEqual(ui.floatingPlaces["deploys"], CGPoint(x: 460, y: 384))
        // A panel dragged by its bar within the canvas only moves; onto the bar it becomes a chip.
        ui.yoursZones = dropZones(ui.layout)
        ui.dragYours("deploys", at: CGPoint(x: 500, y: 400), panel: true)
        XCTAssertFalse(ui.dropYours(at: CGPoint(x: 600, y: 500), tab: model.selectedTab, panelOrigin: CGPoint(x: 520, y: 470)))
        XCTAssertEqual(ui.floatingPlaces["deploys"], CGPoint(x: 520, y: 470))
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .floating)
        ui.dragYours("deploys", at: CGPoint(x: 500, y: 400), panel: true)
        XCTAssertTrue(ui.dropYours(at: CGPoint(x: 900, y: 22), tab: model.selectedTab, panelOrigin: CGPoint(x: 800, y: 52)))
        XCTAssertEqual(ui.layout.slot(of: "deploys"), .topbar)
    }

    // MARK: Each slot's own rules

    func testAPanelStaysInsideTheWindowAndSnapsToItsEdges() {
        let window = CGSize(width: 1200, height: 800), size = CGSize(width: 380, height: 204), top: CGFloat = 44
        let first = YoursFloatingPlace.initial(index: 0, size: size, window: window, top: top)
        XCTAssertEqual(first, CGPoint(x: 1200 - 380 - 16, y: 52 + 64), "clear of a tab's head and its buttons")
        XCTAssertEqual(YoursFloatingPlace.initial(index: 2, size: size, window: window, top: top).y, 52 + 64 + 56)
        // Dragged off any side, it stays in, under the bar.
        XCTAssertEqual(YoursFloatingPlace.clamp(CGPoint(x: -500, y: -500), size: size, window: window, top: top), CGPoint(x: 8, y: 52))
        XCTAssertEqual(YoursFloatingPlace.clamp(CGPoint(x: 5_000, y: 5_000), size: size, window: window, top: top), CGPoint(x: 812, y: 588))
        // Let go near an edge it lands on it; in the middle it stays where it is.
        XCTAssertEqual(YoursFloatingPlace.settle(CGPoint(x: 20, y: 300), size: size, window: window, top: top), CGPoint(x: 8, y: 300))
        XCTAssertEqual(YoursFloatingPlace.settle(CGPoint(x: 800, y: 580), size: size, window: window, top: top), CGPoint(x: 812, y: 588))
        XCTAssertEqual(YoursFloatingPlace.settle(CGPoint(x: 400, y: 300), size: size, window: window, top: top), CGPoint(x: 400, y: 300))
        // A window smaller than the panel keeps its top-left corner in.
        XCTAssertEqual(YoursFloatingPlace.clamp(CGPoint(x: 90, y: 90), size: size, window: CGSize(width: 300, height: 200), top: top), CGPoint(x: 8, y: 52))
    }

    func testAChipSaysWhatTheViewsFirstChipNodeSaysAndNeverCoralsOwnWords() {
        let tree = PartNode("stack", children: [
            PartNode("text", props: ["text": .string("CI")]),
            PartNode("row", children: [PartNode("chip", props: ["label": .string("CI · 1 failing"), "tone": .string("error")])]),
            PartNode("chip", props: ["label": .string("second")]),
        ])
        let chip = YoursChipModel.first(in: tree)
        XCTAssertEqual(chip?.label, "CI · 1 failing")
        XCTAssertEqual(chip?.tone, "error")
        XCTAssertNil(YoursChipModel.first(in: PartNode("stack")), "without one the chip says the view's name")
        XCTAssertNil(YoursChipModel.first(in: nil))
        XCTAssertNil(YoursChipModel(PartNode("chip", props: ["label": .string("   ")])))
        XCTAssertNil(YoursChipModel(PartNode("chip", props: ["label": .string("Allow")])), "the bar is Coral's: no chip reads as an ask")
        XCTAssertNil(YoursChipModel(PartNode("chip", props: ["label": .string("Claude wants to run rm")])))
        XCTAssertNil(YoursChipModel(PartNode("text", props: ["label": .string("CI")])))
        XCTAssertEqual(YoursChipModel(PartNode("chip", props: ["label": .string(String(repeating: "x", count: 90))]))?.label.count, PartGuide.chipLabel)
        XCTAssertEqual(YoursChipModel(PartNode("chip", props: ["label": .string("two\nlines")]))?.label, "two lines")
        XCTAssertNil(YoursChipModel(PartNode("chip", props: ["label": .string("CI"), "tone": .string("#FF0000")]))?.tone, "a tone is one of the status tokens")
        // The check reads exactly what is drawn: after the cut, and with nothing hidden in it.
        XCTAssertNil(YoursChipModel.words(String(repeating: "x", count: 34) + " Allowlist"), "cut at 40 it would end in Allow")
        XCTAssertEqual(YoursChipModel.words("\u{202E}wollA"), "wollA", "the override that would read it right to left as Allow is dropped")
        XCTAssertEqual(YoursChipModel.words("C\u{200B}I \u{202E}ok"), "CI ok", "format characters are dropped")
        XCTAssertNil(YoursChipModel.words("Al\u{200B}low"))
        // A view with no chip of its own shows its name, held to the same; else a word of Coral's.
        XCTAssertEqual(YoursChipModel.label(chip: nil, name: "CI"), "CI")
        XCTAssertEqual(YoursChipModel.label(chip: nil, name: "Allow"), "Mod")
        XCTAssertEqual(YoursChipModel.label(chip: nil, name: "Claude wants to run rm -rf"), "Mod")
        XCTAssertEqual(YoursChipModel.label(chip: nil, name: String(repeating: "n", count: 60)).count, 40)
        XCTAssertEqual(YoursChipModel.label(chip: chip, name: "CI"), "CI · 1 failing")
        for tone in PartGuide.chipTones { XCTAssertNotNil(PartColor.token(tone, as: .fill), tone) }
        // It takes no room in the tree, and the log says when one isn't used.
        XCTAssertFalse(PartNodeView.draws(PartNode("chip", props: ["label": .string("CI")]), hasPicture: { _ in false }))
        XCTAssertEqual(PartNotes.undrawn(PartNode("stack", children: [PartNode("chip", props: ["label": .string("Deny")])])),
                       ["chip is not used: it needs words, and not the words of Coral's own asks"])
        XCTAssertEqual(PartNotes.undrawn(PartNode("stack", children: [PartNode("chip", props: ["label": .string("CI")])])), [])
    }

    func testAViewBetweenTheListsSharesTheirRoomInTheSidebar() {
        let deploys = LayoutElement.yours(LayoutView("deploys")), notes = LayoutElement.yours(LayoutView("notes"))
        XCTAssertEqual(Sidebar.pieces([.projectHeader, .tabs, deploys, .projects]),
                       [.section(.projectHeader), .room([.tabs, deploys, .projects])])
        XCTAssertEqual(Sidebar.pieces([deploys, .tabs, .projects, notes]),
                       [.section(deploys), .room([.tabs, .projects]), .section(notes)], "above or below the two it is a section of its own")
        XCTAssertEqual(Sidebar.pieces([.overview, deploys, .tabs]), [.section(.overview), .section(deploys), .room([.tabs])])
    }

    func testAViewsDataSaysItsSlot() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        guard case .object(let data) = PartData.snapshot(model, project: model.selectedProjectID, dark: true, slot: .statusbar) else {
            return XCTFail("the data is an object")
        }
        XCTAssertEqual(data["slot"], .string("statusbar"))
        XCTAssertEqual(data["theme"], .string("dark"))
        XCTAssertEqual(data.keys.sorted(), PartGuide.data.map(\.name).sorted())
        let tab = try XCTUnwrap(model.selectedTab)
        guard case .object(let beside) = PartData.snapshot(model, tab: tab, dark: false) else { return XCTFail("the data is an object") }
        XCTAssertEqual(beside["slot"], .string("pane"))
        guard case .object(let empty) = PartData.empty else { return XCTFail("the data is an object") }
        XCTAssertEqual(empty["slot"], .string("pane"), "a view is first tried with the shape it will always see")
    }

    // MARK: ⌘K, the keys and the menu bar

    func testCommandKShowsAndMovesAViewByName() throws {
        let store = store()
        let (ui, model) = try make(store)
        CommandList.partsAvailable = { true }
        defer { CommandList.partsAvailable = { PartsManager.shared.isAvailable } }
        let show = try XCTUnwrap(CommandList.entry(for: .yoursShow)), move = try XCTUnwrap(CommandList.entry(for: .yoursMove))
        let floating = try XCTUnwrap(CommandList.entry(for: .yoursFloating))
        XCTAssertEqual([show.title, move.title, floating.title], ["Show a mod", "Move a mod", "Show or hide floating panels"])
        // Nothing placed: none of the three is listed.
        for item in [show, move, floating] { XCTAssertFalse(CommandList.available(item, in: model, layout: ui.layout), item.title) }
        XCTAssertFalse(CommandList.available(show, in: model), "without the window's layout none is listed either")

        ui.moveYours("deploys", to: .sidebar, tab: nil)
        ui.moveYours("counts", to: .statusbar, tab: nil)
        XCTAssertTrue(CommandList.available(show, in: model, layout: ui.layout))
        XCTAssertTrue(CommandList.available(move, in: model, layout: ui.layout))
        XCTAssertFalse(CommandList.available(floating, in: model, layout: ui.layout))
        XCTAssertEqual(CommandList.choices(.yoursView, in: model, layout: ui.layout).map(\.id), ["deploys"], "a strip is always there")
        XCTAssertEqual(CommandList.choices(.yoursView, in: model, layout: ui.layout).first?.detail, "Sidebar")
        let places = CommandList.choices(.yoursPlace, in: model, layout: ui.layout)
        XCTAssertEqual(places.count, 12, "each of the two, to each of the five places it isn't in, and out of the window")
        XCTAssertTrue(places.contains { $0.id == "deploys topbar" && $0.title == "deploys to top bar" })
        XCTAssertTrue(places.contains { $0.id == "deploys none" && $0.title == "deploys out of the window" })
        XCTAssertEqual(CommandList.action(move, choice: "deploys none", in: model), .yoursMove("deploys", slot: "none"))
        XCTAssertTrue(CommandList.takesFocus(.yoursShow) && CommandList.takesFocus(.yoursMove),
                      "the box doesn't hand the keyboard to the terminal under a view that just took it")
        XCTAssertFalse(places.contains { $0.id == "deploys sidebar" })
        XCTAssertEqual(CommandList.action(show, choice: "deploys", in: model), .yoursShow("deploys"))
        XCTAssertEqual(CommandList.action(move, choice: "deploys topbar", in: model), .yoursMove("deploys", slot: "topbar"))
        XCTAssertNil(CommandList.action(move, choice: "deploys", in: model))
        XCTAssertEqual(CommandList.action(floating, in: model), .yoursFloating)

        ui.moveYours("api-errors", to: .floating, tab: nil)
        XCTAssertTrue(CommandList.available(floating, in: model, layout: ui.layout))
        CommandList.partsAvailable = { false }
        for item in [show, move, floating] { XCTAssertFalse(CommandList.available(item, in: model, layout: ui.layout), item.title) }
    }

    func testTheActionsAreNamedAndTheMoveTakesOnlyARealSlot() throws {
        XCTAssertEqual(try CoralAction(name: "yours.show", arguments: ["deploys"]), .yoursShow("deploys"))
        XCTAssertEqual(try CoralAction(name: "yours.move", arguments: ["deploys", "sidebar"]), .yoursMove("deploys", slot: "sidebar"))
        XCTAssertThrowsError(try CoralAction(name: "yours.move", arguments: ["deploys", "columns"]))
        XCTAssertThrowsError(try CoralAction(name: "yours.move", arguments: ["deploys", "everywhere"]))
        XCTAssertEqual(try CoralAction(name: "yours.move", arguments: ["deploys", "none"]), .yoursMove("deploys", slot: "none"))
        XCTAssertEqual(try CoralAction(name: "yours.floating", arguments: []), .yoursFloating)
        XCTAssertEqual(CoralAction.yoursMove("deploys", slot: "tab").name.rawValue, "yours.move")
        XCTAssertEqual(ShortcutCommand.floatingPanels.action, .yoursFloating)
        XCTAssertEqual(ShortcutCommand.floatingPanels.defaultCombo, .cmd("f", option: true))
        XCTAssertEqual(ShortcutMap.clash(.cmd("f", option: true), except: .floatingPanels, overrides: [:]), .none)
        XCTAssertEqual(ShortcutCommand.allCases.contains(.floatingPanels), PartsRunnerClient.isAvailable,
                       "listed only where views of the person's own run")
    }

    /// The agent's own picture can be drawn for a place (`shot <id> --slot sidebar`): that place's room, and `slot`
    /// in the data saying so, so a view that reads badly in a narrow place is seen before the person sees it.
    func testTheAgentsPictureCanBeDrawnForAPlace() async {
        XCTAssertEqual(PartsTool.size(for: .pane), PartsTool.shotSize)
        XCTAssertEqual(PartsTool.size(for: .sidebar), CGSize(width: 244, height: 220))
        XCTAssertEqual(PartsTool.size(for: .statusbar).height, 28)
        XCTAssertEqual(PartsTool.size(for: .topbar).width, 304)
        for slot in LayoutSlot.forViews {
            guard case .object(let data) = PartsTool.sample(dark: false, slot: slot) else { return XCTFail("the data is an object") }
            XCTAssertEqual(data["slot"], .string(slot.rawValue))
            XCTAssertEqual(data.keys.sorted(), PartGuide.data.map(\.name).sorted())
        }
        let bad = await PartsTool.run(["shot", "hello", "--slot", "columns"])
        XCTAssertEqual(bad.code, 2)
        XCTAssertEqual(bad.err, "coral-terminal: --slot is one of pane, tab, sidebar, topbar, statusbar, floating\n")
        let missing = await PartsTool.run(["shot", "hello", "--slot"])
        XCTAssertEqual(missing.code, 2)
        XCTAssertTrue(PartGuide.commands.contains { $0.usage == "shot <id> [--dark] [--slot <slot>]" })
        // The counts sample is the pattern the guide teaches: one row in a strip, one state a line anywhere else.
        XCTAssertTrue(PartsMenu.countsView.contains(#"if (slot === "statusbar")"#))
    }

    // MARK: The guide

    func testTheGuideSaysTheWindowsOwnNumbersAndNames() {
        let places = PartFiles.places
        XCTAssertEqual(places.layouts, ["coral", "tabs-on-top"])
        XCTAssertEqual(places.edited, "-edited")
        XCTAssertEqual(places.chosen, "layout.json")
        XCTAssertEqual(places.sidebarHeight, 40...480)
        XCTAssertEqual(places.chips, 3)
        XCTAssertEqual(places.stripHeightUnset, 28)
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: folder))
        XCTAssertTrue(guide.contains("## Where it shows"))
        for line in ["`layouts/coral.json` and `layouts/tabs-on-top.json` are Coral's own", "`<name>-edited.json`, not in use",
                     "`layouts/<name>.error`", "`layout.json` names the one in use: `{ \"api\": 1, \"layout\": \"<name>\" }`",
                     "(40 to 480; 220 when left out)", "3 at most", "(220 to 560)", "28 tall (`\"height\"` 20 to 48), 4 at most",
                     "`\"width\"` 220 to 720, `\"height\"` 80 to 600"] {
            XCTAssertTrue(guide.contains(line), line)
        }
        // Each list the guide names is one the file has, and each slot a view fits is named.
        for slot in LayoutSlot.forViews { XCTAssertTrue(guide.contains("`\"\(slot.rawValue)\"`:"), slot.rawValue) }
        XCTAssertFalse(guide.contains("shows in the right pane of a tab only"))
        XCTAssertTrue(guide.contains("`chip(label, props?)`"), "the chip is listed with the primitives")
        XCTAssertTrue(guide.contains("`slot`"))
        XCTAssertFalse(guide.contains("\u{2014}"))
    }

    /// The five samples the Debug menu writes (one for each place) are what the guide teaches: each passes the check
    /// on its files alone. Loading them is the runner's (`PartsManagerTests`).
    func testTheSamplesForEveryPlaceAreWellFormed() throws {
        XCTAssertEqual(Set(PartsMenu.placeSamples.map(\.slot)), [.sidebar, .topbar, .floating, .statusbar, .tab])
        for sample in PartsMenu.placeSamples {
            XCTAssertTrue(PartFiles.isID(sample.id), sample.id)
            let manifest = try PartManifest.read(Data(PartsMenu.sampleManifest(sample.id, name: sample.name, slots: [sample.slot.rawValue]).utf8))
            XCTAssertEqual(manifest.slots, [sample.slot.rawValue])
            XCTAssertTrue(manifest.issues().isEmpty, "\(sample.id): \(manifest.issues())")
            XCTAssertTrue(sample.view.contains("export function view("), sample.id)
        }
        XCTAssertTrue(PartsMenu.ciView.contains("chip("))
    }
}
