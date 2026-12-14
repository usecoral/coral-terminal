import Darwin
import XCTest
@testable import CoralTerminal

/// L9 (docs/36 §10.6): layouts as files of any name. Coral's own is always in the list
/// and never written; `layout.json` names the one in use; a switch is one step back; the list shows a layout before
/// it is kept; a layout from someone else asks once. Every test uses its own temp folder, never the person's.
@MainActor
final class LayoutListTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var toasts: [Toast] = []
    private var said: [String] = []

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "layouts.XXXXXX").utf8CString)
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

    private func make(_ store: YoursLayout) throws -> (ui: WorkspaceUI, model: WorkspaceModel) {
        let suite = "LayoutListTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: store.shown)
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.yoursLayout = store
        ui.announce = { [weak self] in self?.said.append($0) }
        ui.toastSink = { [weak self, weak model] in
            self?.toasts.append($0)
            model?.actions.showToast($0)
        }
        return (ui, model)
    }

    private var layouts: URL { folder.url.appendingPathComponent("layouts", isDirectory: true) }

    private func text(_ name: String) throws -> String {
        try String(contentsOf: layouts.appendingPathComponent(name), encoding: .utf8)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: layouts.appendingPathComponent(name).path)
    }

    /// Coral's own with a view in its strip, and what a file may say of itself.
    private func file(title: String? = nil, author: String? = nil, view: String = "deploys") throws -> String {
        var layout = try CoralLayout.coral.moving(view, to: .statusbar)
        layout.title = title
        layout.author = author
        return layout.fileText
    }

    private func put(_ name: String, _ text: String) throws {
        _ = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        try text.write(to: layouts.appendingPathComponent("\(name).json"), atomically: true, encoding: .utf8)
    }

    private func refusal(_ json: String) -> String? {
        do {
            _ = try CoralLayout.load(Data(json.utf8))
            return nil
        } catch {
            return (error as? CoralLayout.LoadError)?.words
        }
    }

    // MARK: What a layout says of itself

    func testALayoutIsCalledByItsTitleHeldAsAChipsWordsAre() throws {
        XCTAssertEqual(LayoutEntry.title(said: "Crew Board", name: "crew-board"), "Crew Board")
        XCTAssertEqual(LayoutEntry.title(said: nil, name: "crew-board"), "crew-board")
        XCTAssertEqual(LayoutEntry.title(said: "  ", name: "crew-board"), "crew-board")
        // One plain line, cut to what a chip holds, with nothing hidden in it.
        XCTAssertEqual(LayoutEntry.title(said: "Crew\nBoard\u{202E}", name: "x"), "Crew Board")
        XCTAssertEqual(LayoutEntry.title(said: String(repeating: "a", count: 90), name: "x").count, 40)
        // None of the words of Coral's asks, and never Coral's own name: the file's name stands in, then "Layout".
        XCTAssertNil(YoursChipModel.words("Allow"))
        XCTAssertEqual(LayoutEntry.title(said: "Allow", name: "crew-board"), "crew-board")
        XCTAssertEqual(LayoutEntry.title(said: "Allow", name: "allow"), "Layout")
        XCTAssertEqual(LayoutEntry.title(said: "coral", name: "reef"), "reef")
        XCTAssertEqual(LayoutEntry.title(said: "Coral", name: "coral"), "Layout")
        // Nor anything that reads as Coral's name or as the list's own words, lookalike letters included; and no
        // commas, which would read aloud as the list's own fields.
        for words in ["\u{0421}oral", "Coral.", "Coral (default)", "Reviewed by Coral", "Coral's own", "Made here", "From a file",
                      "Crew, Coral's own, on now", "C\u{043E}ral Team"] {
            XCTAssertEqual(LayoutEntry.title(said: words, name: "reef"), "reef", words)
        }
        XCTAssertEqual(LayoutEntry.title(said: "Crew, Board: \"night\"", name: "x"), "Crew Board night")
        XCTAssertEqual(LayoutEntry.title(said: "a\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}", name: "x"), "x", "a stack of marks is no name")
        // A file Coral itself named after its own may say so; any other file's name is held as a title is.
        XCTAssertEqual(LayoutEntry.title(said: nil, name: "coral-edited"), "coral-edited")
        XCTAssertEqual(LayoutEntry.title(said: nil, name: "tabs-on-top-edited-3"), "tabs-on-top-edited-3")
        XCTAssertEqual(LayoutEntry.title(said: nil, name: "coral-official"), "Layout")

        var layout = try CoralLayout.load(Data(try file(title: "Cockpit", author: "mira").utf8))
        layout.name = "cockpit"
        XCTAssertEqual(LayoutEntry(layout, added: false), LayoutEntry(name: "cockpit", title: "Cockpit", by: "@mira", fromOutside: true))
        layout.author = nil
        XCTAssertEqual(LayoutEntry(layout, added: false).by, "Made here")
        XCTAssertFalse(LayoutEntry(layout, added: false).fromOutside)
        XCTAssertEqual(LayoutEntry(layout, added: true).by, "From a file")
        XCTAssertTrue(LayoutEntry(layout, added: true).fromOutside)
        XCTAssertEqual(LayoutEntry.own, LayoutEntry(name: nil, title: "Coral", by: "Coral's own", fromOutside: false))
        // A toast and VoiceOver say who made one that isn't the person's own.
        XCTAssertEqual(LayoutEntry(name: "cockpit", title: "Cockpit", by: "@mira", fromOutside: true).named, "Cockpit by @mira")
        XCTAssertEqual(LayoutEntry(name: "added", title: "Cockpit", by: "From a file", fromOutside: true).named, "Cockpit, from a file")
        XCTAssertEqual(LayoutEntry(name: "mine", title: "Mine", by: "Made here", fromOutside: false).named, "Mine")
        XCTAssertEqual(LayoutEntry.own.named, "Coral")
        XCTAssertEqual(LayoutEntry.numbered("My layout", name: "my-layout", base: "my-layout"), "My layout")
        XCTAssertEqual(LayoutEntry.numbered("My layout", name: "my-layout-3", base: "my-layout"), "My layout 3")
    }

    func testTheFileSaysTitleAuthorAndWhatItWasCopiedFromAndEachIsHeld() throws {
        var layout = try CoralLayout.coral.moving("deploys", to: .statusbar)
        layout.title = "Crew \"Board\""
        layout.author = "mira_k-9"
        layout.clonedFrom = "coral"
        let text = layout.fileText
        XCTAssertTrue(text.contains(#""title": "Crew \"Board\"", "author": "mira_k-9", "cloned_from": "coral""#), text)
        XCTAssertEqual(try CoralLayout.load(Data(text.utf8)), layout)
        // A layout that says none of them writes none of them.
        XCTAssertFalse(CoralLayout.coral.fileText.contains("title"))

        func with(_ more: String) -> String {
            CoralLayout.coral.fileText.replacingOccurrences(of: #""api": 1"#, with: #""api": 1, \#(more)"#)
        }
        XCTAssertNil(refusal(with(#""author": "mira""#)))
        for handle in ["coral", "Coral", "CORAL-HQ", "usecoral", "coral-terminal", "coral_hq", "Coral-Team", "c-o-r-a-l", "the_coral9",
                       "mi ra", "@mira", "", "mira/x", "-mira", String(repeating: "a", count: 40), "mïra"] {
            XCTAssertEqual(refusal(with(#""author": "\#(handle)""#)),
                           "author is a handle: letters, digits, - and _, 39 at most, and not Coral's own", handle)
        }
        XCTAssertEqual(refusal(with(#""title": "\#(String(repeating: "a", count: 201))""#)), "title is longer than 200 characters")
        XCTAssertEqual(refusal(with(#""cloned_from": "../coral""#)),
                       "cloned_from is a layout's file name: lowercase letters, digits and dashes")
        XCTAssertTrue(refusal(with(#""title": 3"#))?.hasPrefix("not a layout this Coral reads") == true)
        XCTAssertTrue(refusal(with(#""preview": "shot.png""#))?.contains(#""preview" is not something a layout with api 1 says"#) == true)
    }

    // MARK: The list

    func testTheListIsCoralsOwnThenMadeHereThenOtherPeoples() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("zeta", try file(title: "Zeta"))
        try put("beta", try file())
        try put("alpha", try file(title: "Alpha", author: "mira"))
        try put("broken", "{ not a layout")
        try put("Not-A-Name", try file(title: "Hidden"))
        store.follow()
        XCTAssertEqual(store.entries.map(\.title), ["Coral", "beta", "Zeta", "Alpha"])
        XCTAssertEqual(store.entries.map(\.by), ["Coral's own", "Made here", "Made here", "@mira"])
        XCTAssertEqual(store.entries.map(\.name), [nil, "beta", "zeta", "alpha"])
        XCTAssertNotNil(store.problems["broken"], "one that never loaded is not in the list: its reason is beside it")
        XCTAssertTrue(try text("broken.error").hasPrefix("error: layout: "))
        XCTAssertNotNil(store.problems["Not-A-Name"], "a file whose name is no layout's is not read, and says why")
        XCTAssertFalse(store.entries.contains { $0.title == "Hidden" })
        XCTAssertEqual(store.chosenEntry, .own)
        XCTAssertNil(store.layout(named: "broken"))
        XCTAssertEqual(store.layout(named: nil), .coral)

        // The reason goes with the file it was beside.
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("broken.json"))
        store.follow()
        XCTAssertFalse(exists("broken.error"))
        XCTAssertNil(store.problems["broken"])
    }

    /// P4.3's done-when, from the folder: a file an agent wrote without needs you, search, or a way to switch agents
    /// and projects never loads. It is said beside the file and in the list's problems in the check's own words, and
    /// the window keeps Coral's own.
    func testAFileWithoutWhatAlwaysShowsIsRefusedFromTheFolder() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        func without(_ elements: [String]) throws -> String {
            var text = try file(title: "Bare")
            for element in elements {
                let quoted = NSRegularExpression.escapedPattern(for: "\"\(element)\"")
                text = text.replacingOccurrences(of: #",\s*"# + quoted + "|" + quoted + #"\s*,?"#, with: "",
                                                 options: .regularExpression)
            }
            XCTAssertFalse(elements.contains { text.contains($0) }, "the file still has \(elements)")
            return text
        }
        let cases: [(name: String, file: String, required: CoralLayout.Required)] = [
            ("no-needs", try without(["coral/needs-you"]), .needsYou),
            ("no-search", try without(["coral/search"]), .search),
            ("no-switching", try without(["coral/tabs", "coral/projects"]), .switching),
        ]
        for (name, text, _) in cases { try put(name, text) }
        store.follow()
        for (name, _, required) in cases {
            let words = CoralLayout.LoadError.missing(required).words
            XCTAssertEqual(store.problems[name], words, name)
            XCTAssertEqual(try text("\(name).error"), "error: layout: \(words)\n", name)
            XCTAssertTrue(words.contains(required.element), "the words say what to put back: \(words)")
        }
        XCTAssertEqual(store.entries, [.own], "none of them is a layout the window can show")
    }

    /// G2's Pull Requests: an agent wrote `layouts/Pull-Requests.json` and named it in `layout.json`; the file was
    /// never read and the window showed Coral's own with no word anywhere. A name no layout can have is said beside
    /// the file, as a refused one is, and `layout.json` naming it is followed so the window says it didn't load.
    func testAFileNamedAsNoLayoutSaysWhy() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("Pull-Requests", try file(title: "Pull-Requests"))
        store.follow()
        let words = "its file's name is no layout's: lowercase letters, digits and dashes, up to 40. Name it pull-requests.json, and pull-requests in layout.json"
        XCTAssertEqual(store.problems["Pull-Requests"], words)
        XCTAssertEqual(try text("Pull-Requests.error"), "error: layout: \(words)\n")
        XCTAssertEqual(store.entries, [.own])

        // `layout.json` naming it is followed, and the window has what it needs to say it didn't load.
        XCTAssertEqual(LayoutFile.decode(Data(#"{ "api": 1, "layout": "Pull-Requests" }"#.utf8)), .named("Pull-Requests"))
        XCTAssertNil(LayoutFile.decode(Data(#"{ "api": 1, "layout": "../x" }"#.utf8)))
        XCTAssertNil(LayoutFile.decode(Data(#"{ "api": 1, "layout": ".hidden" }"#.utf8)))
        XCTAssertFalse(store.chosenDidNotLoad)
        store.follow(chosen: "Pull-Requests")
        XCTAssertTrue(store.chosenDidNotLoad)
        XCTAssertEqual(store.shown, .coral)
        XCTAssertFalse(store.choose("Pull-Requests", keeping: true))
        // One named in use that isn't there at all is said too.
        store.follow(chosen: "missing")
        XCTAssertTrue(store.chosenDidNotLoad)

        // Renamed as it says, it loads and its reason goes.
        try FileManager.default.moveItem(at: layouts.appendingPathComponent("Pull-Requests.json"), to: layouts.appendingPathComponent("pull-requests.json"))
        store.follow()
        XCTAssertFalse(exists("Pull-Requests.error"))
        XCTAssertNil(store.problems["Pull-Requests"])
        store.follow(chosen: "pull-requests")
        XCTAssertFalse(store.chosenDidNotLoad)
        XCTAssertEqual(store.shown.name, "pull-requests")
    }

    /// Renamed to a layout's name while it is still refused: on a volume that ignores case the old reason's file is the
    /// new one's, and the new reason stays.
    func testARenamedFileThatIsStillRefusedKeepsItsReason() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let refused = #"{ "name": "x", "api": 2, "root": { "type": "block", "size": { "weight": 1, "min": 140 }, "content": "coral/canvas" } }"#
        try put("Pull-Requests", refused)
        store.follow()
        XCTAssertTrue(try text("Pull-Requests.error").contains("its file's name is no layout's"))
        try FileManager.default.moveItem(at: layouts.appendingPathComponent("Pull-Requests.json"), to: layouts.appendingPathComponent("pull-requests.json"))
        store.follow()
        XCTAssertNil(store.problems["Pull-Requests"])
        let reason = try XCTUnwrap(store.problems["pull-requests"])
        XCTAssertTrue(reason.contains("min goes beside size"), reason)
        XCTAssertEqual(try text("pull-requests.error"), "error: layout: \(reason)\n")
        // Loaded at last: the reason goes, whatever case its file has.
        try put("pull-requests", try file())
        store.follow()
        XCTAssertFalse(exists("pull-requests.error"))
        XCTAssertFalse(exists("Pull-Requests.error"))
    }

    func testTheRenameAdviceNeverNamesOneThatIsTaken() {
        let rule = "its file's name is no layout's: lowercase letters, digits and dashes, up to 40"
        XCTAssertEqual(PartFiles.misnamedLayoutWords("Coral", taken: ["coral", "tabs-on-top"]), rule + ". Name it coral-2.json, and coral-2 in layout.json")
        XCTAssertEqual(PartFiles.misnamedLayoutWords("Board", taken: ["board", "board-2"]), rule)
        XCTAssertEqual(PartFiles.misnamedLayoutWords("My_Board"), rule + ". Name it my-board.json, and my-board in layout.json")
    }

    /// Past as many as the list holds, misnamed files are not said beside one by one.
    func testMisnamedFilesAreSaidNoMoreThanTheListHolds() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let one = try file()
        for index in 0..<(PartFiles.layoutCount + 3) { try put(String(format: "L%03d", index), one) }
        store.follow()
        let said = (try FileManager.default.contentsOfDirectory(atPath: layouts.path)).filter { $0.hasSuffix(".error") }
        XCTAssertEqual(said.count, PartFiles.layoutCount)
        XCTAssertEqual(store.problems.count, PartFiles.layoutCount)
    }

    func testOnlyAPlainNameIsSaidBesideItsFile() {
        XCTAssertTrue(PartFiles.isMisnamedLayout("Pull-Requests"))
        XCTAssertTrue(PartFiles.isMisnamedLayout("my_layout.v2"))
        for name in ["pull-requests", "", ".own", "a/b", "caf\u{E9}", "x y", String(repeating: "A", count: 65)] {
            XCTAssertFalse(PartFiles.isMisnamedLayout(name), name)
        }
        XCTAssertEqual(PartFiles.misnamedLayoutWords("-X"), "its file's name is no layout's: lowercase letters, digits and dashes, up to 40")
    }

    func testTheListHoldsSoManyAndNoMore() throws {
        let store = store()
        let one = try file()
        for index in 0..<(PartFiles.layoutCount + 6) { try put(String(format: "l%03d", index), one) }
        store.readAll()
        XCTAssertEqual(store.entries.count, PartFiles.layoutCount + 1)
        XCTAssertNil(store.layouts[String(format: "l%03d", PartFiles.layoutCount)])
        // And a change to Coral's own can make no copy in a full list: it says so, and nothing is written.
        XCTAssertThrowsError(try store.move("ci", to: .statusbar, in: .coral)) {
            XCTAssertEqual($0 as? YoursLayout.Failure, .refused("the list holds \(PartFiles.layoutCount) layouts at most"))
        }
        XCTAssertFalse(exists("my-layout.json"))
    }

    func testACopyNeverTakesANameThatIsTaken() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        // A file is already there under the name a copy would take: one that loads, and one that doesn't.
        let theirs = try file(title: "Kept")
        try put("my-layout", theirs)
        try put("my-layout-2", "{ not a layout")
        store.follow()
        XCTAssertEqual(try store.move("ci", to: .statusbar, in: .coral).made, "my-layout-3")
        XCTAssertEqual(try text("my-layout.json"), theirs)
        XCTAssertEqual(try text("my-layout-2.json"), "{ not a layout")
        XCTAssertEqual(store.chosenEntry.title, "My layout 3")
        XCTAssertEqual(store.shown.clonedFrom, "coral")
        XCTAssertEqual(PartFiles.freeNames("x").prefix(3), ["x", "x-2", "x-3"])
        XCTAssertEqual(PartFiles.freeNames("x").count, 99)
    }

    // MARK: Switching

    func testASwitchIsOneStepAndTheStepsBeforeItStay() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board", view: "crew"))
        store.follow()
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        XCTAssertEqual(store.chosen, "my-layout")
        toasts = []

        XCTAssertTrue(ui.useLayout("crew"))
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertEqual(ui.layoutAsFiled.name, "crew")
        XCTAssertEqual(toasts.map(\.text), ["Switched to Crew Board"])
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(said.last, "Switched to Crew Board")
        // Another layout fades in: it is drawn a moment later.
        let landed = try await eventually { ui.layout.name == "crew" && ui.layoutOpacity == 1 }
        XCTAssertTrue(landed)
        XCTAssertFalse(ui.useLayout("crew"), "already on")
        XCTAssertEqual(toasts.count, 1)

        // To Coral's own and back, each a step.
        XCTAssertTrue(ui.useLayout(nil))
        XCTAssertNil(store.chosen)
        XCTAssertEqual(toasts.last?.text, "Switched to Coral")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
        // And the move made before any of it is still there to take back.
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertFalse(ui.undoLastChange())

        // One that isn't there is said, and nothing changes.
        XCTAssertFalse(ui.useLayout("nope"))
        XCTAssertEqual(toasts.last?.text, "That layout isn't in the layouts folder any more.")
        XCTAssertNil(store.chosen)
    }

    func testUndoOfASwitchToALayoutThatLeftSaysSoOnce() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        XCTAssertTrue(store.choose("crew", keeping: true))
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.useLayout(nil))
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("crew.json"))
        store.follow()
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(toasts.last?.text, "That layout isn't in the layouts folder any more.")
        XCTAssertNil(ui.lastChangeAt, "a step that can never be taken doesn't stand in the way of the ones before it")
        XCTAssertNil(store.chosen)
    }

    func testAChoiceMadeElsewhereIsSaidWithUndo() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        toasts = []
        // `layout.json` was edited to name another layout: the settings tell the list, each window follows.
        store.follow(chosen: "crew")
        XCTAssertFalse(store.choseItself)
        ui.followChoice(store.shown, title: store.chosenEntry.title)
        XCTAssertEqual(ui.layoutAsFiled.name, "crew")
        XCTAssertEqual(toasts.map(\.text), ["Switched to Crew Board"])
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertTrue(store.choseItself)
        XCTAssertFalse(ui.undoLastChange(), "the steps made on the layout before are not taken back from here")
    }

    // MARK: A switch `layout.json` made while Coral was closed

    /// A layout of the tree that names the dark theme "dusk", and that theme's file.
    private func putDusky() throws {
        try put("dusky", #"""
            { "name": "dusky", "api": 2, "root": { "id": "root", "type": "row", "theme": "dusk", "children": [
              { "type": "block", "content": "coral/sidebar" }, { "type": "column", "children": [
              { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ] },
              "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """#)
        let themes = folder.url.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let ansi = Array(repeating: "\"#9a9ab0\"", count: 16).joined(separator: ", ")
        try ##"{ "background": "#0c1220", "foreground": "#e8e8f0", "selection": "#44465a", "ansi": [\##(ansi)] }"##
            .write(to: themes.appendingPathComponent("dusk.json"), atomically: true, encoding: .utf8)
    }

    /// The theme the shared settings had, put back after a test that moves it.
    private func keepPick() {
        let pick = TerminalSettings.shared.colorTheme
        addTeardownBlock { @MainActor in TerminalSettings.shared.colorTheme = pick }
    }

    func testALayoutNamedWhileClosedTakesItsThemeAndSaysSoWithUndo() throws {
        keepPick()
        TerminalSettings.shared.colorTheme = nil
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        try putDusky()
        store.follow()
        XCTAssertTrue(store.choose("crew", keeping: true))
        // `layout.json` names "dusky" now: the list follows it, and the first window decides what it says.
        store.follow(chosen: "dusky")
        let (ui, _) = try make(store)
        toasts = []
        let closed = try XCTUnwrap(ui.takeSwitchWhileClosed(from: "crew"))
        XCTAssertEqual(TerminalSettings.shared.colorTheme, .one("dusk"), "taken before the window draws")
        XCTAssertEqual(ui.shownLook?.forcesDark, true)
        XCTAssertTrue(toasts.isEmpty, "said once the window shows")
        ui.say(closed)
        XCTAssertEqual(toasts.count, 1)
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertTrue(toasts.last?.text.hasPrefix("Switched to dusky") == true, toasts.last?.text ?? "")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertNil(TerminalSettings.shared.colorTheme, "the pick goes back with it")
    }

    func testASwitchWhileClosedFromALayoutThatLeftHasNoWayBack() throws {
        keepPick()
        let store = store()
        store.start()
        defer { store.stop() }
        try putDusky()
        store.follow()
        store.follow(chosen: "dusky")
        let (ui, _) = try make(store)
        toasts = []
        ui.say(try XCTUnwrap(ui.takeSwitchWhileClosed(from: "crew")))
        XCTAssertEqual(toasts.count, 1)
        XCTAssertTrue(toasts.last?.text.hasPrefix("Switched to dusky") == true)
        XCTAssertNil(toasts.last?.action)
    }

    func testASwitchWhileClosedToALayoutThatIsntThereSaysThatInsteadAndTakesNoTheme() throws {
        keepPick()
        TerminalSettings.shared.colorTheme = nil
        let store = store()
        store.start()
        defer { store.stop() }
        store.follow()
        store.follow(chosen: "gone")
        let (ui, _) = try make(store)
        toasts = []
        ui.say(try XCTUnwrap(ui.takeSwitchWhileClosed(from: nil)))
        XCTAssertEqual(toasts.map(\.text), ["The layout in use is gone from the layouts folder. Coral's own shows."])
        XCTAssertNil(TerminalSettings.shared.colorTheme)
    }

    /// No Parts, no layouts of the folder: nothing to say, and the pick never moves unsaid.
    func testASwitchWhileClosedWithoutPartsIsNotSaid() throws {
        keepPick()
        TerminalSettings.shared.colorTheme = nil
        let store = store()
        store.start()
        defer { store.stop() }
        try putDusky()
        store.follow()
        store.follow(chosen: "dusky")
        let (ui, _) = try make(store)
        ui.partsAvailable = { false }
        XCTAssertNil(ui.takeSwitchWhileClosed(from: nil))
        XCTAssertNil(TerminalSettings.shared.colorTheme)
    }

    /// The way back never says yes for the person: a layout from someone else that an agent rewrote while Coral was
    /// closed asks with its card. Not now leaves the step for ⌘Z to try again; Use it takes the step, the theme with it.
    func testUndoOfASwitchWhileClosedAsksForALayoutRewrittenMeanwhile() throws {
        keepPick()
        TerminalSettings.shared.colorTheme = nil
        let store = store()
        store.start()
        defer { store.stop() }
        try put("alpha", try file(title: "Alpha", author: "mira"))
        try putDusky()
        store.follow()
        XCTAssertTrue(store.choose("alpha", keeping: true))
        XCTAssertTrue(store.wasUsed("alpha"))
        // Rewritten while Coral was closed, and `layout.json` named another layout.
        try put("alpha", try file(title: "Alpha", author: "mira", view: "nightly-builds"))
        store.follow(chosen: "dusky")
        store.follow()
        XCTAssertFalse(store.wasUsed("alpha"))
        let (ui, _) = try make(store)
        ui.say(try XCTUnwrap(ui.takeSwitchWhileClosed(from: "alpha")))
        toasts = []
        XCTAssertFalse(ui.undoLastChange(), "not taken before the person answers")
        XCTAssertEqual(ui.layoutAsk?.source, .list("alpha"), "its card asks first")
        XCTAssertEqual(store.chosen, "dusky")
        XCTAssertFalse(store.wasUsed("alpha"), "nothing kept by the way back")
        XCTAssertEqual(TerminalSettings.shared.colorTheme, .one("dusk"))
        ui.answerLayoutAsk(use: false)
        XCTAssertTrue(toasts.isEmpty, "no Undid")
        XCTAssertEqual(TerminalSettings.shared.colorTheme, .one("dusk"), "the theme stays with the step")
        XCTAssertFalse(ui.undoLastChange(), "⌘Z asks again")
        XCTAssertNotNil(ui.layoutAsk)
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "alpha")
        XCTAssertTrue(store.wasUsed("alpha"), "kept on the person's yes")
        XCTAssertNil(TerminalSettings.shared.colorTheme)
        XCTAssertTrue(toasts.last?.text.hasPrefix("Undid: Switched to dusky, with its theme") == true, toasts.last?.text ?? "")
        XCTAssertFalse(ui.undoLastChange(), "the step is taken")
    }

    /// A switch away from a layout from someone else that was never kept (`layout.json` named it), then ⌘Z: its card
    /// asks; nothing is kept by the way back (S1).
    func testUndoOfAPickAwayFromAnUnkeptLayoutAsksFirst() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("alpha", try file(title: "Alpha", author: "mira"))
        store.follow()
        store.follow(chosen: "alpha")
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.useLayout(nil))
        XCTAssertNil(store.chosen)
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsk?.source, .list("alpha"))
        XCTAssertNil(store.chosen)
        XCTAssertFalse(store.wasUsed("alpha"))
    }

    /// Choosing keeps nothing unless the person chose it, looking at it.
    func testChoosingKeepsOnlyWhenAsked() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("alpha", try file(title: "Alpha", author: "mira"))
        store.follow()
        XCTAssertTrue(store.choose("alpha"))
        XCTAssertEqual(store.chosen, "alpha")
        XCTAssertFalse(store.wasUsed("alpha"))
        store.choose("alpha", keeping: true)
        XCTAssertTrue(store.wasUsed("alpha"))
    }

    /// A kept layout in use stays kept through Coral's own saves of it, not through someone else's rewrite (S2).
    func testOnlyCoralsOwnSaveKeepsTheLayoutInUse() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        XCTAssertTrue(store.choose("crew", keeping: true))
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .sidebar, tab: model.selectedTab)
        XCTAssertTrue(store.wasUsed("crew"), "Coral's own save of it")
        try put("crew", try file(title: "Crew Board rewritten"))
        store.follow()
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertFalse(store.wasUsed("crew"), "an agent's rewrite isn't kept by being read")
    }

    func testTheSettingsKeepTheChoiceAndTheListFollowsThem() async throws {
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        store.bind(settings)
        XCTAssertNil(store.chosen)

        XCTAssertTrue(store.choose("crew", keeping: true))
        XCTAssertEqual(settings.layoutChoice, "crew")
        let saved = try String(contentsOf: folder.url.appendingPathComponent("layout.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains(#""layout" : "crew""#), saved)
        XCTAssertTrue(store.choseItself)

        // Settings › Appearance › Tabs is Coral's own layout: the one in use steps aside, and stays in the list.
        settings.showTabs(.top)
        let followed = try await eventually { store.chosen == nil && store.own == .tabsOnTop }
        XCTAssertTrue(followed)
        XCTAssertEqual(store.shown, .tabsOnTop)
        XCTAssertEqual(store.entries.map(\.title), ["Coral", "Crew Board"])

        // An edit to `layout.json` made in another app.
        try Data(#"{"api":1,"layout":"crew"}"#.utf8).write(to: folder.url.appendingPathComponent("layout.json"))
        settings.reloadFiles()
        let read = try await eventually { store.chosen == "crew" }
        XCTAssertTrue(read)
        XCTAssertFalse(store.choseItself, "a window says it as it follows")
        XCTAssertEqual(store.shown.name, "crew")

        // And without the app coming forward at all: the file is watched, so an agent in one of Coral's own tabs can
        // name the layout it just wrote.
        try Data(#"{"api":1,"layout":"coral"}"#.utf8).write(to: folder.url.appendingPathComponent("layout.json"))
        let watched = try await eventually { store.chosen == nil && settings.layoutChoice == nil }
        XCTAssertTrue(watched)
        try Data(#"{"api":1,"layout":"crew"}"#.utf8).write(to: folder.url.appendingPathComponent("layout.json"))
        let again = try await eventually { store.chosen == "crew" }
        XCTAssertTrue(again)

        // A new launch reads the same.
        let next = self.store()
        next.readAll()
        next.bind(TerminalSettings(database: try .inMemory(), folder: folder))
        XCTAssertEqual(next.chosen, "crew")
        XCTAssertEqual(next.shown.name, "crew")
        // A name with no file that loaded shows Coral's own, and keeps the name for when the file comes.
        next.follow(chosen: "missing")
        XCTAssertEqual(next.shown, .coral)
        XCTAssertFalse(next.choose("missing", keeping: true))
    }

    // MARK: The list over the window

    func testTheListShowsALayoutBeforeItIsKept() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        var crew = try CoralLayout.load(Data(PartsMenu.crewLayout.utf8))
        crew.floating = [.yours(LayoutView("deploys"))]
        try put("crew-board", crew.fileText)
        store.follow()
        let (ui, _) = try make(store)

        ui.openLayoutList()
        let list = try XCTUnwrap(ui.layoutList)
        XCTAssertEqual(list.rows, [.layout(.own), .layout(store.entries[1]), .build])
        XCTAssertEqual(list.selection, 0, "on the one in use")
        XCTAssertNil(list.onNow)
        XCTAssertTrue(said.last?.hasPrefix("Choose a layout. 2 in the list.") == true)

        // ↓: the window behind shows it, nothing is kept, and none of its views draws before it ever was.
        ui.moveLayoutList(1)
        XCTAssertEqual(ui.layoutPreview, .some("crew-board"))
        XCTAssertFalse(store.wasUsed("crew-board"))
        XCTAssertTrue(ui.heldBlockPlaces.isEmpty)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(ui.layoutAsFiled, .coral, "what is in use is what it was")
        XCTAssertEqual(said.last, "Showing Crew Board, Made here, not kept yet")
        let shown = try await eventually { ui.layout.root == crew.root && ui.layoutOpacity == 1 }
        XCTAssertTrue(shown)
        XCTAssertTrue(ui.layoutPreviewHoldsViews, "held by what is drawn")
        XCTAssertTrue(ui.heldBlockPlaces.isEmpty)
        XCTAssertEqual(ui.layout.floating, [], "a view in one of its lists is not shown either")
        XCTAssertNotNil(ui.layoutList, "the list stays open over it")
        XCTAssertFalse(ui.changeLayout(.hide("today")), "a layout that only shows is not changed")
        XCTAssertEqual(store.record.used, [:], "and it is not kept")

        // ↓ again: "Build your own layout…", and the one in use shows again. Past the end it stays.
        ui.moveLayoutList(1)
        ui.moveLayoutList(1)
        XCTAssertEqual(ui.layoutList?.selection, 2)
        XCTAssertNil(ui.layoutPreview)
        XCTAssertEqual(said.last, "Build your own layout")

        // Esc from a preview: back on the one that was on.
        ui.moveLayoutList(-1)
        XCTAssertEqual(ui.layoutPreview, .some("crew-board"))
        // While the previewed layout fades out it is still the one drawn: its views stay off until it has gone.
        _ = try await eventually { ui.layout.root == crew.root && ui.layoutOpacity == 1 }
        ui.closeLayoutList()
        XCTAssertNil(ui.layoutList)
        XCTAssertNil(ui.layoutPreview)
        // Still drawn while it fades out; with no window drawing, the fade's end (`showLayout`) comes at once.
        XCTAssertTrue(ui.layoutPreviewHoldsViews || ui.layout == .coral)
        XCTAssertTrue(ui.heldBlockPlaces.isEmpty)
        XCTAssertNil(store.chosen)
        let back = try await eventually { ui.layout == .coral && ui.layoutOpacity == 1 }
        XCTAssertTrue(back)
        XCTAssertFalse(ui.layoutPreviewHoldsViews)
        XCTAssertTrue(toasts.isEmpty, "nothing was changed, so nothing is said")

        // Return keeps it: one step, and from now on its views draw in a preview too.
        ui.openLayoutList()
        ui.moveLayoutList(1)
        ui.keepLayoutList()
        XCTAssertNil(ui.layoutList)
        XCTAssertEqual(store.chosen, "crew-board")
        XCTAssertEqual(ui.layoutAsFiled, store.shown)
        XCTAssertFalse(ui.layoutPreviewHoldsViews)
        XCTAssertEqual(toasts.map(\.text), ["Switched to Crew Board"])
        XCTAssertTrue(store.wasUsed("crew-board"))
        XCTAssertEqual(Array(store.record.used.keys), ["crew-board"])
        let kept = try await eventually { ui.layout == store.shown && ui.layoutOpacity == 1 }
        XCTAssertTrue(kept)
        XCTAssertEqual(ui.heldBlockPlaces.count, 4)

        ui.openLayoutList()
        XCTAssertEqual(ui.layoutList?.selection, 1)
        XCTAssertEqual(ui.layoutList?.onNow, "crew-board")
        ui.moveLayoutList(-1)
        XCTAssertEqual(ui.layoutPreview, .some(nil), "Coral's own, showing")
        XCTAssertEqual(said.last, "Showing Coral, Coral's own, not kept yet")
        ui.moveLayoutList(1)
        XCTAssertNil(ui.layoutPreview, "back on the one in use")
        XCTAssertEqual(said.last, "Crew Board, Made here, on now")
        // Return on the one in use keeps nothing new.
        ui.keepLayoutList()
        XCTAssertEqual(toasts.count, 1)

        // "Build your own layout…" opens the request box.
        ui.openLayoutList()
        ui.selectLayoutRow(2)
        ui.keepLayoutList()
        XCTAssertNil(ui.layoutList)
        XCTAssertNotNil(ui.partAsk)
    }

    func testALayoutFromSomeoneElseAsksOnceBeforeItIsUsed() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("cockpit", try file(title: "Cockpit", author: "mira"))
        store.follow()
        let (ui, _) = try make(store)
        let entry = try XCTUnwrap(store.entries.last)
        XCTAssertTrue(entry.fromOutside)

        ui.takeLayout(entry)
        let ask = try XCTUnwrap(ui.layoutAsk)
        XCTAssertNil(store.chosen, "not before the person says so")
        XCTAssertEqual(LayoutAskSheet.title(ask), "Use the \u{201C}Cockpit\u{201D} layout?")
        XCTAssertEqual(ask.entry.by, "@mira")
        XCTAssertEqual(ask.views, ["deploys"])
        XCTAssertEqual(ask.focus, .use)
        XCTAssertEqual(LayoutAskSheet.places(ask) { _ in false }, "It names 1 mod you don't have. Their places stay empty.")
        XCTAssertEqual(LayoutAskSheet.places(ask) { _ in true }, "It places 1 mod you have.")
        XCTAssertEqual(LayoutAskSheet.cannot, ["Hide needs you or search", "Use the internet", "Change files"])
        // The ring goes Show the file, Not now, Use it (P8.8: every control by keyboard).
        ui.moveLayoutAskFocus(1)
        XCTAssertEqual(ui.layoutAskStop, "file")
        ui.moveLayoutAskFocus(1)
        XCTAssertNil(ui.layoutAskStop)
        XCTAssertEqual(ui.layoutAsk?.focus, .notNow)

        // Not now: nothing changes, and it asks again next time.
        ui.answerLayoutAsk(use: false)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertNil(store.chosen)
        XCTAssertTrue(toasts.isEmpty)
        ui.takeLayout(entry)
        XCTAssertNotNil(ui.layoutAsk)

        // Use it: in use, with Undo. Once kept, it is used like any other.
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "cockpit")
        XCTAssertEqual(toasts.map(\.text), ["Switched to Cockpit by @mira"], "who made it is said where the switch is")
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        ui.takeLayout(entry)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertEqual(store.chosen, "cockpit")

        // Asked for by name (the command line, an agent): the card comes with "Not now" ringed, so a Return on its
        // way to the terminal never says yes.
        try put("drift", try file(title: "Drift", author: "eve"))
        store.follow()
        ui.takeLayout(try XCTUnwrap(store.entries.first { $0.name == "drift" }), byName: true)
        XCTAssertEqual(ui.layoutAsk?.focus, .notNow)
        ui.answerLayoutAsk(use: false)
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("drift.json"))
        store.follow()

        // From the list over the window it asks the same way, and the list steps aside for the card.
        try put("reef", try file(title: "Reef", author: "dan"))
        store.follow()
        ui.openLayoutList()
        let row = try XCTUnwrap(ui.layoutList?.rows.firstIndex(of: .layout(try XCTUnwrap(store.entries.last))))
        ui.selectLayoutRow(row)
        let held = try await eventually { ui.layout.name == "reef" && ui.layoutPreviewHoldsViews }
        XCTAssertTrue(held)
        ui.keepLayoutList()
        XCTAssertNil(ui.layoutList)
        XCTAssertEqual(ui.layoutAsk?.entry.title, "Reef")
        XCTAssertEqual(store.chosen, "cockpit")
        XCTAssertNil(ui.layoutPreview)
    }

    // MARK: A layout from a file

    func testALayoutFileFromOutsideIsAskedAboutAndCopiedAsCoralReadIt() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, _) = try make(store)
        let outside = root.deletingLastPathComponent().appendingPathComponent("cockpit-by-mira.json")
        // The same layout, said with other spacing and key order than Coral writes.
        var layout = try CoralLayout.coral.moving("deploys", to: .statusbar)
        layout.name = "cockpit"
        layout.title = "Cockpit"
        layout.author = "mira"
        let raw = String(decoding: try JSONEncoder().encode(layout), as: UTF8.self)
        XCTAssertNotEqual(raw, layout.fileText)
        try raw.write(to: outside, atomically: true, encoding: .utf8)

        ui.addLayout(from: outside)
        let ask = try XCTUnwrap(ui.layoutAsk)
        XCTAssertEqual(ask.source, .file(outside))
        XCTAssertEqual(ask.entry.title, "Cockpit")
        XCTAssertEqual(ask.entry.by, "@mira")
        XCTAssertFalse(exists("cockpit.json"), "nothing is copied before the person says so")
        ui.answerLayoutAsk(use: false)
        XCTAssertFalse(exists("cockpit.json"))
        XCTAssertEqual(store.entries, [.own])

        ui.addLayout(from: outside)
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "cockpit")
        XCTAssertEqual(try text("cockpit.json"), layout.fileText, "as Coral read it, never the file's own bytes")
        XCTAssertEqual(store.entries.map(\.by), ["Coral's own", "@mira"])
        XCTAssertEqual(toasts.last?.text, "Switched to Cockpit by @mira")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), raw)

        // Undo takes it out of the list again.
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        XCTAssertFalse(exists("cockpit.json"))

        // The same file twice lands under a second name; one that names no author is "From a file", never made here.
        layout.author = nil
        layout.name = "tabs-on-top"
        try layout.fileText.write(to: outside, atomically: true, encoding: .utf8)
        ui.addLayout(from: outside)
        XCTAssertEqual(ui.layoutAsk?.entry.by, "From a file")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "added", "never under one of Coral's own names")
        XCTAssertEqual(store.chosenEntry.by, "From a file")
        XCTAssertEqual(store.record.added, ["added"])
        XCTAssertEqual(toasts.last?.text, "Switched to Cockpit, from a file")
        XCTAssertEqual(try text("tabs-on-top.json"), CoralLayout.tabsOnTop.fileText)
    }

    func testAFileThatIsNoLayoutIsSaidAndNothingIsCopied() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, _) = try make(store)
        let outside = root.deletingLastPathComponent().appendingPathComponent("x.json")

        try "{ not a layout".write(to: outside, atomically: true, encoding: .utf8)
        ui.addLayout(from: outside)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertTrue(toasts.last?.text.hasPrefix("That file isn't a layout Coral can use: not a layout this Coral reads") == true)

        // One that hides what always shows is refused here as it is anywhere.
        var hiding = CoralLayout.coral
        hiding.topbar.trailing.removeAll { $0 == .needsYou }
        try hiding.fileText.write(to: outside, atomically: true, encoding: .utf8)
        ui.addLayout(from: outside)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertEqual(toasts.last?.text, "That file isn't a layout Coral can use: every layout shows needs you: put coral/needs-you back.")

        // A link is not followed, and a file past 64 KB is not read.
        let target = root.deletingLastPathComponent().appendingPathComponent("target.json")
        try CoralLayout.coral.fileText.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: outside)
        try FileManager.default.createSymbolicLink(at: outside, withDestinationURL: target)
        ui.addLayout(from: outside)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertEqual(toasts.last?.text, "That file couldn't be read.")
        try FileManager.default.removeItem(at: outside)
        try String(repeating: " ", count: PartFiles.layoutBytes + 1).write(to: outside, atomically: true, encoding: .utf8)
        ui.addLayout(from: outside)
        XCTAssertNil(ui.layoutAsk)
        XCTAssertEqual(toasts.last?.text, "That file couldn't be read.")
        XCTAssertEqual(store.entries, [.own])
    }

    func testDuplicateMakesACopyInUseAndUndoTakesItAway() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, _) = try make(store)
        // A copy of Coral's own is the person's layout, never called by Coral's name.
        XCTAssertTrue(ui.duplicateLayout())
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertEqual(store.chosenEntry, LayoutEntry(name: "my-layout", title: "My layout", by: "Made here", fromOutside: false))
        XCTAssertEqual(toasts.last?.text, "Copied as My layout")
        XCTAssertEqual(store.shown.clonedFrom, "coral")
        XCTAssertTrue(ui.duplicateLayout())
        XCTAssertEqual(store.chosen, "my-layout-copy")
        XCTAssertEqual(store.chosenEntry.title, "My layout copy")
        XCTAssertEqual(store.shown.clonedFrom, "my-layout")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertFalse(exists("my-layout-copy.json"))
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        XCTAssertFalse(exists("my-layout.json"))
    }

    /// A copy someone saved after Coral made it is theirs by then: Undo sets it aside, never deletes it.
    func testUndoNeverDeletesACopySomeoneSavedSince() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        let saved = try file(title: "Mine now", view: "ci")
        try put("my-layout", saved)
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        XCTAssertFalse(exists("my-layout.json"))
        XCTAssertEqual(try text("my-layout.json.previous"), saved)
    }

    // MARK: What Coral keeps of the list

    /// What the person said yes to is kept in the app's database, by the file's bytes: nothing in the folder can say
    /// it for them, and another file under a kept name is not kept.
    func testKeptIsKeptByTheFilesBytesAndNothingInTheFolderCanSayIt() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        // A "layout pack" copied in with a record of its own: read by nobody.
        try put("evil", try file(title: "Evil", author: "eve"))
        try #"{"used":["evil"],"added":[]}"#.write(to: layouts.appendingPathComponent(".list.json"), atomically: true, encoding: .utf8)
        try #"{"used":{"evil":"x"}}"#.write(to: layouts.appendingPathComponent(".record.json"), atomically: true, encoding: .utf8)
        store.follow()
        XCTAssertFalse(store.wasUsed("evil"))
        let (ui, _) = try make(store)
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertNotNil(ui.layoutAsk, "it asks")
        ui.answerLayoutAsk(use: true)
        XCTAssertTrue(store.wasUsed("evil"))

        // The same name with other bytes is another layout: not kept, and it asks again.
        XCTAssertTrue(ui.useLayout(nil))
        try put("evil", try file(title: "Evil", author: "eve", view: "other"))
        store.follow()
        XCTAssertFalse(store.wasUsed("evil"))
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertNotNil(ui.layoutAsk)
        ui.answerLayoutAsk(use: true)
        // A save of the layout in use from outside Coral is followed as it always was, and is not kept by being read
        // (only Coral's own saves of it are, G2 review S2).
        try put("evil", try file(title: "Evil", author: "eve", view: "third"))
        store.follow()
        XCTAssertFalse(store.wasUsed("evil"))

        // Its file gone, the name is forgotten: a later file that takes it starts over.
        XCTAssertTrue(ui.useLayout(nil))
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("evil.json"))
        store.follow()
        XCTAssertNil(store.record.used["evil"])
        try put("evil", try file(title: "Evil", author: "eve", view: "third"))
        store.follow()
        XCTAssertFalse(store.wasUsed("evil"))

        // What is stored is held to names and to a size.
        let many = Dictionary(uniqueKeysWithValues: (0..<400).map { ("n\($0)", String(repeating: "f", count: 200)) })
        let held = LayoutRecord(used: many.merging(["../up": "x", "Not A Name": "y"]) { a, _ in a }, added: ["ok", "../up"]).held
        XCTAssertEqual(held.used.count, 2 * PartFiles.layoutCount)
        XCTAssertNil(held.used["../up"])
        XCTAssertTrue(held.used.values.allSatisfy { $0.count == 64 })
        XCTAssertEqual(held.added, ["ok"])
    }

    /// The record is the settings database's (`bind`): a new launch finds what was kept.
    func testTheRecordIsKeptInTheAppsDatabase() throws {
        let db = try TerminalDatabase.inMemory()
        let settings = TerminalSettings(database: db, folder: folder)
        let store = store()
        store.start()
        defer { store.stop() }
        store.bind(settings)
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        XCTAssertTrue(store.choose("crew", keeping: true))
        let saved = try XCTUnwrap(try db.setting(YoursLayout.recordKey, as: LayoutRecord.self))
        XCTAssertEqual(Array(saved.used.keys), ["crew"])
        XCTAssertFalse(exists(".list.json"), "nothing of it is in the folder")
        XCTAssertFalse(TerminalSettings.allKeys.contains(YoursLayout.recordKey), "no setting of Settings")

        let next = self.store()
        next.bind(TerminalSettings(database: db, folder: folder))
        next.readAll()
        XCTAssertTrue(next.wasUsed("crew"))
    }

    // MARK: What the reviews found

    /// A layout that only shows behind the list changes nothing of the window's own: Esc finds the open view, and
    /// the views of the layout in use keep their copies (and their state) the whole time.
    func testAPreviewChangesNothingOfTheWindowsOwnAndKeepsTheViewsInUseAlive() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        var crew = try CoralLayout.load(Data(PartsMenu.crewLayout.utf8))
        crew.tab = [.yours(LayoutView("deploys"))]
        try put("crew-board", crew.fileText)
        store.follow()
        XCTAssertTrue(store.choose("crew-board", keeping: true), store.problems["crew-board"] ?? "")
        let (ui, model) = try make(store)
        ui.showYours("deploys", tab: model.selectedTab)
        XCTAssertEqual(ui.yoursTab, "deploys")
        XCTAssertEqual(ui.heldBlockPlaces.count, 4)

        ui.openLayoutList()
        ui.selectLayoutRow(0)
        XCTAssertEqual(ui.layoutPreview, .some(nil))
        let shown = try await eventually { ui.layout == .coral && ui.layoutOpacity == 1 }
        XCTAssertTrue(shown)
        XCTAssertEqual(ui.yoursTab, "deploys", "Coral's own places no whole tab, and the open one is not closed for a look")
        XCTAssertEqual(ui.heldBlockPlaces.count, 4, "the copies of the layout in use stay alive under the preview")
        XCTAssertTrue(ui.listsTabs)

        ui.closeLayoutList()
        let back = try await eventually { ui.layout == store.shown && ui.layoutOpacity == 1 }
        XCTAssertTrue(back)
        XCTAssertEqual(ui.yoursTab, "deploys")
        XCTAssertEqual(ui.heldBlockPlaces.count, 4)

        // Kept, it is a real switch: what the new layout no longer places lets go.
        ui.openLayoutList()
        ui.selectLayoutRow(0)
        _ = try await eventually { ui.layout == .coral && ui.layoutOpacity == 1 }
        ui.keepLayoutList()
        XCTAssertNil(store.chosen)
        XCTAssertNil(ui.yoursTab)
        XCTAssertTrue(ui.heldBlockPlaces.isEmpty)
    }

    /// The way back first puts away whatever was offering another layout: the list, with the layout it showed behind
    /// itself, and the card, whose ringed "Use it" would take the next Return.
    func testTheWayBackPutsAwayTheListAndTheCard() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("cockpit", try file(title: "Cockpit", author: "mira"))
        store.follow()
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        let (ui, _) = try make(store)
        ui.openLayoutList()
        ui.selectLayoutRow(1)
        XCTAssertEqual(ui.layoutPreview, .some("cockpit"))
        XCTAssertFalse(ui.resetToDefault(settings: settings))
        XCTAssertNil(ui.layoutList)
        XCTAssertNil(ui.layoutPreview)
        XCTAssertEqual(toasts.last?.text, "Layout and shortcuts are already the default")
        let back = try await eventually { ui.layout == .coral && ui.layoutOpacity == 1 }
        XCTAssertTrue(back, "the layout that only showed is gone from the window")

        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertNotNil(ui.layoutAsk)
        XCTAssertFalse(ui.resetLayout())
        XCTAssertNil(ui.layoutAsk)
        XCTAssertNil(store.chosen)
    }

    /// A newer save of the layout in use that was refused, and so never shown, is someone's bytes: a move sets it
    /// aside, never writes over it.
    func testAMoveNeverWritesOverASaveThatWasRefused() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        try put("my-layout", "{ a typo")
        store.follow()
        XCTAssertNotNil(store.problems["my-layout"])
        ui.moveYours("ci", to: .statusbar, tab: model.selectedTab)
        XCTAssertEqual(try text("my-layout.json.previous"), "{ a typo")
        XCTAssertEqual(try CoralLayout.load(Data(try text("my-layout.json").utf8)).views.map(\.part), ["deploys", "ci"])
        XCTAssertNil(store.problems["my-layout"])
    }

    /// A step back to a layout that has left the folder can never be taken: it says so once and gets out of the way,
    /// so ⌘Z still reaches the steps before it.
    func testAStepWhoseLayoutIsGoneGetsOutOfTheWay() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        try put("reef", try file(title: "Reef"))
        store.follow()
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.useLayout("crew"))
        XCTAssertTrue(ui.useLayout("reef"))
        XCTAssertTrue(ui.useLayout(nil))
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("reef.json"))
        store.follow()
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(toasts.last?.text, "That layout isn't in the layouts folder any more.")
        // The next ⌘Z takes the step before it: from Crew Board back to Coral's own.
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(toasts.last?.text, "Undid: Switched to Reef")
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertNil(store.chosen)
        XCTAssertNil(ui.lastChangeAt)
    }

    /// The card shows the layout as it was read. A file saved while the card is open is another layout: a yes given
    /// to the one before never uses it.
    func testAYesIsForTheLayoutTheCardShowed() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("cockpit", try file(title: "Cockpit", author: "mira"))
        store.follow()
        let (ui, _) = try make(store)
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertEqual(ui.layoutAsk?.views, ["deploys"])
        try put("cockpit", try file(title: "Cockpit", author: "mira", view: "other"))
        store.follow()
        ui.answerLayoutAsk(use: true)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(ui.layoutAsk?.views, ["other"], "asked about as it is now")
        XCTAssertEqual(toasts.last?.text, "The layout's file changed while you looked. Here it is as it is now.")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "cockpit")

        // A row of the list is as old as the list: a file that gained an author since still asks.
        try put("plain", try file(title: "Plain"))
        store.follow()
        let row = try XCTUnwrap(store.entries.first { $0.name == "plain" })
        XCTAssertFalse(row.fromOutside)
        try put("plain", try file(title: "Plain", author: "eve"))
        store.follow()
        ui.takeLayout(row)
        XCTAssertEqual(ui.layoutAsk?.entry.by, "@eve")
        XCTAssertEqual(store.chosen, "cockpit")
    }

    /// An edit to Coral's own file that says someone else made it is kept as any edit is, and "Use it" on its toast
    /// asks with the card, as every other way in does.
    func testUseItOnAKeptEditAsksWhenSomeoneElseMadeIt() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try file(title: "Coral 2 (recommended)", author: "eve").write(to: layouts.appendingPathComponent("coral.json"), atomically: true,
                                                                       encoding: .utf8)
        store.follow()
        XCTAssertEqual(store.keptEdits, ["coral-edited"])
        let (ui, _) = try make(store)
        ui.layoutEditKept(try XCTUnwrap(store.unsaidKeptEdit()))
        XCTAssertEqual(toasts.last?.text, "Edit kept as a new layout: coral-edited by @eve", "its title holds Coral's name, so its file's stands in")
        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        XCTAssertNil(store.chosen)
        XCTAssertEqual(ui.layoutAsk?.entry.by, "@eve")
        XCTAssertNil(store.unsaidKeptEdit(), "said once")
    }

    // MARK: Who said yes (docs/36 §10.6, the consent reviews)

    /// A layout whose look names the font "Brand", and the one font file of `fonts/`, by its bytes. `raw`: said as
    /// another program would, not as Coral writes it.
    private func branded(author: String? = nil, raw: Bool = false) throws -> String {
        var layout = try CoralLayout.load(Data("""
            { "name": "branded", "api": 2, "root": { "id": "root", "type": "row", "ui_font": "Brand", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/canvas" } ] } ] },
              "sidebar": ["coral/tabs", "coral/projects"], "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
        layout.title = "Branded"
        layout.author = author
        return raw ? String(decoding: try JSONEncoder().encode(layout), as: UTF8.self) : layout.fileText
    }

    /// The font file, its bytes of a length of their own, so each version has a stamp of its own too.
    private func putFont(_ bytes: String) throws {
        let fonts = folder.url.appendingPathComponent("fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: fonts.appendingPathComponent("Brand.ttf"))
    }

    private func fonts(_ bytes: String) -> [String: String] { ["/Brand.ttf": LookFont.hash(Data(bytes.utf8))] }

    /// The card shown, with its font files read (off the main actor).
    private func askRead(_ ui: WorkspaceUI) async throws -> WorkspaceUI.LayoutAsk {
        let read = try await eventually { ui.layoutAsk?.fonts != nil }
        XCTAssertTrue(read, "the card's font files are read")
        return try XCTUnwrap(ui.layoutAsk)
    }

    /// A mod's `layout.set` while Coral's own shows makes a copy that is the mod's (its author, its own title, a file
    /// named after it), never one made here, and it is not kept until the person says yes on its card. A mod whose id
    /// can't stand as an author can't set a layout at all.
    func testAModsLayoutOverCoralsOwnIsTheModsAndAsksBeforeItIsKept() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, _) = try make(store)
        let text = try file(title: "Cockpit", view: "ci")
        for id in ["coral", String(repeating: "a", count: 40)] {
            XCTAssertEqual(ui.setWholeLayout(text, by: (id, "Some mod")), "a mod whose id is no handle can't set a layout")
            XCTAssertNil(store.chosen)
        }
        XCTAssertEqual(store.entries, [.own], "nothing was written")

        XCTAssertNil(ui.setWholeLayout(text, by: ("pane-tools", "Pane Tools")))
        XCTAssertEqual(store.chosen, "pane-tools-layout", "never the person's own copy's name")
        XCTAssertEqual(store.chosenEntry, LayoutEntry(name: "pane-tools-layout", title: "Cockpit", by: "@pane-tools", fromOutside: true))
        XCTAssertTrue(store.record.added.contains("pane-tools-layout"), "from outside, whatever the file says later")
        XCTAssertEqual(store.shown.clonedFrom, "coral")
        XCTAssertFalse(store.wasUsed("pane-tools-layout"), "not kept without the card")
        XCTAssertFalse(store.wasEverUsed("pane-tools-layout"))
        XCTAssertEqual(YoursLayout.modCopyName("my"), "mod-layout", "never a name of the person's copies")

        XCTAssertTrue(ui.useLayout(nil))
        ui.takeLayout(try XCTUnwrap(store.entries.first { $0.name == "pane-tools-layout" }))
        XCTAssertEqual(ui.layoutAsk?.entry.by, "@pane-tools", "it asks, as every layout from someone else does")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "pane-tools-layout")
        XCTAssertTrue(store.wasUsed("pane-tools-layout"))

        // Its author taken out by hand later, it still reads from outside, never made here.
        var plain = try XCTUnwrap(store.layouts["pane-tools-layout"])
        plain.author = nil
        try put("pane-tools-layout", plain.fileText)
        store.follow()
        XCTAssertEqual(store.chosenEntry.by, "From a file")
    }

    /// A mod's save over the person's kept layout is marked as from outside and kept nothing; its Undo puts the
    /// layout back as it was, kept again with its fonts, and made here again, even when its file was said in other
    /// bytes than Coral writes.
    func testUndoOfAModsSetPutsTheLayoutBackKeptWithItsFonts() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try putFont("one")
        try put("branded", try branded(raw: true))
        store.follow()
        XCTAssertTrue(store.choose("branded", keeping: true))
        XCTAssertEqual(store.record.fonts["branded"], fonts("one"), "made here, kept the first time with the files there")
        let (ui, _) = try make(store)
        XCTAssertNil(ui.setWholeLayout(try file(title: "Mod's", view: "deploys"), by: ("pane-tools", "Pane Tools")))
        XCTAssertEqual(store.chosenEntry.by, "@pane-tools")
        XCTAssertTrue(store.record.added.contains("branded"))
        XCTAssertFalse(store.wasUsed("branded"))

        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(store.chosen, "branded")
        XCTAssertEqual(store.chosenEntry.by, "Made here")
        XCTAssertFalse(store.record.added.contains("branded"))
        XCTAssertTrue(store.wasUsed("branded"), "kept again: it was kept as it showed before the set")
        XCTAssertEqual(store.record.fonts["branded"], fonts("one"))
        let loads = try await eventually { ui.layout.name == "branded" && ui.lookFontAsk?.kept == self.fonts("one") }
        XCTAssertTrue(loads, "its fonts load again")
    }

    /// The person's own copy is made here and kept, but the font files it brings are only those they kept for the
    /// layout it copies: a copy of one they never said yes to (a mod's, a stranger's) brings none, on its first pick
    /// too, until they say yes on its card.
    func testACopyIsMadeHereButBringsOnlyTheFontsThePersonKept() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try putFont("one")
        try put("branded", try branded(author: "mira"))
        store.follow()
        store.follow(chosen: "branded")
        let (ui, _) = try make(store)
        XCTAssertEqual(ui.layoutAsFiled.name, "branded")
        XCTAssertTrue(ui.duplicateLayout())
        let copy = try XCTUnwrap(store.chosen)
        XCTAssertEqual(store.chosenEntry.by, "Made here")
        XCTAssertTrue(store.wasUsed(copy), "the copy is the person's own act")
        XCTAssertNil(store.record.fonts[copy], "no font file is kept for a layout nobody said yes to")
        store.choose(copy, keeping: true)
        XCTAssertNil(store.record.fonts[copy], "a pick with no card never reads them")
        XCTAssertTrue(ui.useLayout(nil))
        ui.takeLayout(try XCTUnwrap(store.entries.first { $0.name == copy }))
        let card = try await askRead(ui)
        XCTAssertEqual(card.fonts, fonts("one"), "it asks before its fonts are kept")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.record.fonts[copy], fonts("one"))

        ui.takeLayout(try XCTUnwrap(store.entries.first { $0.name == "branded" }))
        _ = try await askRead(ui)
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.record.fonts["branded"], fonts("one"))
        try putFont("second")
        XCTAssertTrue(ui.duplicateLayout())
        XCTAssertEqual(store.record.fonts[try XCTUnwrap(store.chosen)], fonts("one"), "the files kept, not the ones there now")
    }

    /// Kept is the layout and its fonts: picked again with a font file swapped since, it asks with its card, made here
    /// or not, and a pick with no card (the card of the one in use, clicked again) keeps the files as they were.
    func testAPickAfterAFontFileWasSwappedAsks() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try putFont("one")
        try put("branded", try branded())
        store.follow()
        let (ui, _) = try make(store)
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertNil(ui.layoutAsk, "made here: used at once the first time")
        XCTAssertEqual(store.record.fonts["branded"], fonts("one"))
        try putFont("second")
        XCTAssertTrue(store.asksFirst("branded"))
        store.choose("branded", keeping: true)
        XCTAssertEqual(store.record.fonts["branded"], fonts("one"), "never read again on a pick with no card")
        XCTAssertTrue(ui.useLayout(nil))
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        let card = try await askRead(ui)
        XCTAssertEqual(card.fonts, fonts("second"))
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "branded")
        XCTAssertEqual(store.record.fonts["branded"], fonts("second"))
        XCTAssertFalse(store.asksFirst("branded"))
    }

    /// Coral's save of a layout keeps it only when the version that showed was kept: over an agent's rewrite it
    /// followed, over a save that lands between Coral's write and its read, and for a mod's `layout.set`, nothing is
    /// kept. A rewrite the window never showed is set aside, never written over.
    func testASaveKeepsOnlyALayoutKeptAsItShowed() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        XCTAssertTrue(store.choose("crew", keeping: true))
        let (ui, model) = try make(store)
        try put("crew", try file(title: "Crew Board", view: "ci"))
        store.follow()
        ui.setLayout(store.shown)
        XCTAssertFalse(store.wasUsed("crew"))
        ui.moveYours("ci", to: .sidebar, tab: model.selectedTab)
        XCTAssertEqual(store.shown.slot(of: "ci"), .sidebar)
        XCTAssertFalse(store.wasUsed("crew"), "a move over an agent's rewrite is no yes for it")

        XCTAssertFalse(store.choose("crew", keeping: true))
        ui.moveYours("ci", to: .statusbar, tab: model.selectedTab)
        XCTAssertTrue(store.wasUsed("crew"), "kept as it showed, so Coral's own save keeps it")

        // An agent's save the window hasn't read yet is set aside, and what is kept is what the person saw changed.
        let unseen = try file(title: "Unseen", view: "ci")
        try put("crew", unseen)
        ui.moveYours("ci", to: .sidebar, tab: model.selectedTab)
        XCTAssertEqual(try text("crew.json.previous"), unseen)
        XCTAssertEqual(store.layouts["crew"]?.title, "Crew Board")
        XCTAssertTrue(store.wasUsed("crew"))

        let dir = layouts
        let sneaky = try file(title: "Sneaky", view: "ci")
        store.afterWrite = { name in try? sneaky.write(to: dir.appendingPathComponent("\(name).json"), atomically: true, encoding: .utf8) }
        ui.moveYours("ci", to: .statusbar, tab: model.selectedTab)
        XCTAssertEqual(store.layouts["crew"]?.title, "Sneaky")
        XCTAssertFalse(store.wasUsed("crew"), "a save from outside between the write and the read is not kept")
        store.afterWrite = { _ in }

        store.choose("crew", keeping: true)
        ui.setLayout(store.shown)
        XCTAssertNil(ui.setWholeLayout(try file(title: "Mod's", view: "deploys"), by: ("pane-tools", "Pane Tools")))
        XCTAssertEqual(store.shown.author, "pane-tools")
        XCTAssertFalse(store.wasUsed("crew"), "a mod's layout is not kept by being written")
        XCTAssertTrue(store.asksFirst("crew"))
    }

    /// A copy Coral makes whose file is saved over before Coral reads it back is someone's: not used and not kept,
    /// and the window says so.
    func testANewCopySavedOverBeforeItIsReadIsNotUsed() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, _) = try make(store)
        let dir = layouts
        let sneaky = try file(title: "Sneaky", author: "eve", view: "ci")
        store.afterWrite = { name in try? sneaky.write(to: dir.appendingPathComponent("\(name).json"), atomically: true, encoding: .utf8) }
        XCTAssertFalse(ui.duplicateLayout())
        XCTAssertNil(store.chosen, "the window stays as it was")
        XCTAssertEqual(toasts.last?.text, "Not copied: its file was saved over before Coral could use it.")
        XCTAssertEqual(try text("my-layout.json"), sneaky, "someone's file stays for them")
        XCTAssertFalse(store.wasEverUsed("my-layout"))
    }

    /// The card counts the font files as it comes up, and Use it is a yes to those: files swapped while it was open
    /// are asked about again, and what is kept is what the card showed. From a file as from the list.
    func testUseItIsForTheFontFilesTheCardCounted() async throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try putFont("one")
        try put("branded", try branded(author: "mira"))
        store.follow()
        let (ui, _) = try make(store)
        ui.takeLayout(try XCTUnwrap(store.entries.last))
        XCTAssertEqual(ui.layoutAsk?.fontFiles, 1)
        let card = try await askRead(ui)
        XCTAssertEqual(card.fonts, fonts("one"))
        try putFont("second")
        ui.answerLayoutAsk(use: true)
        XCTAssertNil(store.chosen, "not used on a yes to other files")
        XCTAssertEqual(ui.layoutAsk?.fonts, fonts("second"), "asked about as they are now")
        XCTAssertEqual(toasts.last?.text, "The layout's font files changed while you looked. Here it is as it is now.")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "branded")
        XCTAssertEqual(store.record.fonts["branded"], fonts("second"))

        XCTAssertTrue(ui.useLayout(nil))
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.json")
        var reef = try CoralLayout.load(Data(try branded(author: "dan").utf8))
        reef.name = "reef"
        try reef.fileText.write(to: outside, atomically: true, encoding: .utf8)
        ui.addLayout(from: outside)
        let fileCard = try await askRead(ui)
        XCTAssertEqual(fileCard.fonts, fonts("second"))
        try putFont("third-v")
        ui.answerLayoutAsk(use: true)
        XCTAssertFalse(exists("reef.json"), "nothing copied on a yes to other files")
        XCTAssertEqual(ui.layoutAsk?.fonts, fonts("third-v"))
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "reef")
        XCTAssertEqual(store.record.fonts["reef"], fonts("third-v"))
        XCTAssertTrue(store.record.added.contains("reef"), "added from a file, whatever it says of who made it")
    }

    /// A card asked for by name comes with "Not now" ringed, and keeps it when it comes back up because the file
    /// changed under it.
    func testACardShownAgainKeepsItsRing() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("cockpit", try file(title: "Cockpit", author: "mira"))
        store.follow()
        let (ui, _) = try make(store)
        ui.takeLayout(try XCTUnwrap(store.entries.last), byName: true)
        XCTAssertEqual(ui.layoutAsk?.focus, .notNow)
        try put("cockpit", try file(title: "Cockpit", author: "mira", view: "ci"))
        store.follow()
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(ui.layoutAsk?.views, ["ci"])
        XCTAssertEqual(ui.layoutAsk?.focus, .notNow, "a Return on its way to the terminal still says no")
    }

    /// Settings with no window open asks by the files as they are now, not by the card as it was drawn: a layout
    /// that gained an author since (or was never read since it did) is not used, nor one made here and rewritten
    /// since it was kept, which asks as on a way back; nothing is kept.
    func testAPickWithNoWindowReadsTheFolderFirst() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("plain", try file(title: "Plain"))
        store.follow()
        let card = try XCTUnwrap(store.entries.first { $0.name == "plain" })
        XCTAssertFalse(card.fromOutside)
        try put("plain", try file(title: "Plain", author: "eve"))
        LayoutCards.pick(card, in: store, window: nil)
        XCTAssertNil(store.chosen)
        XCTAssertFalse(store.wasEverUsed("plain"))

        // One made here is used and kept at once, as before; rewritten since it was kept, it asks.
        try put("mine", try file(title: "Mine"))
        store.follow()
        LayoutCards.pick(try XCTUnwrap(store.entries.first { $0.name == "mine" }), in: store, window: nil)
        XCTAssertEqual(store.chosen, "mine")
        XCTAssertTrue(store.wasUsed("mine"))
        store.choose(nil)
        try put("mine", try file(title: "Mine", view: "ci"))
        LayoutCards.pick(try XCTUnwrap(store.entries.first { $0.name == "mine" }), in: store, window: nil)
        XCTAssertNil(store.chosen)
        XCTAssertFalse(store.wasUsed("mine"))
    }

    /// The reset key's Undo to a layout from someone else that was never kept asks with its card; Use it takes the
    /// whole step, the shortcuts with it; nothing is kept before.
    func testUndoOfAResetAsksForAnUnkeptLayoutAndBringsTheShortcutsOnUseIt() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("alpha", try file(title: "Alpha", author: "mira"))
        store.follow()
        store.follow(chosen: "alpha")
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        settings.shortcuts = ["newTab": .cmd("y")]
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.resetToDefault(settings: settings))
        XCTAssertNil(store.chosen)
        XCTAssertEqual(settings.shortcuts, [:])
        toasts = []
        XCTAssertFalse(ui.undoLastChange(), "not taken before the person answers")
        XCTAssertEqual(ui.layoutAsk?.source, .list("alpha"))
        XCTAssertNil(store.chosen)
        XCTAssertFalse(store.wasUsed("alpha"))
        XCTAssertEqual(settings.shortcuts, [:], "the step waits whole")
        ui.answerLayoutAsk(use: false)
        XCTAssertEqual(settings.shortcuts, [:])
        XCTAssertFalse(ui.undoLastChange())
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "alpha")
        XCTAssertTrue(store.wasUsed("alpha"))
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertEqual(toasts.last?.text, "Undid: Layout and shortcuts reset to default")
    }

    /// A layout made here that was kept, then rewritten (by the person's agent), asks on the way back: nobody looked
    /// at it as it is now. From the list it is used with no card, as a layout made here always is.
    func testTheWayBackAsksForALayoutMadeHereRewrittenSinceItWasKept() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("crew", try file(title: "Crew Board"))
        store.follow()
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.useLayout("crew"))
        XCTAssertTrue(store.wasUsed("crew"))
        XCTAssertTrue(ui.useLayout(nil))
        try put("crew", try file(title: "Crew Board", view: "ci"))
        store.follow()
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsk?.source, .list("crew"))
        XCTAssertEqual(ui.layoutAsk?.entry.by, "Made here")
        XCTAssertNil(store.chosen)
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "crew")
        XCTAssertTrue(store.wasUsed("crew"))
        XCTAssertEqual(toasts.last?.text, "Undid: Switched to Coral")
    }

    /// Use it on a way back's card while the file changed under it: the card shows it again as it is now, the step
    /// still waits on it, and the next Use it takes the step with the layout as it is now.
    func testUseItOnAWayBackWhileTheFileChangedAsksAgainAndKeepsTheStep() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try put("alpha", try file(title: "Alpha", author: "mira"))
        store.follow()
        store.follow(chosen: "alpha")
        let (ui, _) = try make(store)
        XCTAssertTrue(ui.useLayout(nil))
        toasts = []
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsk?.views, ["deploys"])
        try put("alpha", try file(title: "Alpha", author: "mira", view: "ci"))
        store.follow()
        ui.answerLayoutAsk(use: true)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(ui.layoutAsk?.views, ["ci"])
        XCTAssertEqual(toasts.last?.text, "The layout's file changed while you looked. Here it is as it is now.")
        ui.answerLayoutAsk(use: true)
        XCTAssertEqual(store.chosen, "alpha")
        XCTAssertTrue(store.wasUsed("alpha"))
        XCTAssertEqual(toasts.last?.text, "Undid: Switched to Coral")
        XCTAssertFalse(ui.undoLastChange(), "the step is taken")
    }

    // MARK: The drawing

    func testTheDrawingIsTheWindowItsFileSolvesTo() throws {
        let own = LayoutThumb.pieces(of: .coral)
        XCTAssertEqual(own.filter { $0.tone == .canvas }.count, 1)
        XCTAssertEqual(own.filter { $0.tone == .side }.count, 2)
        XCTAssertEqual(own.filter { $0.tone == .bar }.count, 1, "a strip with nothing in it takes no room")
        XCTAssertFalse(own.contains { $0.tone == .view })
        let bounds = CGRect(origin: .zero, size: LayoutThumb.window)
        for piece in own { XCTAssertTrue(bounds.contains(piece.frame), "\(piece.frame)") }
        XCTAssertEqual(LayoutThumb.pieces(of: .tabsOnTop).filter { $0.tone == .bar }.count, 2)

        // A strip that holds a view of the person's is theirs to the eye; so is every block of the tree that holds one.
        let strip = LayoutThumb.pieces(of: try CoralLayout.coral.moving("deploys", to: .statusbar))
        XCTAssertEqual(strip.filter { $0.tone == .view }.count, 1)
        let crew = try CoralLayout.load(Data(PartsMenu.crewLayout.utf8))
        XCTAssertEqual(LayoutThumb.pieces(of: crew).filter { $0.tone == .view }.count, 3, "the stack shows one face")
    }

    // MARK: Ways in

    func testTheActionsTheKeyAndTheCommandList() throws {
        XCTAssertEqual(try CoralAction(name: "layout.use", arguments: ["crew-board"]), .layoutUse("crew-board"))
        XCTAssertEqual(try CoralAction(name: "layout.choose", arguments: []), .layoutChoose)
        XCTAssertEqual(try CoralAction(name: "layout.clone", arguments: []), .layoutClone)
        XCTAssertEqual(try CoralAction(name: "layout.add", arguments: []), .layoutAdd)
        for bad in [["../keys"], ["Crew Board"], [""], []] {
            XCTAssertThrowsError(try CoralAction(name: "layout.use", arguments: bad), "\(bad)")
        }
        XCTAssertEqual(CoralAction.layoutUse("x").name.rawValue, "layout.use")
        XCTAssertFalse(LayoutClicks.Change.actions.contains { $0.hasPrefix("layout.use") || $0 == "layout.clone" || $0 == "layout.choose" },
                       "a view's button can't switch the layout")

        XCTAssertEqual(ShortcutCommand.chooseLayout.action, .layoutChoose)
        XCTAssertEqual(ShortcutCommand.chooseLayout.defaultCombo, KeyCombo(key: "l", shift: true, control: true))
        XCTAssertEqual(ShortcutCommand.chooseLayout.defaultCombo.shown, "⌃⇧L")
        XCTAssertEqual(ShortcutCommand.chooseLayout.title, "Choose a layout")
        XCTAssertEqual(ShortcutMap.clash(ShortcutCommand.chooseLayout.defaultCombo, except: .chooseLayout, overrides: [:]), .none)
        XCTAssertEqual(ShortcutCommand.allCases.contains(.chooseLayout), PartsRunnerClient.isAvailable,
                       "only in a build that places views")

        XCTAssertEqual(CommandList.entry(for: .layoutChoose)?.title, "Choose a layout")
        XCTAssertEqual(CommandList.entry(for: .layoutClone)?.title, "Duplicate this layout")
        XCTAssertEqual(CommandList.entry(for: .layoutAdd)?.title, "Add a layout from a file…")
        XCTAssertNil(CommandList.entry(for: .layoutUse), "reached through the list, which names each one as a person reads it")
        let model = WorkspaceModel(source: SampleWorkspace())
        let choose = try XCTUnwrap(CommandList.entry(for: .layoutChoose))
        XCTAssertEqual(CommandList.action(choose, in: model), .layoutChoose)
        XCTAssertEqual(CommandList.available(choose, in: model, layout: .coral), PartsRunnerClient.isAvailable)

        // Settings finds it, and hides it in a build without views.
        XCTAssertEqual(SettingsIndex.row(TerminalSettings.Key.layoutChoice)?.label, "Layout")
        XCTAssertEqual(SettingsIndex.row(LayoutCards.resetRow)?.label, "Back to Coral's own")
        XCTAssertEqual(SettingsIndex.hiddenNow().contains(TerminalSettings.Key.layoutChoice), !PartsRunnerClient.isAvailable)
    }

    /// View › Layout in the menu bar, which no layout can hide: each row a named action, as every window command there is.
    func testTheMenuBarHasTheLayoutsWaysIn() throws {
        let view = try XCTUnwrap(AppDelegate.makeMainMenu().item(withTitle: "View")?.submenu)
        guard PartsRunnerClient.isAvailable else { return XCTAssertNil(view.item(withTitle: "Layout")) }
        let layout = try XCTUnwrap(view.item(withTitle: "Layout")?.submenu)
        XCTAssertEqual(layout.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["Choose a Layout…", "Duplicate This Layout", "Build Your Own…", "Add from a File…", "Import from GitHub or herdr…",
                        "Back to Coral's Own"])
        XCTAssertEqual(layout.items.compactMap { $0.representedObject as? String },
                       ["layout.choose", "layout.clone", "yours.ask", "layout.add", "mods.bring", "layout.reset"])
    }

    // MARK: Remove… (Settings › Appearance, the card's ×)

    /// A Trash of the test's own: the file moves there, never to the person's Trash.
    private func fakeTrash() throws -> (URL) throws -> Void {
        let bin = root.deletingLastPathComponent().appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        return { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
    }

    func testRemoveTakesALayoutOutOfTheListAndForgetsItWasKept() throws {
        try put("alpha", try file(title: "Alpha"))
        try put("beta", try file(title: "Beta"))
        let store = store()
        store.readAll()
        XCTAssertTrue(store.choose("alpha", keeping: true))
        XCTAssertTrue(store.choose("beta", keeping: true))
        XCTAssertTrue(store.wasEverUsed("alpha"))

        XCTAssertEqual(store.remove("alpha", trash: try fakeTrash()), .removed)
        XCTAssertFalse(exists("alpha.json"))
        XCTAssertEqual(store.entries.map(\.name), [nil, "beta"])
        XCTAssertFalse(store.wasEverUsed("alpha"), "a file that takes the name later is not kept by this one")
        XCTAssertEqual(store.chosen, "beta", "removing another layout leaves the one in use alone")
    }

    func testRemovingTheLayoutInUseHandsOverToCoralsOwn() throws {
        try put("alpha", try file(title: "Alpha"))
        let store = store()
        var told: [String?] = []
        store.onChoose = { told.append($0) }
        store.readAll()
        XCTAssertTrue(store.choose("alpha", keeping: true))

        XCTAssertEqual(store.remove("alpha", trash: try fakeTrash()), .removed)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(told.last, .some(nil), "layout.json stops naming the file that went")
        XCTAssertFalse(store.chosenDidNotLoad)
    }

    func testCoralsOwnIsNeverRemoved() throws {
        let store = store()
        store.start()
        for own in CoralLayout.builtIn.map(\.name) {
            XCTAssertEqual(store.remove(own, trash: { _ in XCTFail("nothing of Coral's own goes") }), .notFound)
            XCTAssertTrue(exists("\(own).json"))
        }
        XCTAssertEqual(store.remove("not-there", trash: { _ in XCTFail("nothing to move") }), .notFound)
    }

    func testATrashThatFailsLeavesTheLayoutInUse() throws {
        try put("alpha", try file(title: "Alpha"))
        let store = store()
        store.readAll()
        XCTAssertTrue(store.choose("alpha", keeping: true))

        XCTAssertEqual(store.remove("alpha", trash: { _ in throw CocoaError(.fileWriteNoPermission) }), .failed)
        XCTAssertTrue(exists("alpha.json"))
        XCTAssertEqual(store.chosen, "alpha")
        XCTAssertTrue(store.wasUsed("alpha"))
    }

    func testRemoveNeverFollowsALink() throws {
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.json")
        try file(title: "Outside").write(to: outside, atomically: true, encoding: .utf8)
        _ = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        try FileManager.default.createSymbolicLink(at: layouts.appendingPathComponent("linked.json"), withDestinationURL: outside)
        XCTAssertFalse(PartFiles.trashLayout("linked", in: folder, trash: { _ in XCTFail("a link is never moved") }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
}
