import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.6 (b): Coral's own Running servers drawn from its bundled file by the real runner. The file's tree says what the
/// native list says (header, filter, empty line, groups, rows, buttons per state); only the bundled copy's presses run
/// as Coral's own clicks; a person's copy pressing `server.stop` stops nothing; and without the file the native list
/// shows. Each test has its own temp folder, a sample workspace and a stand-in window: nothing reads the person's own.
@MainActor
final class ServersPieceTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var window: TestModWindow!
    private var model: WorkspaceModel { window.model }
    private var ui: WorkspaceUI { window.ui }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ServersPiece-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Config", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        BundledMods.enabledOverride = { _ in false }
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        // The runner is the whole process's: what earlier classes left loaded would take places a full folder needs.
        for id in (await manager.client.stats())?.parts.keys.map({ $0 }) ?? [] { await manager.client.unload(part: id) }
        manager.loadsCoralsOwn = true
        window = try TestModWindow("w1")
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.resetRates()
        // A real server with Open and Stop, one stopped from here, one outside Coral and a mod's job.
        model.setServers([
            ServerItem(id: "claude-1:4000", port: ":4000", label: "vite dev", tabID: "claude-1", owner: "", pid: 4242),
            ServerItem(id: "claude-1:4100", port: ":4100", label: "next dev", tabID: "claude-1", owner: "", stopped: true),
        ], for: "claude-1")
        model.setOutsideServers(["web-app": [ServerItem(id: "out:8080", port: ":8080", label: "rails s", tabID: "", owner: "Cursor",
                                                        projectID: "web-app", pid: 777)]])
    }

    override func tearDown() async throws {
        BundledMods.enabledOverride = nil
        ModJobs.current = { [] }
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

    /// The window's list, open: its own copy held, shown and drawn.
    private var place: PartPlace { ServersPiece.place(for: ui) }

    private func open() async throws {
        ServersPiece.show(place, window: window.modWindowID, data: ServersPiece.data(model, ui: ui, dark: false), project: model.selectedProjectID,
                          manager: manager)
        try await until { manager.tree(at: place) != nil }
    }

    /// The file's tree for the list as it is now (or for `groups`), drawn by the runner in the window's own copy.
    private func drawn(_ groups: [ServerGroup]? = nil) async throws -> PartNode {
        var data = ServersPiece.data(model, ui: ui, dark: false)
        if let groups, case .object(var object) = data, case .object(var servers)? = object["servers"] {
            servers["groups"] = .array(groups.map(ServersPiece.group))
            object["servers"] = .object(servers)
            data = .object(object)
        }
        manager.setData(data, at: place, project: model.selectedProjectID)
        try await until { manager.drew(place, with: data) }
        return try XCTUnwrap(manager.tree(at: place))
    }

    /// What a row says and offers, read off the file's tree.
    private struct Row: Equatable {
        var port: String
        var line: String
        var dimmed: Bool
        var buttons: [String]
    }

    private struct Shown: Equatable {
        var chip: String
        var chipOn: Bool
        var empty: String?
        var groups: [String]
        var colors: [String]
        var rows: [Row]
    }

    private func read(_ tree: PartNode) throws -> Shown {
        let header = try XCTUnwrap(tree.children.first)
        XCTAssertEqual(header.type, "coral/header")
        XCTAssertEqual(header.text("title"), "Running servers")
        let chip = try XCTUnwrap(header.children.first)
        XCTAssertEqual(chip.type, "coral/filter-chip")
        let body = try XCTUnwrap(tree.children.dropFirst().first)
        if body.type == "coral/note" {
            return Shown(chip: chip.text("label") ?? "", chipOn: chip.flag("on"), empty: body.text("text"), groups: [], colors: [], rows: [])
        }
        var groups: [String] = [], colors: [String] = [], rows: [Row] = []
        for group in body.children {
            let title = try XCTUnwrap(group.children.first)
            XCTAssertEqual(title.type, "coral/project-title")
            groups.append(title.text("name") ?? "")
            colors.append(title.text("placeColor") ?? "")
            for row in group.children.dropFirst() {
                XCTAssertEqual(row.type, "coral/menu-row")
                let line = try XCTUnwrap(row.children.first)
                XCTAssertEqual(line.type, "coral/list-row")
                XCTAssertNil(row["selected"], "the lit row is Coral's to say")
                rows.append(Row(port: line.text("value") ?? "", line: line.text("label") ?? "", dimmed: line.number("opacity", in: 0...1) == 0.6,
                                buttons: row.children.dropFirst().map { $0.text("label") ?? "" }))
            }
        }
        return Shown(chip: chip.text("label") ?? "", chipOn: chip.flag("on"), empty: nil, groups: groups, colors: colors, rows: rows)
    }

    /// What the native list draws for the same groups (`ServersMenu`, `ServerRow`).
    private func native(_ given: [ServerGroup]? = nil) -> Shown {
        let groups = given ?? TopBar.serverGroups(model: model, ui: ui)
        let project = model.selectedProject?.name ?? ""
        var rows: [Row] = []
        for server in groups.flatMap(\.servers) {
            var buttons: [String] = []
            if server.job != nil {
                buttons = ["Stop"]
            } else if server.pid != nil || server.stopped {
                buttons = (server.stopped ? [] : ["Preview", "Open"]) + [server.stopped ? "Start" : "Stop"]
            }
            rows.append(Row(port: server.port, line: ServerRow.line(server), dimmed: server.stopped, buttons: buttons))
        }
        return Shown(chip: "\(project) only", chipOn: ui.serversThisProjectOnly,
                     empty: groups.isEmpty ? (ui.serversThisProjectOnly ? "Nothing running in \(project)" : "Nothing running") : nil,
                     groups: groups.map(\.project.name), colors: groups.map(\.project.color.hexText), rows: rows)
    }

    // MARK: The file

    func testTheFileLoadsFromTheBundleAndDrawsWhatTheNativeListDraws() async throws {
        await scan()
        XCTAssertTrue(manager.isBundled(ServersPiece.id), "Coral's own, from the app's bundle")
        XCTAssertNil(manager.parts[ServersPiece.id]?.problem)
        XCTAssertTrue(ServersPiece.runs(manager))
        let status = try XCTUnwrap(PartFiles.status(in: folder)?.parts[ServersPiece.id])
        XCTAssertEqual(status.warnings, 0, "the check has nothing to say about Coral's own file")
        try await open()

        // Every state of a row: a real server, one stopped from here, a sample row, one outside Coral, a mod's job.
        let all = try read(try await drawn())
        XCTAssertEqual(all, native())
        XCTAssertTrue(all.rows.contains { $0.buttons == ["Preview", "Open", "Stop"] })
        XCTAssertTrue(all.rows.contains { $0.buttons == ["Start"] && $0.dimmed && $0.line.hasSuffix("· stopped") })
        XCTAssertTrue(all.rows.contains { $0.buttons.isEmpty })
        XCTAssertTrue(all.rows.contains { $0.line == "rails s · started in Cursor" && $0.buttons == ["Preview", "Open", "Stop"] })
        // A mod's job (the sample projects have no folder for one to run in): its Stop alone.
        let jobs = [ServerGroup(project: try XCTUnwrap(model.projects.first),
                                servers: [ServerItem(id: "job-1", port: "job", label: "serve", tabID: "", owner: "PR board", job: "job-1")])]
        let job = try read(try await drawn(jobs))
        XCTAssertEqual(job, native(jobs))
        XCTAssertEqual(job.rows, [Row(port: "job", line: "serve · started by PR board", dimmed: false, buttons: ["Stop"])])
        // The rows' keys are the ids ↑ ↓ and ↵ walk, in the same order: the lit row is drawn from them.
        let current = try await drawn()
        XCTAssertEqual(ServersPiece.rowKeys(current), TopBar.rows(for: .servers, model: model, ui: ui))

        // The filter follows the data.
        ui.serversThisProjectOnly = true
        ui.topMenuSelection = 0
        let only = try read(try await drawn())
        XCTAssertEqual(only, native())
        XCTAssertTrue(only.chipOn)
        XCTAssertEqual(only.groups, ["core-api"])

        // Nothing running: the empty line, with and without the filter.
        let emptyHere = try read(try await drawn([]))
        XCTAssertEqual(emptyHere, native([]))
        XCTAssertEqual(emptyHere.empty, "Nothing running in core-api")
        ui.serversThisProjectOnly = false
        let everywhere = try read(try await drawn([]))
        XCTAssertEqual(everywhere, native([]))
        XCTAssertEqual(everywhere.empty, "Nothing running")
    }

    /// Words from a process are scrubbed and cut before the file sees them.
    func testTheFileReadsScrubbedAndClippedWords() {
        let long = String(repeating: "x", count: 500)
        guard case .object(let server) = ServersPiece.server(ServerItem(id: "a", port: ":1", label: long, tabID: "t", owner: "o")) else {
            return XCTFail("a server is an object")
        }
        XCTAssertEqual(server["label"]?.string?.count, 200)
        XCTAssertEqual(server["kind"]?.string, "tab")
        XCTAssertEqual(server["controls"], .bool(false))
    }

    // MARK: Presses

    func testOnlyTheOpenListsOwnCopyGetsTheDirectPresses() async throws {
        await scan()
        var pressed: [ServersPiece.Press] = []
        var windows: [AnyHashable] = []
        let perform: (ServersPiece.Press, AnyHashable, Bool) -> Void = { press, window, asks in
            XCTAssertFalse(asks, "Coral's own file's presses are Coral's own clicks")
            pressed.append(press)
            windows.append(window)
        }
        let presses: [(PartAction, ServersPiece.Press)] = [
            (PartAction("server.open", args: ["server": .string("s")]), .open("s")),
            (PartAction("server.stop", args: ["server": .string("s")]), .stop("s")),
            (PartAction("server.start", args: ["server": .string("s")]), .start("s")),
            (PartAction("servers.row", args: ["server": .string("s")]), .row("s")),
            (PartAction("servers.filter"), .filter),
        ]
        // Closed: nothing is taken, not even from Coral's own copies.
        XCTAssertFalse(ServersPiece.run(presses[1].0, view: ServersPiece.id, copy: place.name, manager: manager, perform: perform))
        try await open()
        for (action, press) in presses {
            XCTAssertTrue(ServersPiece.run(action, view: ServersPiece.id, copy: place.name, manager: manager, perform: perform), action.action)
            XCTAssertEqual(pressed.last, press)
        }
        XCTAssertEqual(Set(windows), [window.modWindowID], "in the window that holds the list")
        pressed = []
        // The view's own copy (what a slot or a pane would show), another block's copy, another view: not taken.
        for (view, copy) in [(ServersPiece.id, ServersPiece.id), (ServersPiece.id, "\(ServersPiece.id).b.other"),
                             ("coral-servers-edited", "coral-servers-edited"), ("prs", "prs")] {
            XCTAssertFalse(ServersPiece.run(presses[1].0, view: view, copy: copy, manager: manager, perform: perform), copy)
        }
        XCTAssertFalse(ServersPiece.run(PartAction("tab.close", args: ["tab": .string("claude-1")]), view: ServersPiece.id, copy: place.name,
                                        manager: manager, perform: perform))
        XCTAssertFalse(ServersPiece.run(PartAction("server.stop"), view: ServersPiece.id, copy: place.name, manager: manager, perform: perform),
                       "a stop names its server")
        XCTAssertTrue(pressed.isEmpty)
        // Closed again: its copy ends with its data, and its presses are not taken.
        ServersPiece.hide(place, window: window.modWindowID, manager: manager)
        await manager.idle()
        XCTAssertNil(manager.tree(at: place))
        XCTAssertFalse(manager.drew(place, with: ServersPiece.data(model, ui: ui, dark: false)))
        XCTAssertFalse(ServersPiece.run(presses[1].0, view: ServersPiece.id, copy: place.name, manager: manager, perform: perform))
        // Without Coral's own mod loaded, nothing is taken either.
        let plain = PartsManager(folder: folder, client: manager.client)
        XCTAssertFalse(ServersPiece.run(presses[1].0, view: ServersPiece.id, copy: place.name, manager: plain, perform: perform))
        plain.stop()
    }

    /// A person's copy of the file (step (c) makes it `servers-edited`) presses Stop: the press goes the way every
    /// view's does, where `server.stop` never runs (docs/39 section 3.2). Nothing stops and nothing asks.
    func testAPersonsCopyPressingStopStopsNothing() async throws {
        let copy = folder.url.appendingPathComponent("mods/coral-servers-edited")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let bundled = try XCTUnwrap(BundledMods.folder?.appendingPathComponent(ServersPiece.id))
        try Data(contentsOf: bundled.appendingPathComponent("view.tsx")).write(to: copy.appendingPathComponent("view.tsx"))
        try #"{ "id": "coral-servers-edited", "name": "Running servers", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["topbar"] }"#
            .write(to: copy.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        await scan()
        XCTAssertNotNil(manager.manifest(of: "coral-servers-edited"))
        XCTAssertFalse(manager.isBundled("coral-servers-edited"))
        var pressed: [ServersPiece.Press] = []
        manager.runsAction = { [unowned self] action, view, copy in
            ServersPiece.run(action, view: view, copy: copy, manager: manager) { press, _, _ in pressed.append(press) }
        }
        try await open()
        manager.appeared("coral-servers-edited", window: window.modWindowID)
        manager.setData(ServersPiece.data(model, ui: ui, dark: false), for: "coral-servers-edited", project: "core-api")
        await manager.idle()
        let stop = PartSignal.action(PartAction("server.stop", args: ["server": .string("claude-1:4000")]))
        manager.receive(stop, from: "coral-servers-edited", surface: "core-api", window: window.modWindowID, activation: .press)
        manager.receive(.action(PartAction("server.start", args: ["server": .string("claude-1:4100")])), from: "coral-servers-edited",
                        surface: "core-api", window: window.modWindowID, activation: .press)
        await manager.idle()
        XCTAssertTrue(pressed.isEmpty, "only Coral's own file's presses are taken as Coral's clicks")
        XCTAssertTrue(window.ran.isEmpty, "nothing ran in the window: \(window.ran)")
        XCTAssertNil(ModActionAsks.shared.asking, "and nothing asks: a stop from a view never runs")
        let server = TopBar.serverGroups(model: model, ui: ui).flatMap(\.servers).first { $0.id == "claude-1:4000" }
        XCTAssertEqual(server?.stopped, false)

        // The same press from the open list's own copy is Coral's click.
        manager.receive(stop, from: place.name, surface: "core-api", window: window.modWindowID, activation: .press)
        XCTAssertEqual(pressed, [.stop("claude-1:4000")])
    }

    // MARK: Native

    /// Release (no runner), a manager that doesn't load Coral's own, or a Debug run with `-ServersFromFile 0`: the
    /// native list. Coral's own piece has no switch of the person's and is not one of their mods.
    func testTheNativeListShowsWhenTheFileIsNotLoaded() async throws {
        manager.loadsCoralsOwn = false
        await scan()
        XCTAssertNil(manager.manifest(of: ServersPiece.id))
        XCTAssertFalse(ServersPiece.runs(manager))
        XCTAssertFalse(BundledMods.isEnabled(ServersPiece.id), "no setting turns it on or off")
        XCTAssertFalse(BundledMods.sources().contains { $0.id == ServersPiece.id })
        XCTAssertTrue(BundledMods.sources(coralsOwn: true).contains { $0.id == ServersPiece.id })
        XCTAssertTrue(PartFiles.coralsIDs.contains(ServersPiece.id), "a person's folder can't take its id")
        manager.loadsCoralsOwn = true
        await scan()
        XCTAssertTrue(ServersPiece.runs(manager))
    }

    // MARK: Not a layout's view

    /// Coral's own list is no view a layout or a mod places: `yours.move`, `yours.show` and `yours.open` from a mod, a
    /// layout file naming it, `layout.set` and a move are refused with the reason, and the open list keeps drawing
    /// its live data meanwhile.
    func testNoLayoutOrModPlacesIt() async throws {
        await scan()
        try await open()
        let manifest = try PartManifest.read(Data(#"{ "id": "orrery", "name": "Orrery", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        let context = ModEffectContext(mod: "orrery", copy: "orrery", event: "go", activation: ModActivationGrant(.press), project: "core-api",
                                       window: window.modWindowID, manifest: manifest, stale: false, answer: { _, _ in false })
        func run(_ name: String, _ args: [String: JSONValue]) -> ModEffect {
            ModEffect(kind: "run", args: ["name": .string(name), "args": .object(args)])
        }
        for (name, args) in [("yours.move", ["view": JSONValue.string(ServersPiece.id), "slot": .string("pane")]),
                             ("yours.show", ["view": .string(ServersPiece.id)]),
                             ("yours.open", ["view": .string(ServersPiece.id), "as": .string("floating")])] {
            let outcome = manager.dispatch([run(name, args)], context)
            guard case .refused(let why)? = outcome.first else { return XCTFail("\(name): \(outcome)") }
            XCTAssertTrue(why.contains("Coral's own Running servers") || why.contains("only this mod's"), "\(name): \(why)")
        }
        XCTAssertTrue(window.ran.isEmpty, "\(window.ran)")

        // A layout file naming it, in a slot or as a block of the tree.
        let slotted = PartsMenu.crewLayout.replacingOccurrences(of: "crew-board", with: ServersPiece.id)
        XCTAssertThrowsError(try CoralLayout.load(Data(slotted.utf8))) { error in
            XCTAssertTrue((error as? CoralLayout.LoadError)?.words.contains("Coral's own Running servers") == true, "\(error)")
        }
        XCTAssertNotNil(ui.setWholeLayout(slotted, by: nil), "layout.set refuses it")
        XCTAssertNil(ui.layout.slot(of: ServersPiece.id))
        XCTAssertThrowsError(try ui.layout.moving(ServersPiece.id, to: .pane))

        // The open list still draws from the live data.
        model.setServers([ServerItem(id: "claude-1:4200", port: ":4200", label: "astro dev", tabID: "claude-1", owner: "", pid: 4343)], for: "claude-1")
        let live = try read(try await drawn())
        XCTAssertEqual(live, native())
        XCTAssertTrue(live.rows.contains { $0.port == ":4200" })
    }

    // MARK: The runner's places

    /// Coral's own pieces take none of the person's places nor the edit's spare one: a full folder with GitHub on loads
    /// as it would without them, an edit is still tried, and the list's copy still starts.
    func testCoralsOwnPiecesTakeNoneOfThePersonsPlaces() async throws {
        BundledMods.enabledOverride = { $0 == "github" }
        let count = PartsManager.limit
        for i in 0..<count {
            let mod = folder.url.appendingPathComponent("mods/m\(i)")
            try FileManager.default.createDirectory(at: mod, withIntermediateDirectories: true)
            try #"{ "id": "m\#(i)", "name": "M \#(i)", "kind": "mod", "version": "1.0.0", "api": 1 }"#
                .write(to: mod.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
            try #"import { text } from "coral/primitives"; export function view() { return text("one"); }"#
                .write(to: mod.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        }
        await scan()
        XCTAssertTrue(manager.isBundled("github"), "\(String(describing: manager.parts["github"]?.problem))")
        XCTAssertTrue(manager.isBundled(ServersPiece.id))
        let persons = manager.parts.keys.filter { $0.hasPrefix("m") && manager.parts[$0]?.problem == nil }
        // GitHub, the person's to turn on, takes one of their places; Coral's own pieces take none.
        XCTAssertEqual(persons.count, count - 1)
        XCTAssertEqual(manager.parts.count, count - 1 + 1 + RunnerLimits.coralsOwn.count)

        // An edit of one is tried in the spare place and takes over.
        let edited = try XCTUnwrap(persons.sorted().first)
        try #"import { text } from "coral/primitives"; export function view() { return text("two"); }"#
            .write(to: folder.url.appendingPathComponent("mods/\(edited)/view.js"), atomically: true, encoding: .utf8)
        await scan()
        XCTAssertNil(manager.parts[edited]?.problem, "\(String(describing: manager.parts[edited]?.problem))")
        XCTAssertEqual(manager.parts[edited]?.tree?.text("text"), "two")

        // The list's own copy starts in Coral's own places.
        try await open()
        XCTAssertNotNil(manager.tree(at: place))
        ServersPiece.hide(place, window: window.modWindowID, manager: manager)
        for i in 0..<count { await manager.client.unload(part: "m\(i)") }
    }

    // MARK: The person's edited copy (P4.6 c)

    /// `mods/coral-servers-edited/`: a copy of Coral's own file. The list is drawn from it; its rows and filter are
    /// Coral's own clicks; its Stop, Start and Open only put up Coral's own card naming the server, and run only on the
    /// person's yes there. Never without the card.
    func testAnEditedCopysStopRunsOnlyOnTheCardsYes() async throws {
        let copy = folder.url.appendingPathComponent("mods/\(ServersPiece.editedID)")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let bundled = try XCTUnwrap(BundledMods.folder?.appendingPathComponent(ServersPiece.id))
        try Data(contentsOf: bundled.appendingPathComponent("view.tsx")).write(to: copy.appendingPathComponent("view.tsx"))
        try #"{ "id": "coral-servers-edited", "name": "My servers", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["topbar"] }"#
            .write(to: copy.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        await scan()
        XCTAssertTrue(ServersPiece.edited.runs(manager), "the person's copy runs")
        XCTAssertTrue(ServersPiece.source(manager) === ServersPiece.edited, "the list is drawn from it")
        XCTAssertFalse(RunnerLimits.isOwn(ServersPiece.editedID), "its places are the person's")
        let place = ServersPiece.place(for: ui, of: ServersPiece.edited)
        ServersPiece.show(place, of: ServersPiece.edited, window: window.modWindowID, data: ServersPiece.data(model, ui: ui, dark: false),
                          project: model.selectedProjectID, manager: manager)
        try await until { manager.tree(at: place) != nil }

        // Its presses are taken, marked as the edited copy's; Coral's own file's gate never takes them.
        var taken: [(ServersPiece.Press, Bool)] = []
        let stop = PartAction("server.stop", args: ["server": .string("claude-1:4000")])
        XCTAssertTrue(ServersPiece.run(stop, view: ServersPiece.editedID, copy: place.name, manager: manager) { taken.append(($0, $2)) })
        XCTAssertEqual(taken.map(\.0), [.stop("claude-1:4000")])
        XCTAssertEqual(taken.map(\.1), [true])
        XCTAssertFalse(ServersPiece.run(stop, view: ServersPiece.id, copy: place.name, manager: manager) { _, _, _ in XCTFail() })

        // Stop: Coral's card, naming the server; nothing runs until the person's yes.
        let asks = ModActionAsks.shared
        asks.reset()
        defer { asks.reset() }
        let card = window.modWindowID
        XCTAssertTrue(ServersPiece.perform(.stop("claude-1:4000"), actions: window.actions, ui: ui, window: card, asks: true, manager: manager))
        let ask = try XCTUnwrap(asks.asking(in: card))
        XCTAssertEqual(ask.title, "Mod “My servers” wants to stop :4000")
        XCTAssertEqual(ask.verb, "Stop")
        XCTAssertTrue(window.ran.isEmpty, "nothing ran before the yes: \(window.ran)")
        // A yes before the card arms does nothing; after it, the stop runs.
        asks.answer(confirm: true, by: .key, in: card)
        XCTAssertTrue(window.ran.isEmpty)
        asks.appeared(ask.id)
        asks.now = { Date().addingTimeInterval(5) }
        defer { asks.now = { Date() } }
        asks.answer(confirm: true, by: .key, in: card)
        XCTAssertEqual(window.ran, [.serverStop("claude-1:4000")])

        // Start and Open ask too; Cancel runs nothing.
        for (press, verb) in [(ServersPiece.Press.start("claude-1:4100"), "Start"), (.open("claude-1:4000"), "Open")] {
            asks.reset()
            XCTAssertTrue(ServersPiece.perform(press, actions: window.actions, ui: ui, window: card, asks: true, manager: manager))
            XCTAssertEqual(asks.asking(in: card)?.verb, verb)
            asks.answer(confirm: false, by: .click, in: card)
        }
        XCTAssertEqual(window.ran, [.serverStop("claude-1:4000")], "Cancel ran nothing")
        // A row and the filter are the list's own clicks, with no card.
        asks.reset()
        XCTAssertNil(ServersPiece.ask(.row("claude-1:4000"), model: model, ui: ui, window: card, manager: manager))
        XCTAssertNil(ServersPiece.ask(.filter, model: model, ui: ui, window: card, manager: manager))
        ServersPiece.perform(.filter, actions: window.actions, ui: ui, window: card, asks: true, manager: manager)
        XCTAssertTrue(ui.serversThisProjectOnly)
        XCTAssertNil(asks.asking(in: card))
        // A server the list no longer has: no card, nothing runs.
        XCTAssertFalse(ServersPiece.perform(.stop("gone:1"), actions: window.actions, ui: ui, window: card, asks: true, manager: manager))
        ServersPiece.hide(place, of: ServersPiece.edited, window: window.modWindowID, manager: manager)
    }
}
