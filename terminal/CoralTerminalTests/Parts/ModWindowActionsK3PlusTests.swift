import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// K3+ · more window actions (docs/39 "As built (K3+)"): the person's own first (a project's ⌃ place, Remove from
/// Coral with Undo, peek, a whole layout set with Undo), then the names a view may run with their tiers, the card that
/// asks before a project goes, a peek held to the view's own project, `yours.open`'s places and `layout.set` held to
/// every layout rule, never Coral's own file. Temp folders and stand-in windows only; nothing reads the person's own.
@MainActor
final class ModWindowActionsK3PlusTests: XCTestCase {
    private var root: URL!
    private var window: TestModWindow!
    private var asks: ModActionAsks { .shared }
    private var time = Date(timeIntervalSince1970: 1_000)
    private let w1 = AnyHashable("w1")
    private var logged: [String] = []

    override func setUp() async throws {
        var template = Array((NSTemporaryDirectory() + "k3plus.XXXXXX").utf8CString)
        root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        window = try TestModWindow("w1")
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.resetRates()
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.log = { [weak self] _, line in self?.logged.append(line) }
        asks.reset()
        asks.now = { [weak self] in self?.time ?? Date() }
        asks.isKeyWindow = { _ in true }
    }

    override func tearDown() async throws {
        asks.reset()
        asks.now = { Date() }
        ModWindowActions.stillMay = ModWindowActions.liveStillMay
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModWindowActions.log = { _, _ in }
        try? FileManager.default.removeItem(at: root)
    }

    private func manifest() throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "shepherdr", "name": "Shepherdr", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
    }

    private func context(_ activation: ModActivationGrant? = ModActivationGrant(.press), project: String = "core-api") throws -> ModEffectContext {
        ModEffectContext(mod: "shepherdr", copy: "shepherdr", event: "go", activation: activation, project: project, window: w1,
                         manifest: try manifest(), stale: false, answer: { _, _ in false })
    }

    @discardableResult
    private func run(_ name: String, _ args: [String: JSONValue] = [:], project: String = "core-api") throws -> Bool {
        ModWindowActions.run(PartAction(name, args: args), context: try context(project: project))
    }

    private func arm() {
        guard let id = asks.asking(in: w1)?.id else { return XCTFail("no card") }
        asks.appeared(id)
        time += 0.9
    }

    // MARK: The registry

    /// Each new name has its tier, says whether it opens or moves, parses as the command line gives it, is known to the
    /// check, and is in the guide's lists.
    func testTheNewNamesTiersAndWords() throws {
        let free: [CoralAction.Name] = [.projectMove, .tabPeek, .terminalScroll, .appHide, .yoursOpen, .layoutSet]
        for name in free { XCTAssertEqual(name.fromViews, .free, name.rawValue) }
        XCTAssertEqual(CoralAction.Name.projectRemove.fromViews, .confirm)
        // Every one opens, switches or moves what the person sees or where ⌃N goes: only from an opening activation.
        for name in [CoralAction.Name.projectRemove, .projectMove, .terminalScroll, .tabPeek, .appHide, .yoursOpen, .layoutSet] {
            XCTAssertTrue(name.opensOrMoves, name.rawValue)
        }
        for name in free + [.projectRemove] {
            XCTAssertTrue(PartCheck.knownActions.contains(name.rawValue), name.rawValue)
            let listed = (PartGuide.freeActions + PartGuide.askedActions).map { String($0.split(separator: " ")[0]) }
            XCTAssertTrue(listed.contains(name.rawValue), name.rawValue)
        }
        XCTAssertEqual(try CoralAction(name: "project.move", arguments: ["web-app", "0"]), .projectMove("web-app", index: 0))
        XCTAssertThrowsError(try CoralAction(name: "project.move", arguments: ["web-app", "-1"]))
        XCTAssertEqual(try CoralAction(name: "project.remove", arguments: ["web-app"]), .projectRemove("web-app"))
        XCTAssertEqual(try CoralAction(name: "tab.peek", arguments: ["codex-1"]), .tabPeek("codex-1"))
        XCTAssertEqual(try CoralAction(name: "terminal.scroll", arguments: ["top"]), .terminalScroll(.top))
        XCTAssertEqual(try CoralAction(name: "terminal.scroll", arguments: ["", "-2"]), .terminalScroll(.pages(-2)))
        XCTAssertThrowsError(try CoralAction(name: "terminal.scroll", arguments: []))
        XCTAssertThrowsError(try CoralAction(name: "terminal.scroll", arguments: ["", "0"]))
        XCTAssertThrowsError(try CoralAction(name: "terminal.scroll", arguments: ["sideways"]))
        XCTAssertEqual(try CoralAction(name: "yours.open", arguments: ["trail", "floating"]), .yoursOpen("trail", as: .floating))
        XCTAssertEqual(try CoralAction(name: "yours.open", arguments: ["trail", "pane"]), .yoursOpen("trail", as: .pane))
        XCTAssertThrowsError(try CoralAction(name: "yours.open", arguments: ["trail", "sidebar"]))
        XCTAssertThrowsError(try CoralAction(name: "layout.set", arguments: [String(repeating: " ", count: PartFiles.layoutBytes + 1)]))
        // ⌘K lists the person's own: Remove, Peek and Scroll; a place or a whole layout comes another way.
        XCTAssertNotNil(CommandList.entry(for: .projectRemove))
        XCTAssertNotNil(CommandList.entry(for: .tabPeek))
        XCTAssertNotNil(CommandList.entry(for: .terminalScroll))
        XCTAssertNil(CommandList.entry(for: .layoutSet))
    }

    // MARK: A project's place

    /// A project's place is its ⌃ place from 0 among the listed projects (Home is not one), held to its pinned band;
    /// Home keeps its own slot; the same place changes nothing.
    func testAProjectsPlaceIsItsControlKey() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let home = model.homeProject()
        // In your own order: A to Z would sort the sample's projects (AllViewTests covers that).
        model.setProjectsAZ(false)
        XCTAssertEqual(model.listedProjects.map(\.id), ["core-api", "web-app", "data-pipeline", "support-tools"])
        XCTAssertTrue(model.moveProject("web-app", toPlace: 0))
        XCTAssertEqual(model.listedProjects.map(\.id), ["web-app", "core-api", "data-pipeline", "support-tools"])
        XCTAssertTrue(model.moveProject("web-app", toPlace: 99), "past the pinned ones is the last pinned place")
        XCTAssertEqual(model.listedProjects.map(\.id), ["core-api", "data-pipeline", "web-app", "support-tools"])
        XCTAssertFalse(model.moveProject("support-tools", toPlace: 0), "an unpinned project never goes ahead of the pinned")
        XCTAssertFalse(model.moveProject(home, toPlace: 0), "Home has no ⌃ place")
        XCTAssertEqual(model.projects.last?.id, home, "Home kept its own slot")
        XCTAssertFalse(model.moveProject("gone", toPlace: 0))
        XCTAssertTrue(model.moveProject("data-pipeline", toPlace: 0))
        XCTAssertEqual(model.listedProjects.first?.id, "data-pipeline")
    }

    /// From a view: free on a press, run by the window as the mod's step; an unknown project is refused; an agent's
    /// question holds it (it changes where ⌃N goes).
    func testAViewMovesAProject() throws {
        try run("project.move", ["project": .string("web-app"), "index": .number(0)])
        XCTAssertEqual(window.forMod.last?.0, .projectMove("web-app", index: 0))
        try run("project.move", ["project": .string("nope"), "index": .number(0)])
        XCTAssertTrue(logged.contains { $0.contains("project.move: there is no project nope") })
        window.askIsUp = true
        let count = window.forMod.count
        try run("project.move", ["project": .string("core-api"), "index": .number(2)])
        XCTAssertEqual(window.forMod.count, count)
    }

    // MARK: Removing a project

    /// The model takes a project out only once its tabs are closed, never Home; the open one goes to the next by use;
    /// it waits in `removedForUndo` (the database keeps it and its closed tabs) until Undo brings it back at its place,
    /// or its step is let go. Its groups went as their last tabs closed.
    func testRemoveIsSoftUntilItsUndoGoes() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        XCTAssertNil(model.removeProject("data-pipeline"), "its tabs are still open")
        for tab in model.tabs(in: "data-pipeline") { model.closeTab(tab.id) }
        XCTAssertNil(model.group("nightly"), "its last tab closed, the group went with it")
        model.selectProject("data-pipeline")
        let removed = try XCTUnwrap(model.removeProject("data-pipeline"))
        XCTAssertFalse(model.projects.contains { $0.id == "data-pipeline" })
        XCTAssertFalse(model.groups.contains { $0.projectID == "data-pipeline" })
        XCTAssertEqual(model.removedForUndo.map(\.project.id), ["data-pipeline"], "kept for the database while Undo can bring it back")
        XCTAssertEqual(model.removedForUndo.first?.groups.map(\.id), [], "no empty group comes back with it")
        XCTAssertNotEqual(model.selectedProjectID, "data-pipeline")
        XCTAssertEqual(removed.index, 2)
        XCTAssertTrue(model.restoreProject(removed))
        XCTAssertTrue(model.removedForUndo.isEmpty)
        XCTAssertEqual(model.projects.map(\.id), ["core-api", "web-app", "data-pipeline", "support-tools"])
        XCTAssertEqual(model.selectedProjectID, "data-pipeline")
        XCTAssertFalse(model.restoreProject(removed), "it is back already")

        let again = try XCTUnwrap(model.removeProject("data-pipeline"))
        model.forgetRemoved("data-pipeline")
        XCTAssertTrue(model.removedForUndo.isEmpty)
        XCTAssertFalse(model.restoreProject(again), "its step was let go: the database deletes it")
        XCTAssertNil(model.removeProject(model.homeProject()), "Home is never removed")
    }

    /// The window's list of steps: one that leaves it (the 21st, a mod's fourth, the window closing) runs its discard,
    /// which is when a removed project leaves the database; a mod's steps never push the person's off.
    func testStepsLeavingTheListAreLetGo() throws {
        let suite = "K3Plus-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: defaults)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.toastSink = { _ in }
        var letGo: [String] = []
        ui.showChange("Removed core-api", kind: "project.remove", discard: { letGo.append("person") }) { true }
        for i in 0..<5 { ui.showChange("Mod step \(i)", mod: "shepherdr", discard: { letGo.append("mod \(i)") }) { true } }
        XCTAssertEqual(letGo, ["mod 0", "mod 1"], "a mod keeps three steps, its oldest go")
        for i in 0..<20 { ui.showChange("Step \(i)") { true } }
        XCTAssertTrue(letGo.contains("person"), "the 21st step pushed the oldest off")
        ui.showChange("Removed web-app", discard: { letGo.append("closing") }) { true }
        ui.dropAllChanges()
        XCTAssertEqual(letGo.last, "closing")
    }

    /// From a view, Coral's card always asks, naming the mod, the folder, what closes and that files stay; Cancel
    /// keeps it all; Remove takes the project and its tabs and quiets the mod's next remove for 30 s. A project that
    /// changed while the card was up is not removed. Never in a list, never Home, never beyond the mod's reach.
    func testRemovingAProjectAsksOnCoralsCard() throws {
        var now = Date(timeIntervalSince1970: 5_000)
        ModWindowActions.clockNow = { now }
        defer { ModWindowActions.clockNow = { Date() } }
        try run("project.remove", ["project": .string("support-tools")], project: "support-tools")
        var ask = try XCTUnwrap(asks.asking(in: w1))
        XCTAssertEqual(ask.title, "Mod “Shepherdr” wants to remove support-tools")
        XCTAssertEqual(ask.line, "~/code/support-tools · Its tab closes, what runs in it stops · files stay on disk")
        XCTAssertEqual(ask.verb, "Remove")
        arm()
        asks.answer(confirm: false, by: .key, in: w1)
        XCTAssertTrue(window.model.projects.contains { $0.id == "support-tools" })
        XCTAssertTrue(window.projectsRemoved.isEmpty)

        // Changed while the card was up: a tab opened in it.
        time += 31
        try run("project.remove", ["project": .string("support-tools")], project: "support-tools")
        ask = try XCTUnwrap(asks.asking(in: w1))
        _ = window.actions.openSampleTab(kind: .shell, modelName: nil, in: "support-tools", group: nil, after: nil)
        arm()
        asks.answer(confirm: true, by: .key, in: w1)
        XCTAssertTrue(window.model.projects.contains { $0.id == "support-tools" })
        XCTAssertTrue(logged.contains { $0.contains("changed while the card was up") })

        time += 31
        try run("project.remove", ["project": .string("support-tools")], project: "support-tools")
        ask = try XCTUnwrap(asks.asking(in: w1))
        arm()
        asks.answer(confirm: true, by: .key, in: w1)
        XCTAssertEqual(window.projectsRemoved.last, "support-tools")
        XCTAssertFalse(window.model.projects.contains { $0.id == "support-tools" })
        XCTAssertTrue(window.model.tabs(in: "support-tools").isEmpty)

        // The mod's next remove waits 30 s.
        time += 31
        try run("project.remove", ["project": .string("data-pipeline")], project: "data-pipeline")
        XCTAssertNil(asks.asking(in: w1))
        XCTAssertTrue(logged.contains { $0.contains("removed a project in the last 30 s") })
        now += 31

        // Another project: only with the person's yes to a mod that asks for powers. This one asks for none.
        try run("project.remove", ["project": .string("web-app")], project: "core-api")
        XCTAssertNil(asks.asking(in: w1))
        XCTAssertTrue(logged.contains { $0.contains("removes only its own project or one where the person said yes") })

        XCTAssertTrue(ModWindowActions.run(try XCTUnwrap(PartAction.list(.array([PartAction("project.remove", args: ["project": .string("web-app")]).value]))),
                                           context: try context(project: "web-app")))
        XCTAssertTrue(logged.contains { $0.contains("project.remove asks first, so it can't be in a list") })
        let home = window.actions.homeProject()
        try run("project.remove", ["project": .string(home)], project: home)
        XCTAssertTrue(logged.contains { $0.contains("Home stays") })
    }

    /// The person's sheet says what closes and stops, who is still working, the servers, and that the folder stays.
    func testThePersonsSheetSaysWhatCloses() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let detail = WorkspaceWindowController.removeProjectDetail(model.tabs(in: "support-tools"), worktrees: false)
        XCTAssertEqual(detail, "Its tab closes and what runs in it stops. Files stay on disk.")
        let core = WorkspaceWindowController.removeProjectDetail(model.tabs(in: "core-api"), worktrees: true, folder: "~/code/core-api", servers: 2)
        XCTAssertTrue(core.hasPrefix("Its \(model.tabs(in: "core-api").count) tabs close and what runs in them stops."), core)
        XCTAssertTrue(core.hasSuffix("2 servers run in it. ~/code/core-api stays on disk."), core)
    }

    // MARK: Peek

    /// A view peeks only a tab of its own project, never the open tab, never one with an ask up; the window opens it
    /// with the mod's name.
    func testPeekIsHeldToTheViewsProject() throws {
        let other = try XCTUnwrap(window.model.tabs(in: "core-api").first { $0.id != window.model.selectedTabID && window.model.ask(for: $0.id) == nil })
        try run("tab.peek", ["tab": .string(other.id)])
        XCTAssertEqual(window.forMod.last?.0, .tabPeek(other.id))
        XCTAssertEqual(window.forMod.last?.1, "Shepherdr")
        try run("tab.peek", ["tab": .string("claude-3")])
        XCTAssertTrue(logged.contains { $0.contains("tab.peek looks only at a tab of the view's own project") })
        let asking = try XCTUnwrap(window.model.tabs(in: "core-api").first { window.model.ask(for: $0.id) != nil })
        try run("tab.peek", ["tab": .string(asking.id)])
        XCTAssertTrue(logged.contains { $0.contains("tab.peek: that tab has an ask up") })
        let open = try XCTUnwrap(window.model.selectedTabID)
        if window.model.ask(for: open) == nil {
            try run("tab.peek", ["tab": .string(open)])
            XCTAssertTrue(logged.contains { $0.contains("that tab is the open one") })
        }
        window.askIsUp = true
        let count = window.forMod.count
        try run("tab.peek", ["tab": .string(other.id)])
        XCTAssertEqual(window.forMod.count, count, "an agent's question holds the canvas")
        XCTAssertEqual(PeekCard.lastLines("a\nb\nc\n\n  \n", 2), "b\nc")
    }

    /// The window's own peek: opens on another tab, says so for VoiceOver, never on the open tab, and closes with the
    /// other overlays and the search box.
    func testThePeekCardOpensAndCloses() throws {
        let suite = "K3Plus-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: defaults)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        var said: [String] = []
        ui.announce = { said.append($0) }
        XCTAssertFalse(ui.openPeek(try XCTUnwrap(model.selectedTabID), name: "x"))
        XCTAssertTrue(ui.openPeek("codex-1", by: "Orrery", name: "Codex 1"))
        XCTAssertEqual(ui.peek, WorkspaceUI.Peek(tab: "codex-1", by: "Orrery"))
        XCTAssertEqual(said.last, "Peek at Codex 1. Command Return opens it, Escape closes.")
        ui.closeOverlays(refocus: false)
        XCTAssertNil(ui.peek)
        XCTAssertTrue(ui.openPeek("codex-1", name: "Codex 1"))
        ui.openSearch()
        XCTAssertNil(ui.peek, "⌘K takes its place")
    }

    // MARK: Opening a mod

    /// `yours.open` takes herdr's three places for the mod's own view only, carries herdr's props (an object, small), never shares
    /// a list with clicks over the layout; app.hide runs on its own; a window the person can't see runs nothing.
    func testYoursOpenTakesThreePlaces() throws {
        try run("yours.open", ["view": .string("shepherdr"), "as": .string("floating")])
        XCTAssertEqual(window.forMod.last?.0, .yoursOpen("shepherdr", as: .floating))
        try run("yours.open", ["view": .string("shepherdr"), "as": .string("topbar")])
        XCTAssertEqual(window.forMod.count, 1)
        try run("yours.open", ["view": .string("shepherdr"), "as": .string("tab"), "props": .object(["file": .string("a.md")])])
        XCTAssertEqual(window.forMod.last?.0, .yoursOpen("shepherdr", as: .tab, props: .object(["file": .string("a.md")])))
        XCTAssertEqual(window.forMod.count, 2)
        try run("yours.open", ["view": .string("shepherdr"), "as": .string("tab"), "props": .string("a.md")])
        XCTAssertTrue(logged.contains { $0.contains("yours.open's props is an object") })
        try run("yours.open", ["view": .string("shepherdr"), "as": .string("tab"),
                               "props": .object(["big": .string(String(repeating: "x", count: 64 * 1024))])])
        XCTAssertTrue(logged.contains { $0.contains("yours.open's props is at most 64 KB") })
        XCTAssertEqual(window.forMod.count, 2)
        try run("yours.open", ["view": .string("trail"), "as": .string("tab")])
        XCTAssertTrue(logged.contains { $0.contains("yours.open opens only this mod's own view") })
        XCTAssertEqual(window.forMod.count, 2)
        for whole in [PartAction("yours.open", args: ["view": .string("shepherdr"), "as": .string("tab")]),
                      PartAction("layout.set", args: ["layout": .object(["api": .number(1)])])] {
            XCTAssertTrue(ModWindowActions.run(try XCTUnwrap(PartAction.list(.array([whole.value, PartAction("layout.toggle", args: ["id": .string("today")]).value]))),
                                               context: try context()))
        }
        XCTAssertTrue(logged.contains { $0.contains("yours.open changes the layout the others name") })
        XCTAssertTrue(logged.contains { $0.contains("layout.set changes the layout the others name") })
        XCTAssertTrue(ModWindowActions.run(try XCTUnwrap(PartAction.list(.array([PartAction("tab.next").value, PartAction("app.hide").value]))),
                                           context: try context()))
        XCTAssertTrue(logged.contains { $0.contains("app.hide runs on its own, not in a list") })
        XCTAssertEqual(window.forMod.count, 2)
        window.isShownForMods = false
        try run("tab.next")
        XCTAssertTrue(logged.contains { $0.contains("the window isn't on screen") })
    }

    // MARK: A whole layout

    /// From a view, `layout.set` takes the whole file as an object (or its text), no larger than a file may be.
    func testLayoutSetFromAViewTakesTheWholeFile() throws {
        let file: JSONValue = .object(["name": .string("crew"), "api": .number(1)])
        try run("layout.set", ["layout": file])
        guard case .layoutSet(let text)? = window.forMod.last?.0 else { return XCTFail("layout.set did not run") }
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), file)
        try run("layout.set", ["layout": .number(3)])
        XCTAssertTrue(logged.contains { $0.contains("layout.set's layout is a layout file's object") })
        try run("layout.set", ["layout": .string(String(repeating: "x", count: PartFiles.layoutBytes + 1))])
        XCTAssertTrue(logged.contains { $0.contains("larger than 64 KB") })
        try run("layout.set", ["layout": file, "other": .bool(true)])
        XCTAssertTrue(logged.contains { $0.contains("layout.set takes { layout }") })
    }

    /// The window sets it: held to every layout rule (needs you stays), written as the person's own layout and never
    /// Coral's own file, said with the mod's name and Undo, which puts Coral's own back.
    func testSetWholeLayoutHoldsEveryRuleAndUndoes() throws {
        let folder = ConfigFolder(url: root.appendingPathComponent("Coral Terminal/Parts", isDirectory: true))
        let store = YoursLayout(folder: folder)
        store.available = { true }
        store.start()
        defer { store.stop() }
        let suite = "K3Plus-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: defaults, layout: store.shown)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.yoursLayout = store
        var toasts: [Toast] = []
        ui.toastSink = { toast in
            model.actions.showToast(toast)
            toasts.append(toast)
        }
        let own = try String(contentsOf: folder.url.appendingPathComponent("layouts/coral.json"), encoding: .utf8)
        func file(_ trailing: String) -> String {
            """
            { "name": "whatever", "api": 1, "title": "Crew", "author": "vib-z",
              "columns": ["coral/sidebar", "coral/canvas"],
              "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
              "topbar": { "leading": ["coral/sidebar-toggle"], "center": ["coral/search"], "trailing": [\(trailing)] } }
            """
        }

        XCTAssertEqual(ui.setWholeLayout(file(#""coral/pick""#), by: ("crew-board", "Crew Board")), "every layout shows needs you: put coral/needs-you back")
        XCTAssertEqual(toasts.last?.text, "Not changed: every layout shows needs you: put coral/needs-you back.")
        XCTAssertEqual(store.chosen, nil, "nothing was written")
        XCTAssertNotNil(ui.setWholeLayout("not json", by: ("crew-board", "Crew Board")))

        XCTAssertNil(ui.setWholeLayout(file(#""coral/needs-you""#), by: ("crew-board", "Crew Board")))
        XCTAssertEqual(toasts.last?.text, "Mod “Crew Board” changed your layout")
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(store.chosen, "crew-board-layout", "Coral's own is never written: the mod's layout is a copy named after it")
        XCTAssertFalse(ui.layout.columns.contains(.inspector))
        // The copy is the mod's, never one made here: its author and its own title, and not kept until the person
        // says yes on its card (docs/36 §10.6).
        XCTAssertEqual(ui.layout.title, "Crew")
        XCTAssertEqual(ui.layout.author, "crew-board")
        XCTAssertEqual(store.chosenEntry.by, "@crew-board")
        XCTAssertTrue(store.chosenEntry.fromOutside)
        XCTAssertFalse(store.wasUsed("crew-board-layout"), "not kept without the card")
        XCTAssertNil(store.record.fonts["crew-board-layout"])
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("layouts/coral.json"), encoding: .utf8), own)

        // The same mod again while its toast shows: one step, and Undo goes back to before the first.
        XCTAssertNil(ui.setWholeLayout(file(#""coral/needs-you", "coral/servers""#), by: ("crew-board", "Crew Board")))
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, nil)
        XCTAssertEqual(ui.layout.name, "coral")

        // Over a layout file of the person's own: that file is set aside first, and the mod's content says it is the
        // mod's, never the person's title or author.
        XCTAssertNil(ui.setWholeLayout(file(#""coral/needs-you""#), by: nil))
        let mine = try XCTUnwrap(store.chosen)
        model.actions.dismissToast()
        XCTAssertNil(ui.setWholeLayout(file(#""coral/needs-you", "coral/connections""#), by: ("crew-board", "Crew Board")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("layouts/\(mine).json.previous").path))
        XCTAssertEqual(ui.layout.author, "crew-board")
        XCTAssertEqual(ui.layout.title, "Crew")
        XCTAssertFalse(store.wasUsed(mine), "a mod's save over a kept layout doesn't keep the mod's version")
        XCTAssertTrue(store.asksFirst(mine))
    }

    /// From a view, a layout with an agent's or a Terminal's block is set only while the window shows the view's own
    /// project, and each Terminal block names a tab of it.
    func testLayoutSetHoldsTabBlocksToTheViewsProject() throws {
        func layout(_ blocks: String) -> String {
            #"{ "name": "held", "api": 2, "root": { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "id": "main", "type": "block", "content": "coral/canvas" }, \#(blocks) ] } ] }, "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }"#
        }
        let agent = #"{ "id": "agent", "type": "block", "size": { "px": 360 }, "content": { "agent": "focused" } }"#
        let model = window.actions.workspace
        XCTAssertNoThrow(try CoralLayout.load(Data(layout(agent).utf8)))
        XCTAssertNil(ModWindowActions.holdingRefusal(layout(agent), in: model, project: model.selectedProjectID))
        XCTAssertNotNil(ModWindowActions.holdingRefusal(layout(agent), in: model, project: "web-app"), "another project shows")
        let bench = #"{ "id": "watch", "type": "block", "content": { "terminal": "bench --watch" } }"#
        let nope = #"{ "id": "watch", "type": "block", "content": { "terminal": "rm -rf" } }"#
        XCTAssertNil(ModWindowActions.holdingRefusal(layout(bench), in: model, project: "core-api"))
        XCTAssertEqual(ModWindowActions.holdingRefusal(layout(nope), in: model, project: "core-api"), "layout.set: no tab of this project is called rm -rf")
        window.actions.perform(.projectAll)
        XCTAssertNotNil(ModWindowActions.holdingRefusal(layout(agent), in: model, project: "core-api"), "All shows every project's tabs")
    }
}
