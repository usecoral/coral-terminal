import AppKit
import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.6 (b): Coral's own tab strip (tabs on top) drawn from its bundled file by the real runner. The file's tree is the
/// native row, piece by piece and in its order; the tabs are one block the strip draws itself, so no tab, and no tab
/// that needs you, can be left out; only the bundled copy's presses run, as the native clicks; and without the file the
/// native strip shows. Each test has its own temp folder, a sample workspace and stand-in windows.
@MainActor
final class TabStripPieceTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var window: TestModWindow!
    private var model: WorkspaceModel { window.model }
    private var ui: WorkspaceUI { window.ui }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TabStripPiece-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Config", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        BundledMods.enabledOverride = { _ in false }
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        manager.loadsCoralsOwn = true
        window = try TestModWindow("w1", layout: .tabsOnTop)
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.resetRates()
    }

    override func tearDown() async throws {
        BundledMods.enabledOverride = nil
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModWindowActions.stillMay = ModWindowActions.liveStillMay
        guard let manager else { return }
        // Coral's own pieces' copies, so none is left loaded in the runner for the next test.
        TabStripPiece.copies.endAll(manager: manager)
        ServersPiece.copies.endAll(manager: manager)
        TabStripPiece.edited.endAll(manager: manager)
        ServersPiece.edited.endAll(manager: manager)
        await manager.idle()
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func scan() async {
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    private func until(timeout: Duration = .seconds(10), _ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    private var place: PartPlace { TabStripPiece.place(for: ui) }

    /// The window's strip, showing: its own copy held, shown and drawn.
    private func show(_ window: TestModWindow? = nil) async throws -> PartNode {
        let window = window ?? self.window!
        let place = TabStripPiece.place(for: window.ui)
        TabStripPiece.show(place, window: window.modWindowID, project: window.model.selectedProjectID, manager: manager)
        try await until { manager.tree(at: place) != nil }
        return try XCTUnwrap(manager.tree(at: place))
    }

    /// The row's pieces in order, as `TabStrip.native` draws them: the strip's buttons by kind, its tabs as "tabs".
    private func pieces(_ tree: PartNode) -> [String] {
        tree.children.map { $0.type == CoralBlock.stripTabs.name ? "tabs" : $0.text("kind") ?? $0.type }
    }

    // MARK: The file

    func testTheFileLoadsFromTheBundleAndDrawsTheNativeRow() async throws {
        await scan()
        XCTAssertTrue(manager.isBundled(TabStripPiece.id), "Coral's own, from the app's bundle")
        XCTAssertNil(manager.parts[TabStripPiece.id]?.problem)
        XCTAssertTrue(TabStripPiece.runs(manager))
        let status = try XCTUnwrap(PartFiles.status(in: folder)?.parts[TabStripPiece.id])
        XCTAssertEqual(status.warnings, 0, "the check has nothing to say about Coral's own file")
        let tree = try await show()

        // The native row: the project, Overview, the hairline and the tabs, "N more", put away, + with 4 more before it.
        XCTAssertEqual(tree.type, "row")
        XCTAssertEqual(tree.number("gap", in: 0...200), TabStrip.spacing)
        XCTAssertEqual(pieces(tree), ["project", "home", "tabs", "more", "away", "new"])
        XCTAssertEqual(tree.children.last?.padding, SwiftUI.EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
        XCTAssertTrue(tree.children.dropLast().allSatisfy { $0.padding == SwiftUI.EdgeInsets() })
        // Each button presses what its native click runs, by name; the tabs are the strip's own, with no press here.
        for button in tree.children where button.type == CoralBlock.stripButton.name {
            let press = try XCTUnwrap(TabStripPiece.Press(rawValue: button.text("kind") ?? ""))
            XCTAssertEqual(button.signal("onPress"), .action(PartAction(press.action)))
        }
        XCTAssertTrue(TabStripPiece.complete(tree))
        // Laid out as the native row: the same pieces by the same ids (the same views, so the switch to the file keeps
        // the tabs' scroll), with the same paddings, at the same gap.
        let pieces = TabStrip.pieces(tree, host: nil)
        XCTAssertEqual(pieces.map(\.id), TabStrip.nativePieces.map(\.id))
        XCTAssertEqual(pieces.map(\.padding), TabStrip.nativePieces.map(\.padding))
        XCTAssertEqual(pieces.map { $0.press != nil }, [true, true, false, true, true, true], "each button presses what the file gave it")
        // Every node is one of the strip's own pieces, drawn by the strip: its inputs right, nothing else on it.
        for node in tree.children { XCTAssertNotNil(TabStripPiece.block(node), node.type) }
        // What the window gives the file is the tabs' ids, branches, agents and project (P4.6 c), nothing else.
        guard case .object(let data) = TabStripPiece.data(model) else { return XCTFail("data is an object") }
        XCTAssertEqual(Set(data.keys), ["tabs"])
    }

    /// The tabs (and "N more", where the tabs out of sight and the amber dot of one that needs you are) must be in the
    /// tree once, or the native strip shows: a tree can't leave out switching or needs you, nor draw them twice.
    func testATreeWithoutTheTabsOrNMoreIsNotTheStrip() {
        let tabs = PartNode(CoralBlock.stripTabs.name)
        XCTAssertTrue(TabStripPiece.complete(PartNode("row", children: [tabs, button("more")])))
        XCTAssertFalse(TabStripPiece.complete(PartNode("stack", children: [tabs, button("more")])), "the strip is a row")
        XCTAssertFalse(TabStripPiece.complete(nil))
        XCTAssertFalse(TabStripPiece.complete(PartNode("row", children: [button("project"), button("more")])), "no tabs")
        XCTAssertFalse(TabStripPiece.complete(PartNode("row", children: [button("project"), tabs])), "no N more")
        XCTAssertFalse(TabStripPiece.complete(PartNode("row", children: [tabs, tabs, button("more")])), "the tabs twice")
        XCTAssertFalse(TabStripPiece.complete(PartNode("row", children: [tabs, button("more"), button("more")])), "a button twice")
    }

    private func button(_ kind: String, _ more: [String: JSONValue] = [:]) -> PartNode {
        PartNode(CoralBlock.stripButton.name, props: ["kind": .string(kind)].merging(more) { $1 })
    }

    /// The tabs and "N more" count only where they draw as the native ones: direct children of the row, with their
    /// inputs right and nothing on them that could hide them. Anything else in the row, which could squeeze or cover
    /// them, is no strip either.
    func testOnlyPiecesThatDrawCount() {
        let tabs = PartNode(CoralBlock.stripTabs.name)
        func row(_ children: PartNode...) -> PartNode { PartNode("row", children: children) }
        // An input it doesn't have, on either.
        XCTAssertFalse(TabStripPiece.complete(row(PartNode(CoralBlock.stripTabs.name, props: ["extra": .number(1)]), button("more", ["label": .string("x")]))))
        XCTAssertFalse(TabStripPiece.complete(row(PartNode(CoralBlock.stripTabs.name, props: ["extra": .number(1)]), button("more"))), "tabs with extra")
        XCTAssertFalse(TabStripPiece.complete(row(tabs, button("more", ["label": .string("x")]))), "more with a label")
        // Nested, so not drawn by the strip.
        XCTAssertFalse(TabStripPiece.complete(row(PartNode("stack", children: [tabs]), button("more"))), "tabs nested")
        XCTAssertFalse(TabStripPiece.complete(row(tabs, PartNode("row", children: [button("more")]))), "more nested")
        // Hidden, sized away or painted over.
        for (name, value) in [("opacity", JSONValue.number(0)), ("width", .number(0)), ("height", .number(0)), ("fill", .string("canvas")),
                              ("blur", .number(40)), ("hidden", .bool(true))] {
            XCTAssertFalse(TabStripPiece.complete(row(PartNode(CoralBlock.stripTabs.name, props: [name: value]), button("more"))), "tabs \(name)")
            XCTAssertFalse(TabStripPiece.complete(row(tabs, button("more", [name: value]))), "more \(name)")
        }
        // Children of its own.
        XCTAssertFalse(TabStripPiece.complete(row(PartNode(CoralBlock.stripTabs.name, children: [PartNode("text", props: ["text": .string("x")])]), button("more"))))
        // A kind the strip doesn't have.
        XCTAssertFalse(TabStripPiece.complete(row(tabs, button("more"), button("close"))), "a kind it doesn't have")
        // Anything else in the row: a wide box beside the tabs would squeeze them.
        XCTAssertFalse(TabStripPiece.complete(row(tabs, button("more"), PartNode("text", props: ["text": .string("x"), "width": .number(4_000)]))))
        // Padding is the one thing a piece may have.
        XCTAssertTrue(TabStripPiece.complete(row(PartNode(CoralBlock.stripTabs.name, props: ["padding": .number(2)]), button("more", ["padding": .number(4)]))))
    }

    /// A button the file gave no press runs Coral's own click, never nothing.
    func testAButtonWithoutAPressRunsTheNativeClick() {
        let pieces = TabStrip.pieces(PartNode("row", children: [PartNode(CoralBlock.stripTabs.name), button("more"),
                                                               button("new", ["action": PartAction("strip.new").value])]), host: nil)
        XCTAssertEqual(pieces.map(\.id), ["tabs", "more", "new"])
        XCTAssertNil(pieces[1].press, "nil runs the native click")
        XCTAssertNotNil(pieces[2].press)
    }

    /// Outside Coral's own strip the strip's blocks are nothing: no room, no box, nothing for VoiceOver, no pixel.
    func testTheStripsBlocksDrawOnlyInTheStrip() throws {
        let home = PartNode(CoralBlock.stripButton.name, props: ["kind": .string("home"), "action": PartAction("strip.home").value])
        let tabs = PartNode(CoralBlock.stripTabs.name)
        for node in [home, tabs] {
            XCTAssertFalse(PartNodeView.draws(node, hasPicture: { _ in false }), node.type)
            // No image at all is nothing drawn too.
            guard let image = ImageRenderer(content: PartNodeView(node: node).frame(width: 200, height: 40)).cgImage else { continue }
            let bitmap = NSBitmapImageRep(cgImage: image)
            var drawn = false
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 { drawn = true }
            }
            XCTAssertFalse(drawn, "\(node.type) draws nothing outside the strip")
        }
    }

    // MARK: Presses

    func testOnlyTheShowingStripsOwnCopyGetsItsPresses() async throws {
        await scan()
        var pressed: [TabStripPiece.Press] = []
        var windows: [AnyHashable] = []
        let perform: (TabStripPiece.Press, AnyHashable) -> Void = { press, window in
            pressed.append(press)
            windows.append(window)
        }
        let new = PartAction("strip.new")
        // Not showing: nothing is taken, not even from Coral's own copies.
        XCTAssertFalse(TabStripPiece.run(new, view: TabStripPiece.id, copy: place.name, manager: manager, perform: perform))
        _ = try await show()
        for press in TabStripPiece.Press.allCases {
            XCTAssertTrue(TabStripPiece.run(PartAction(press.action), view: TabStripPiece.id, copy: place.name, manager: manager, perform: perform),
                          press.action)
            XCTAssertEqual(pressed.last, press)
        }
        XCTAssertEqual(Set(windows), [window.modWindowID], "in the window that holds the strip")
        pressed = []
        // The view's own copy, another block's copy, Running servers' list, another view: not taken.
        for (view, copy) in [(TabStripPiece.id, TabStripPiece.id), (TabStripPiece.id, "\(TabStripPiece.id).b.other"),
                             (TabStripPiece.id, "\(TabStripPiece.id).b._servers_1"), (ServersPiece.id, "\(ServersPiece.id).b._tabstrip_1"),
                             ("coral-tab-strip-edited", "coral-tab-strip-edited"), ("prs", "prs")] {
            XCTAssertFalse(TabStripPiece.run(new, view: view, copy: copy, manager: manager, perform: perform), copy)
        }
        // Nothing but the strip's own five: no tab is closed, no other action is widened.
        for name in ["tab.close", "tab.focus", "strip.tab", "strip.", "stripnew", "strip.new.more"] {
            XCTAssertFalse(TabStripPiece.run(PartAction(name, args: ["tab": .string("claude-1")]), view: TabStripPiece.id, copy: place.name,
                                             manager: manager, perform: perform), name)
        }
        XCTAssertTrue(pressed.isEmpty)
        // Gone: its copy ends, and its presses are not taken.
        TabStripPiece.hide(place, window: window.modWindowID, manager: manager)
        await manager.idle()
        XCTAssertNil(manager.tree(at: place))
        XCTAssertFalse(manager.drew(place, with: .object([:])))
        XCTAssertFalse(TabStripPiece.run(new, view: TabStripPiece.id, copy: place.name, manager: manager, perform: perform))
        // Without Coral's own mod loaded, nothing is taken either.
        let plain = PartsManager(folder: folder, client: manager.client)
        XCTAssertFalse(TabStripPiece.run(new, view: TabStripPiece.id, copy: place.name, manager: plain, perform: perform))
        plain.stop()
    }

    /// A person's copy of the file presses + and Overview: the presses go the way every view's does, where no `strip.*`
    /// action exists. Nothing opens; the same press from the strip's own copy is Coral's click.
    func testAPersonsCopyPressesNothing() async throws {
        let copy = folder.url.appendingPathComponent("mods/coral-tab-strip-edited")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let bundled = try XCTUnwrap(BundledMods.folder?.appendingPathComponent(TabStripPiece.id))
        try Data(contentsOf: bundled.appendingPathComponent("view.tsx")).write(to: copy.appendingPathComponent("view.tsx"))
        try #"{ "id": "coral-tab-strip-edited", "name": "Tab strip", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["tabbar"] }"#
            .write(to: copy.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        await scan()
        XCTAssertNotNil(manager.manifest(of: "coral-tab-strip-edited"))
        XCTAssertFalse(manager.isBundled("coral-tab-strip-edited"))
        var pressed: [TabStripPiece.Press] = []
        manager.runsAction = { [unowned self] action, view, copy in
            TabStripPiece.run(action, view: view, copy: copy, manager: manager) { press, _ in pressed.append(press) }
        }
        _ = try await show()
        manager.appeared("coral-tab-strip-edited", window: window.modWindowID)
        manager.setData(TabStripPiece.data(model), for: "coral-tab-strip-edited", project: model.selectedProjectID)
        await manager.idle()
        for name in ["strip.new", "strip.home", "strip.project"] {
            manager.receive(.action(PartAction(name)), from: "coral-tab-strip-edited", surface: model.selectedProjectID, window: window.modWindowID,
                            activation: .press)
        }
        await manager.idle()
        XCTAssertTrue(pressed.isEmpty, "only Coral's own file's presses are taken as Coral's clicks")
        XCTAssertTrue(window.ran.isEmpty, "nothing ran in the window: \(window.ran)")
        XCTAssertFalse(ui.composerShown)

        manager.receive(.action(PartAction("strip.new")), from: place.name, surface: model.selectedProjectID, window: window.modWindowID,
                        activation: .press)
        XCTAssertEqual(pressed, [.new])
    }

    /// Each press does what the native click does, with one code for both, and nothing for a button the strip doesn't
    /// show now.
    func testEachPressRunsTheNativeClick() throws {
        ui.stripHidden = []
        TabStripPiece.Press.more.run(actions: window.actions, ui: ui)
        XCTAssertNil(ui.topMenu, "no N more without tabs out of sight")
        TabStripPiece.Press.away.run(actions: window.actions, ui: ui)
        XCTAssertNil(ui.topMenu, "no put-away chip with nothing put away")

        TabStripPiece.Press.project.run(actions: window.actions, ui: ui)
        XCTAssertEqual(ui.topMenu, .switcher)
        XCTAssertEqual(ui.topMenuSelection, TopBar.projectRow(model))
        TabStripPiece.Press.project.run(actions: window.actions, ui: ui)
        XCTAssertNil(ui.topMenu, "a second press closes it")

        ui.stripHidden = [try XCTUnwrap(model.tabs.first { $0.projectID == model.selectedProjectID }).id]
        TabStripPiece.Press.more.run(actions: window.actions, ui: ui)
        XCTAssertEqual(ui.topMenu, .moreTabs)

        TabStripPiece.Press.new.run(actions: window.actions, ui: ui)
        XCTAssertTrue(ui.composerShown)
        XCTAssertNil(ui.topMenu, "+ closes what was open")
        TabStripPiece.Press.new.run(actions: window.actions, ui: ui)
        XCTAssertFalse(ui.composerShown)
    }

    // MARK: Native

    /// Release (no runner), a manager that doesn't load Coral's own, or a Debug run with `-TabStripFromFile 0`: the
    /// native strip. Coral's own piece has no switch of the person's and is not one of their mods.
    func testTheNativeStripShowsWhenTheFileIsNotLoaded() async throws {
        manager.loadsCoralsOwn = false
        await scan()
        XCTAssertNil(manager.manifest(of: TabStripPiece.id))
        XCTAssertFalse(TabStripPiece.runs(manager))
        XCTAssertFalse(BundledMods.isEnabled(TabStripPiece.id), "no setting turns it on or off")
        XCTAssertFalse(BundledMods.sources().contains { $0.id == TabStripPiece.id })
        XCTAssertTrue(BundledMods.sources(coralsOwn: true).contains { $0.id == TabStripPiece.id })
        XCTAssertTrue(PartFiles.coralsIDs.contains(TabStripPiece.id), "a person's folder can't take its id")
        XCTAssertTrue(RunnerLimits.isOwn("\(TabStripPiece.id).b._tabstrip_1"), "its copies use Coral's own places")
        manager.loadsCoralsOwn = true
        await scan()
        XCTAssertTrue(TabStripPiece.runs(manager))
    }

    // MARK: Not a layout's view

    /// The strip is no view a layout or a mod places: `yours.move`, `yours.show` and `yours.open` from a mod, a layout
    /// file naming it, `layout.set` and a move are refused with the reason.
    func testNoLayoutOrModPlacesIt() async throws {
        await scan()
        _ = try await show()
        let manifest = try PartManifest.read(Data(#"{ "id": "orrery", "name": "Orrery", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        let context = ModEffectContext(mod: "orrery", copy: "orrery", event: "go", activation: ModActivationGrant(.press), project: model.selectedProjectID,
                                       window: window.modWindowID, manifest: manifest, stale: false, answer: { _, _ in false })
        func run(_ name: String, _ args: [String: JSONValue]) -> ModEffect {
            ModEffect(kind: "run", args: ["name": .string(name), "args": .object(args)])
        }
        for (name, args) in [("yours.move", ["view": JSONValue.string(TabStripPiece.id), "slot": .string("pane")]),
                             ("yours.show", ["view": .string(TabStripPiece.id)]),
                             ("yours.open", ["view": .string(TabStripPiece.id), "as": .string("tab")])] {
            let outcome = manager.dispatch([run(name, args)], context)
            guard case .refused(let why)? = outcome.first else { return XCTFail("\(name): \(outcome)") }
            XCTAssertTrue(why.contains("Coral's own tab strip") || why.contains("only this mod's"), "\(name): \(why)")
        }
        XCTAssertTrue(window.ran.isEmpty, "\(window.ran)")

        let slotted = PartsMenu.crewLayout.replacingOccurrences(of: "crew-board", with: TabStripPiece.id)
        XCTAssertThrowsError(try CoralLayout.load(Data(slotted.utf8))) { error in
            XCTAssertTrue((error as? CoralLayout.LoadError)?.words.contains("Coral's own tab strip") == true, "\(error)")
        }
        XCTAssertNotNil(ui.setWholeLayout(slotted, by: nil), "layout.set refuses it")
        XCTAssertNil(ui.layout.slot(of: TabStripPiece.id))
        XCTAssertThrowsError(try ui.layout.moving(TabStripPiece.id, to: .pane))
        // And the strip still draws.
        XCTAssertNotNil(manager.tree(at: place))
    }

    // MARK: The runner's places

    /// Each window's strip is a copy of its own, in Coral's own places: three windows on tabs on top, each with its
    /// copy, its name and its presses, beside Running servers' open list.
    func testEachWindowsStripIsItsOwnCopy() async throws {
        await scan()
        let others = try [TestModWindow("w2", layout: .tabsOnTop), TestModWindow("w3", layout: .tabsOnTop)]
        let names = Set(([window!] + others).map { TabStripPiece.place(for: $0.ui).name })
        XCTAssertEqual(names.count, 3)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("\(TabStripPiece.id).b._tabstrip_") })
        for window in [window!] + others { _ = try await show(window) }
        let servers = ServersPiece.place(for: ui)
        ServersPiece.show(servers, window: window.modWindowID, data: ServersPiece.data(model, ui: ui, dark: false), project: model.selectedProjectID,
                          manager: manager)
        try await until { manager.tree(at: servers) != nil }
        for window in [window!] + others { XCTAssertNotNil(manager.tree(at: TabStripPiece.place(for: window.ui))) }

        // A press from one window's copy runs in that window only.
        var windows: [AnyHashable] = []
        XCTAssertTrue(TabStripPiece.run(PartAction("strip.home"), view: TabStripPiece.id, copy: TabStripPiece.place(for: others[1].ui).name,
                                        manager: manager) { _, window in windows.append(window) })
        XCTAssertEqual(windows, [others[1].modWindowID])
        ServersPiece.hide(servers, window: window.modWindowID, manager: manager)
        for window in [window!] + others { TabStripPiece.hide(TabStripPiece.place(for: window.ui), window: window.modWindowID, manager: manager) }
    }

    // MARK: Two views of one strip

    /// A layout switch with a fade shows the new strip before the old one goes: the copy stays until the last view of
    /// it goes, and only then is the window's serial let go, so a later strip is a copy of its own.
    func testTheCopyEndsWithTheLastViewOfIt() async throws {
        await scan()
        let first = place
        _ = try await show()
        // The new strip comes in, the old one fades out.
        TabStripPiece.show(first, window: window.modWindowID, project: model.selectedProjectID, manager: manager)
        TabStripPiece.hide(first, window: window.modWindowID, manager: manager)
        await manager.idle()
        XCTAssertNotNil(manager.tree(at: first), "the strip still showing keeps its copy")
        XCTAssertTrue(TabStripPiece.run(PartAction("strip.home"), view: TabStripPiece.id, copy: first.name, manager: manager) { _, _ in })
        XCTAssertEqual(place, first, "the same window, the same copy")
        // The last one goes.
        TabStripPiece.hide(first, window: window.modWindowID, manager: manager)
        await manager.idle()
        XCTAssertNil(manager.tree(at: first))
        XCTAssertFalse(TabStripPiece.run(PartAction("strip.home"), view: TabStripPiece.id, copy: first.name, manager: manager) { _, _ in })
        XCTAssertNotEqual(place, first, "a strip that shows later is a copy of its own")
        // One hide too many changes nothing.
        TabStripPiece.hide(first, window: window.modWindowID, manager: manager)
    }

    /// Running servers' list starts when many windows' strips hold their copies: each of Coral's own pieces has places
    /// of its own.
    func testStripsLeaveRunningServersItsPlaces() async throws {
        await scan()
        XCTAssertNotEqual(RunnerLimits.ownPiece("\(TabStripPiece.id).b._tabstrip_1"), RunnerLimits.ownPiece("\(ServersPiece.id).b._servers_1"))
        // The strip's own copy and one for each window fill its places, but the one an edit is tried in.
        let windows = try (0..<(RunnerLimits.ownPlaces - 2)).map { try TestModWindow("s\($0)", layout: .tabsOnTop) }
        for window in windows { _ = try await show(window) }
        let servers = ServersPiece.place(for: ui)
        ServersPiece.show(servers, window: window.modWindowID, data: ServersPiece.data(model, ui: ui, dark: false), project: model.selectedProjectID,
                          manager: manager)
        try await until { manager.tree(at: servers) != nil }
        ServersPiece.hide(servers, window: window.modWindowID, manager: manager)
        for window in windows { TabStripPiece.hide(TabStripPiece.place(for: window.ui), window: window.modWindowID, manager: manager) }
    }

    // MARK: The person's edited copy (P4.6 c)

    /// A copy of Coral's own file that shows each tab's branch after its title, as an agent writes it.
    private static let branchesView = """
    import { row } from "coral/primitives";
    import { StripTabs } from "coral/strip-tabs";
    import { StripButton } from "coral/strip-button";

    export function view(data: { tabs?: { id: string; branch: string }[] }) {
      const tabs = data.tabs ?? [];
      return row({ gap: 4 },
        StripButton({ key: "project", kind: "project" }),
        StripButton({ key: "home", kind: "home" }),
        StripTabs({ key: "tabs", extra: tabs.filter(t => t.branch).map(t => ({ id: t.id, text: t.branch })) }),
        StripButton({ key: "more", kind: "more" }),
        StripButton({ key: "away", kind: "away" }),
        StripButton({ key: "new", kind: "new", padding: { leading: 4 }, action: { action: "strip.new" } }));
    }
    """

    /// Writes `mods/coral-tab-strip-edited/` with `view` and loads it.
    private func edit(_ view: String = branchesView, reads: Bool = true) async throws -> URL {
        let copy = folder.url.appendingPathComponent("mods/\(TabStripPiece.editedID)")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try view.write(to: copy.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        let powers = reads ? #", "powers": { "reads": ["workspace"] }"# : ""
        try #"{ "id": "coral-tab-strip-edited", "name": "Tab strip", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["tabbar"]\#(powers) }"#
            .write(to: copy.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        await scan()
        return copy
    }

    private var editedPlace: PartPlace { TabStripPiece.edited.place(for: ui) }

    private func showEdited() async throws -> PartNode {
        let place = editedPlace
        TabStripPiece.show(place, of: TabStripPiece.edited, window: window.modWindowID,
                           data: TabStripPiece.data(for: TabStripPiece.edited, model: model, manager: manager),
                           project: model.selectedProjectID, manager: manager)
        try await until { manager.tree(at: place) != nil }
        return try XCTUnwrap(manager.tree(at: place))
    }

    /// What the file reads: the open project's tabs, each with its id, branch, agent and project, every word scrubbed
    /// and cut; no title, nothing a terminal shows. A status change is no new data.
    func testTheStripReadsTabsBranchesScrubbedAndCut() throws {
        guard case .object(let data) = TabStripPiece.data(model), case .array(let tabs)? = data["tabs"] else { return XCTFail("tabs") }
        let shown = model.shown(model.tabs.filter { $0.projectID == model.selectedProjectID })
        XCTAssertEqual(tabs.count, shown.count)
        for (value, tab) in zip(tabs, shown) {
            guard case .object(let item) = value else { return XCTFail("a tab is an object") }
            XCTAssertEqual(Set(item.keys), ["id", "branch", "agent", "project"], "no title, nothing from the terminal")
            XCTAssertEqual(item["id"]?.string, tab.id)
            XCTAssertEqual(item["branch"]?.string, tab.branch)
        }
        XCTAssertEqual(CoralsOwnPiece.clip("ghp_" + String(repeating: "a1B2", count: 10)).contains("a1B2a1B2a1B2"), false, "a token is masked")
        XCTAssertEqual(CoralsOwnPiece.clip(String(repeating: "x", count: 500)).count, 200)
        // A status change draws nothing anew.
        let before = TabStripPiece.data(model)
        let tab = try XCTUnwrap(shown.first)
        model.setStatus(tab.status == .working ? .done : .working, of: tab.id)
        XCTAssertEqual(TabStripPiece.data(model), before)
    }

    /// `extra` is the tabs block's one other input: each text scrubbed, on one line and cut; checked like any input.
    func testExtraIsCutAndScrubbed() {
        let token = "ghp_" + String(repeating: "a1B2", count: 10)
        let tabs = PartNode(CoralBlock.stripTabs.name, props: ["extra": .array([
            .object(["id": .string("a"), "text": .string("feature/" + String(repeating: "x", count: 100))]),
            .object(["id": .string("b"), "text": .string("line one\nline two")]),
            .object(["id": .string("c"), "text": .string(token)]),
            .object(["id": .string("a"), "text": .string("second for a")]),
            .object(["id": .string("d"), "text": .string("   ")]),
            .object(["text": .string("no id")]),
        ])])
        let row = PartNode("row", children: [tabs, PartNode(CoralBlock.stripButton.name, props: ["kind": .string("more")])])
        XCTAssertTrue(TabStripPiece.complete(row), "extra is the tabs' own input")
        let extra = TabStripPiece.extras(row)
        XCTAssertEqual(extra["a"]?.unicodeScalars.count, StripExtra.limit)
        XCTAssertTrue(extra["a"]?.hasPrefix("feature/") == true, "the first text for a tab wins")
        XCTAssertEqual(extra["b"], "line one line two")
        XCTAssertFalse(extra["c"]?.contains("a1B2a1B2a1B2") ?? true, "a secret is masked")
        XCTAssertNil(extra["d"])
        XCTAssertEqual(extra.count, 3)
        // Not a list: the block isn't the strip's.
        let bad = PartNode("row", children: [PartNode(CoralBlock.stripTabs.name, props: ["extra": .string("main")]),
                                             PartNode(CoralBlock.stripButton.name, props: ["kind": .string("more")])])
        XCTAssertFalse(TabStripPiece.complete(bad))
        // An ask's words on a tab are a lookalike: CoralKit's PartCheckTests.
    }

    /// The edited copy draws the strip: each tab's branch after its title, as data from the runner; its buttons are
    /// Coral's own clicks whatever it says; its places are the person's.
    func testAnEditedCopyDrawsTheStripWithEachBranch() async throws {
        _ = try await edit()
        XCTAssertTrue(TabStripPiece.edited.runs(manager))
        XCTAssertFalse(manager.isBundled(TabStripPiece.editedID))
        XCTAssertFalse(RunnerLimits.isOwn(TabStripPiece.editedID), "its places are the person's")
        // Its `strip.new` is no action Coral has: the check says so, and it loads.
        XCTAssertEqual(PartFiles.status(in: folder)?.parts[TabStripPiece.editedID]?.state, .loaded)
        let tree = try await showEdited()
        XCTAssertTrue(TabStripPiece.complete(tree))
        XCTAssertTrue(TabStripPiece.stands(editedPlace, manager: manager))
        let extra = TabStripPiece.extras(tree)
        for tab in model.shown(model.tabs.filter { $0.projectID == model.selectedProjectID }) where !tab.branch.isEmpty {
            XCTAssertEqual(extra[tab.id], tab.branch, tab.title)
        }
        XCTAssertFalse(extra.isEmpty)
        // Every button of the edited copy runs Coral's own click, + included though it names an action.
        XCTAssertTrue(TabStrip.pieces(tree, host: nil, ownFile: false).allSatisfy { $0.press == nil })
        XCTAssertNotNil(TabStrip.pieces(tree, host: nil).last?.press, "as Coral's own file's, it would press")
        TabStripPiece.hide(editedPlace, of: TabStripPiece.edited, window: window.modWindowID, manager: manager)
    }

    /// An edited copy's presses never run `strip.*`: its own gate is Coral's file's only, and every other view's press
    /// has no such action.
    func testAnEditedCopysPressesRunNothing() async throws {
        _ = try await edit()
        _ = try await showEdited()
        var pressed: [TabStripPiece.Press] = []
        manager.runsAction = { [unowned self] action, view, copy in
            TabStripPiece.run(action, view: view, copy: copy, manager: manager) { press, _ in pressed.append(press) }
        }
        for name in ["strip.new", "strip.home", "strip.project"] {
            manager.receive(.action(PartAction(name)), from: editedPlace.name, surface: model.selectedProjectID, window: window.modWindowID,
                            activation: .press)
        }
        await manager.idle()
        XCTAssertTrue(pressed.isEmpty)
        XCTAssertTrue(window.ran.isEmpty, "\(window.ran)")
        XCTAssertFalse(ui.composerShown)
        XCTAssertFalse(TabStripPiece.run(PartAction("strip.new"), view: TabStripPiece.editedID, copy: editedPlace.name, manager: manager) { _, _ in })
        TabStripPiece.hide(editedPlace, of: TabStripPiece.edited, window: window.modWindowID, manager: manager)
    }

    /// A copy that leaves out the tabs (or "N more") never stands for the strip: Coral's own shows.
    func testAnEditedCopyWithoutTheTabsFallsBackToCoralsOwn() async throws {
        _ = try await edit("""
        import { row } from "coral/primitives";
        import { StripButton } from "coral/strip-button";
        export function view() { return row({ gap: 4 }, StripButton({ key: "home", kind: "home" }), StripButton({ key: "more", kind: "more" })); }
        """)
        XCTAssertTrue(TabStripPiece.edited.runs(manager), "it loads")
        let tree = try await showEdited()
        XCTAssertFalse(TabStripPiece.complete(tree))
        XCTAssertFalse(TabStripPiece.stands(editedPlace, manager: manager))
        XCTAssertFalse(TabStripPiece.editedInUse(ui, model: model, manager: manager), "Coral's own strip shows, and no way back is offered")
        _ = try await show()
        XCTAssertTrue(TabStripPiece.stands(place, manager: manager), "Coral's own stands")
        TabStripPiece.hide(editedPlace, of: TabStripPiece.edited, window: window.modWindowID, manager: manager)
    }

    /// "Back to Coral's tab bar" sets the edited copy aside, never deletes it, and Coral's own draws the strip again;
    /// its Undo brings it back.
    func testBackToCoralsTabBarSetsTheCopyAside() async throws {
        let copy = try await edit()
        _ = try await showEdited()
        XCTAssertTrue(TabStripPiece.editedInUse(ui, model: model, manager: manager))
        XCTAssertTrue(ui.backToCoralsTabBar(model: model, parts: manager))
        XCTAssertEqual(window.toasts.last, "Back to Coral's tab bar", "said, with Undo")
        await manager.settle()
        await manager.idle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let aside = copy.deletingLastPathComponent().appendingPathComponent("\(TabStripPiece.editedID).previous")
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.appendingPathComponent("view.tsx").path), "set aside, not deleted")
        XCTAssertNil(manager.parts[TabStripPiece.editedID])
        XCTAssertFalse(TabStripPiece.edited.runs(manager))
        XCTAssertFalse(TabStripPiece.editedInUse(ui, model: model, manager: manager))
        XCTAssertNil(TabStripPiece.setEditedAside(manager: manager), "nothing more to set aside")
        XCTAssertFalse(ui.backToCoralsTabBar(model: model, parts: manager), "not offered with no copy in use")
        _ = ui.undoLastChange()
        await manager.settle()
        await manager.idle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("view.tsx").path))
        XCTAssertTrue(TabStripPiece.edited.runs(manager), "Undo brings it back")
    }

    /// The way home (⌃⌥⇧Esc) sets the edited strip aside with the layout, in one step whose Undo brings it back.
    func testTheResetKeySetsTheCopyAside() async throws {
        let copy = try await edit()
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertTrue(ui.resetToDefault(settings: settings, parts: manager))
        await manager.settle()
        await manager.idle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(TabStripPiece.edited.runs(manager))
        XCTAssertEqual(window.toasts.last, "Tab bar reset to default", "named for what it put back")
        // Its own Undo path brings the copy back.
        _ = ui.undoLastChange()
        await manager.settle()
        await manager.idle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("view.tsx").path))
        // With no copy, the reset says nothing of the tab bar.
        XCTAssertEqual(WorkspaceUI.resetToast(layout: true, shortcuts: true, tabBar: false), "Layout and shortcuts reset to default")
        XCTAssertEqual(WorkspaceUI.resetToast(layout: true, shortcuts: true, tabBar: true), "Layout, tab bar and shortcuts reset to default")
        XCTAssertEqual(WorkspaceUI.resetToast(layout: false, shortcuts: false, tabBar: false), "Layout and shortcuts are already the default")
    }

    /// The way home works on a copy that is broken too: it never depends on the copy loading.
    func testTheResetKeySetsABrokenCopyAside() async throws {
        let copy = try await edit("export function view( {")
        XCTAssertNotNil(manager.parts[TabStripPiece.editedID]?.problem)
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertTrue(ui.resetToDefault(settings: settings, parts: manager))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    /// Only an edited copy that declares `reads: ["workspace"]` is given the window's words (docs/39 section 2), and the
    /// card and the Mods line name it. Coral's own file gets nothing.
    func testTheWindowsWordsGoOnlyToACopyThatSaysItReadsThem() async throws {
        XCTAssertEqual(TabStripPiece.data(for: TabStripPiece.copies, model: model, manager: manager), .object([:]))
        _ = try await edit(reads: false)
        XCTAssertEqual(TabStripPiece.data(for: TabStripPiece.edited, model: model, manager: manager), .object(["tabs": .array([])]))
        _ = try await edit(reads: true)
        let given = TabStripPiece.data(for: TabStripPiece.edited, model: model, manager: manager)
        XCTAssertEqual(given, TabStripPiece.data(model))
        let manifest = try XCTUnwrap(manager.manifest(of: TabStripPiece.editedID))
        XCTAssertTrue(ModConsentText.rows(manifest, programs: [:]).contains { $0.text == "Sees your projects and tabs" })
        // Coral's own declare it, so a copy made from them keeps it.
        for id in [TabStripPiece.id, ServersPiece.id] {
            let bundled = try XCTUnwrap(BundledMods.folder?.appendingPathComponent("\(id)/mod.json"))
            XCTAssertTrue(try PartManifest.read(Data(contentsOf: bundled)).powers.reads.contains("workspace"), id)
        }
    }

    /// What an edited copy says after a title that could pass for the tab's state or an ask draws nothing there; its
    /// padding and gap are held to the strip's look.
    func testAnEditedCopyCantFakeAStateOrPushThePiecesAway() {
        let row = PartNode("row", props: ["gap": .number(80)], children: [
            PartNode(CoralBlock.stripTabs.name, props: ["padding": .object(["top": .number(30), "leading": .number(60)]), "extra": .array([
                .object(["id": .string("a"), "text": .string("🟠 needs you")]),
                .object(["id": .string("b"), "text": .string("✓ done")]),
                .object(["id": .string("c"), "text": .string("Allow?")]),
                .object(["id": .string("d"), "text": .string("feature/login")]),
            ])]),
            PartNode(CoralBlock.stripButton.name, props: ["kind": .string("more"), "padding": .object(["trailing": .number(200)])]),
        ])
        XCTAssertEqual(TabStripPiece.extras(row), ["d": "feature/login"])
        let edited = TabStrip.pieces(row, host: nil, ownFile: false)
        XCTAssertEqual(edited.map(\.padding), [SwiftUI.EdgeInsets(top: 0, leading: TabStrip.trustedSpace, bottom: 0, trailing: 0),
                                              SwiftUI.EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: TabStrip.trustedSpace)])
        XCTAssertEqual(TabStrip.pieces(row, host: nil).first?.padding.top, 30, "Coral's own file keeps its own")
        // The states the window titles a tab with are all among the words a text can't say.
        for status in [AgentStatus.needsYou, .working, .done, .idle] {
            XCTAssertNotNil(StripExtra.refusal("x " + status.sectionTitle.lowercased()), status.sectionTitle)
        }
    }
}
