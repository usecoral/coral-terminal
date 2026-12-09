import Darwin
import XCTest
@testable import CoralTerminal

/// P4.4 (docs/36 §10.4, §10.5): the way home. ⌃⌥⇧Esc can be given to nothing else and puts Coral's own
/// layout and shortcuts back, with one Undo; and an edit to one of Coral's own layout files becomes a layout of its
/// own in the list while Coral's own comes back (L9). Every test uses its own temp folder, never the person's.
@MainActor
final class WayHomeTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var toasts: [Toast] = []
    private var said: [String] = []

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "home.XXXXXX").utf8CString)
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

    /// A window over `store`, whose toasts show as the window's do: the model holds the one on screen.
    private func make(_ store: YoursLayout) throws -> (ui: WorkspaceUI, model: WorkspaceModel) {
        let suite = "WayHomeTests-\(UUID().uuidString)"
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

    /// Coral's own layout with one view of the person's in `slot`, as a file would say it.
    private func edit(_ slot: LayoutSlot) throws -> String {
        try CoralLayout.coral.moving("deploys", to: slot).fileText
    }

    // MARK: The reset key

    func testNothingCanTakeTheResetKeys() throws {
        let keys: NSEvent.ModifierFlags = [.control, .option, .shift]
        XCTAssertTrue(ResetKey.matches(keyCode: 53, modifiers: keys))
        XCTAssertTrue(ResetKey.matches(keyCode: 53, modifiers: keys.union([.capsLock, .function, .numericPad])))
        XCTAssertFalse(ResetKey.matches(keyCode: 53, modifiers: keys.union(.command)))
        XCTAssertFalse(ResetKey.matches(keyCode: 53, modifiers: [.control, .option]))
        XCTAssertFalse(ResetKey.matches(keyCode: 53, modifiers: []), "plain Esc stays Esc")
        XCTAssertFalse(ResetKey.matches(keyCode: 36, modifiers: keys))

        // Esc is no key a shortcut can name: not from a press (Settings › Keyboard shortcuts records presses)…
        XCTAssertNil(KeyLayout.shortcutKey(commandHeld: false, command: "\u{1B}", plain: "\u{1B}", latin: { nil }))
        XCTAssertNil(KeyCombo.keyName(code: 53, layout: ""))
        // …and not in the keys file, by any spelling.
        for words in ["ctrl+opt+shift+escape", "ctrl+opt+shift+esc", "ctrl+opt+shift+\u{1B}", "cmd+\u{1B}", "ctrl+\u{7F}"] {
            XCTAssertNil(KeysFile.combo(words), words.debugDescription)
        }
        XCTAssertNil(KeysFile.decode(Data(#"{"api":1,"keys":{"newTab":"ctrl+opt+shift+escape"}}"#.utf8)))
        XCTAssertNil(KeysFile.decode(Data(#"{"api":1,"keys":{"newTab":"ctrl+opt+shift+\u001b"}}"#.utf8)))
    }

    func testTheResetKeyPutsCoralsLayoutAndShortcutsBackWithOneUndo() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        settings.shortcuts = ["newTab": .cmd("y")]
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
        let theirs = try text("my-layout.json")
        toasts = []

        XCTAssertTrue(ui.resetToDefault(settings: settings))
        // Another layout fades in: what is in use changes at once, what is drawn a moment later.
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertNil(store.chosen)
        XCTAssertEqual(settings.shortcuts, [:])
        // Their layout stays in the list as it was; their keys file is set aside, never deleted, and Coral's own is
        // written beside it.
        XCTAssertEqual(try text("my-layout.json"), theirs)
        XCTAssertFalse(exists("my-layout.json.previous"))
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys))), KeysFile.Contents())
        let aside = try Data(contentsOf: folder.url.appendingPathComponent("keys.json.previous"))
        XCTAssertEqual(KeysFile.decode(aside)?.keys, ["newTab": .cmd("y")])
        XCTAssertEqual(toasts.map(\.text), ["Layout and shortcuts reset to default"])
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(said.last, "Layout and shortcuts reset to default")

        // Pressed again while that toast shows: nothing is left to put back, and its Undo stays.
        XCTAssertFalse(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.count, 1)

        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys)))?.keys, ["newTab": .cmd("y")])
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertEqual(try text("my-layout.json"), theirs)
    }

    func testTheResetKeySaysWhatItPutBack() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        let (ui, model) = try make(store)

        // Nothing to put back: it says so, and sets nothing aside.
        XCTAssertFalse(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.map(\.text), ["Layout and shortcuts are already the default"])
        XCTAssertNil(toasts.last?.action)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("keys.json.previous").path))

        // Shortcuts alone.
        settings.shortcuts = ["newTab": .cmd("y")]
        XCTAssertTrue(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.last?.text, "Shortcuts reset to default")
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(settings.shortcuts, [:])

        // The layout alone.
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        XCTAssertTrue(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.last?.text, "Layout reset to default")
        XCTAssertEqual(ui.layoutAsFiled, .coral)
    }

    /// A keys file with entries that don't apply (a newer version's, a reserved key) is set aside whole, and Undo
    /// brings every word of it back.
    func testShortcutsSetAsideComeBackAsTheyWere() throws {
        try folder.prepare()
        let written = #"{"api":1,"keys":{"later":"cmd+j","newTab":"cmd+y","closeTab":"cmd+q"}}"#
        try Data(written.utf8).write(to: folder.url.appendingPathComponent("keys.json"))
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertNotNil(settings.keysFileNotes["closeTab"])

        let undo = try XCTUnwrap(settings.setShortcutsAside())
        XCTAssertEqual(settings.shortcuts, [:])
        XCTAssertEqual(settings.keysFileNotes, [:])
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent("keys.json.previous"), encoding: .utf8), written)
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys))), KeysFile.Contents())
        XCTAssertNil(settings.setShortcutsAside(), "all defaults: nothing to set aside")

        undo()
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertNotNil(settings.keysFileNotes["closeTab"])
        // The file says what it said: the shortcut in force, the one that doesn't apply and the newer version's.
        XCTAssertEqual(KeysFile.decode(try XCTUnwrap(folder.read(.keys))), KeysFile.decode(Data(written.utf8)))
    }

    // MARK: Coral's own files

    func testAnEditToCoralsOwnBecomesALayoutOfItsOwnAndCoralsOwnComesBack() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let own = try text("coral.json")
        XCTAssertEqual(try text("tabs-on-top.json"), CoralLayout.tabsOnTop.fileText)

        // Someone edits Coral's own file. The edit is kept as a layout in the list, and is not the one in use.
        let first = try edit(.statusbar)
        try first.write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)
        store.follow()
        XCTAssertEqual(try text("coral.json"), own)
        XCTAssertEqual(try text("coral-edited.json"), first)
        XCTAssertEqual(store.shown, .coral)
        XCTAssertEqual(store.layouts["coral-edited"]?.slot(of: "deploys"), .statusbar)
        XCTAssertEqual(store.entries.map(\.title), ["Coral", "coral-edited"])
        XCTAssertEqual(store.entries.last?.by, "Made here")
        XCTAssertEqual(store.keptEdits, ["coral-edited"], "the window says so, with a way to use it")
        XCTAssertFalse(exists("coral-edited.json.previous"))

        // Following again moves nothing: both files are what they should be.
        store.follow()
        XCTAssertEqual(try text("coral-edited.json"), first)
        XCTAssertFalse(exists("coral.json.previous"))
        XCTAssertEqual(store.keptEdits, ["coral-edited"])

        // The window offers it, and using it is one step.
        let (ui, _) = try make(store)
        ui.layoutEditKept("coral-edited")
        XCTAssertEqual(toasts.last?.text, "Edit kept as a new layout: coral-edited")
        XCTAssertEqual(toasts.last?.action, "Use it")
        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        XCTAssertEqual(store.chosen, "coral-edited")
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
    }

    /// An edit to Coral's own file starts from Coral's own, not from what the person has made. So it is never the
    /// layout in use, however often it is made: each is a layout of its own in the list, and theirs stays as it is.
    func testAnEditNeverTakesThePlaceOfTheLayoutInUse() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let own = try text("coral.json")
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        let theirs = try text("my-layout.json")

        // An agent edits Coral's own, three times over, the last time with something that is no layout.
        for (words, name) in [(try edit(.sidebar), "coral-edited"), (try edit(.topbar), "coral-edited-2"), ("{ not a layout", "coral-edited-3")] {
            try Data(words.utf8).write(to: layouts.appendingPathComponent("coral.json"))
            store.follow()
            XCTAssertEqual(try text("coral.json"), own)
            XCTAssertEqual(try text("my-layout.json"), theirs)
            XCTAssertEqual(try text("\(name).json"), words, "the edit is kept, under a name of its own")
            XCTAssertEqual(store.chosen, "my-layout")
            XCTAssertEqual(store.shown.slot(of: "deploys"), .statusbar)
        }
        XCTAssertEqual(store.keptEdits, ["coral-edited", "coral-edited-2"])
        // The one that is no layout has its reason beside it, as any save has, and is not in the list.
        XCTAssertTrue(try text("coral-edited-3.error").hasPrefix("error: layout: "))
        XCTAssertEqual(store.entries.compactMap(\.name), ["coral-edited", "coral-edited-2", "my-layout"])
        XCTAssertFalse(exists("coral.json.previous"))
    }

    // MARK: Nothing in the folder stops the way home

    /// A folder put under the name a file is set aside to (copied in with a stranger's layout) would refuse the
    /// rename. It is moved out of the way itself, with what it holds, and the key does all it does. The layout needs
    /// nothing of `layouts/` to come back: Coral's own is in the app, and which one is in use is the settings' to say.
    func testNothingInTheFolderStopsTheResetKey() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        settings.shortcuts = ["newTab": .cmd("y")]
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        let theirs = try text("my-layout.json")
        let planted = folder.url.appendingPathComponent("keys.json.previous")
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: false)
        try "kept".write(to: planted.appendingPathComponent("inside.txt"), atomically: true, encoding: .utf8)
        // And the layouts folder made read-only, which would stop every write and rename in it.
        XCTAssertEqual(chmod(layouts.path, 0o500), 0)

        XCTAssertTrue(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.last?.text, "Layout and shortcuts reset to default")
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertEqual(settings.shortcuts, [:])
        XCTAssertEqual(try text("my-layout.json"), theirs)
        let aside = try Data(contentsOf: folder.url.appendingPathComponent("keys.json.previous"))
        XCTAssertEqual(KeysFile.decode(aside)?.keys, ["newTab": .cmd("y")])
        // What was in the way is still there, under another name.
        let moved = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.contains(".previous.") }
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(try String(contentsOf: folder.url.appendingPathComponent(moved[0]).appendingPathComponent("inside.txt"), encoding: .utf8), "kept")
        // The folder is the person's own again the next time it is read.
        store.readAll()
        var info = stat()
        XCTAssertEqual(lstat(layouts.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o7777, 0o700)
    }

    /// Pressed twice with something changed in between: each press and each change is one step, so the first Undo is
    /// never lost under the second toast. ⌘Z walks back through all of them.
    func testEveryPressAndEveryChangeIsOneStepBack() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let settings = TerminalSettings(database: try .inMemory(), folder: folder)
        settings.shortcuts = ["newTab": .cmd("y")]
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        let theirs = try text("my-layout.json")
        XCTAssertTrue(ui.resetToDefault(settings: settings))

        // On Coral's own again, a change makes another layout of theirs: the first stays in the list.
        ui.moveYours("ci", to: .statusbar, tab: model.selectedTab)
        XCTAssertEqual(store.chosen, "my-layout-2")
        XCTAssertEqual(store.entries.map(\.title), ["Coral", "My layout", "My layout 2"])
        XCTAssertTrue(ui.resetToDefault(settings: settings))
        XCTAssertEqual(toasts.last?.text, "Layout reset to default")
        XCTAssertEqual(ui.layoutAsFiled, .coral)

        // The toast's Undo takes the second press back…
        try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(toasts.last).id))()
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "ci"), .statusbar)
        XCTAssertEqual(toasts.last?.text, "Undid: Layout reset to default")
        XCTAssertNil(toasts.last?.action)
        // …then ⌘Z the move before it, then the first press, then the first move. And then there is nothing left.
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertFalse(exists("my-layout-2.json"), "the copy the move made goes with the move")
        XCTAssertEqual(settings.shortcuts, [:])
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(try text("my-layout.json"), theirs)
        XCTAssertEqual(store.chosen, "my-layout")
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
        XCTAssertEqual(settings.shortcuts, ["newTab": .cmd("y")])
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsFiled, .coral)
        XCTAssertFalse(exists("my-layout.json"))
        XCTAssertEqual(store.entries, [.own])
        XCTAssertNil(ui.lastChangeAt)
        XCTAssertFalse(ui.undoLastChange())
    }

    // MARK: Always one step back (P3.7)

    /// The layout file changed and the window didn't write it (an agent's save): the window says what changed, with
    /// Undo, and Undo writes the file back as it was.
    func testAChangeMadeByAnAgentEndsInAToastWithUndo() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        // The person is on a layout of their own, and an agent saves its file.
        try CoralLayout.coral.fileText.write(to: layouts.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        store.follow()
        XCTAssertTrue(store.choose("mine", keeping: true))
        let (ui, _) = try make(store)
        let plain = ui.layoutAsFiled
        try edit(.sidebar).write(to: layouts.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
        store.follow()
        // What the window's own watcher does when the store changes by a save that wasn't Coral's.
        XCTAssertFalse(store.wroteItself("mine"))
        let new = store.shown
        ui.followFile(new)
        XCTAssertEqual(toasts.map(\.text), ["deploys added to the sidebar"])
        XCTAssertEqual(toasts.last?.action, "Undo")
        XCTAssertEqual(toasts.last?.key, "⌘Z")
        XCTAssertEqual(toasts.last?.seconds, 10)
        XCTAssertEqual(said.last, "deploys added to the sidebar")
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .sidebar)

        // The same layout again says nothing.
        ui.followFile(new)
        XCTAssertEqual(toasts.count, 1)

        // A run of saves while the toast shows is one step, from before the first to after the last.
        for slot in [LayoutSlot.topbar, .statusbar] {
            try edit(slot).write(to: layouts.appendingPathComponent("mine.json"), atomically: true, encoding: .utf8)
            store.follow()
            ui.followFile(store.shown)
        }
        XCTAssertEqual(toasts.last?.text, "deploys added to the status bar")
        XCTAssertTrue(ui.changeToastShows)

        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsFiled, plain)
        XCTAssertEqual(try CoralLayout.load(Data(try text("mine.json").utf8)).views, [], "the file is written back as it was")
        XCTAssertTrue(store.wroteItself("mine"), "the Undo was Coral's own write: no other window says it again")
        XCTAssertEqual(toasts.last?.text, "Undid: deploys added to the status bar")
        XCTAssertNil(ui.lastChangeAt)
    }

    /// An Undo that can't write the layout back says why and stays the newest step, to try again.
    func testAnUndoThatFailsStaysToTryAgain() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        ui.moveYours("deploys", to: .sidebar, tab: model.selectedTab)
        store.available = { false }
        XCTAssertFalse(ui.undoLastChange())
        XCTAssertEqual(toasts.last?.text, "This layout is a sample. Nothing was moved.")
        XCTAssertNotNil(ui.lastChangeAt)
        store.available = { true }
        XCTAssertTrue(ui.undoLastChange())
        XCTAssertEqual(ui.layoutAsFiled.slot(of: "deploys"), .statusbar)
    }

    /// Another layout chosen somewhere else (Settings › Tabs, `layout.json`): the steps of one are not taken back over
    /// the other.
    func testStepsDoNotFollowToAnotherLayout() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let (ui, model) = try make(store)
        ui.moveYours("deploys", to: .statusbar, tab: model.selectedTab)
        XCTAssertNotNil(ui.lastChangeAt)
        ui.setLayout(.tabsOnTop)
        XCTAssertNil(ui.lastChangeAt)
        XCTAssertFalse(ui.undoLastChange())
    }

    func testAChangeIsNamedByWhatItDid() throws {
        let name: (String) -> String = { $0.capitalized }
        let own = CoralLayout.coral
        let side = try own.moving("deploys", to: .sidebar)
        XCTAssertEqual(LayoutChange.words(from: own, to: side, name: name), "Deploys added to the sidebar")
        XCTAssertEqual(LayoutChange.words(from: side, to: try side.moving("deploys", to: .topbar), name: name), "Deploys moved to the top bar")
        XCTAssertEqual(LayoutChange.words(from: side, to: own, name: name), "Deploys removed from the window")
        // More than one thing, or something that is no view's place (a size, Coral's own pieces): no guess.
        XCTAssertEqual(LayoutChange.words(from: own, to: try side.moving("ci", to: .statusbar), name: name), "Layout changed")
        var wider = side
        wider.sidebar = wider.sidebar.map { $0.view == nil ? $0 : .yours(LayoutView("deploys", height: 300)) }
        XCTAssertEqual(LayoutChange.words(from: side, to: wider, name: name), "Layout changed")
        // A view added by a file that also takes one of Coral's own out of the bar is not just "added".
        var more = side
        more.topbar.trailing.removeAll { $0 == .servers }
        XCTAssertEqual(LayoutChange.words(from: own, to: more, name: name), "Layout changed")
        // The person's version is called another name than Coral's own: that is no change.
        var named = side
        named.name = "coral-edited"
        XCTAssertEqual(LayoutChange.words(from: own, to: named, name: name), "Deploys added to the sidebar")
    }

    /// ⌘Z takes back the newer of a tab's move and a change to the window.
    func testUndoTakesBackWhicheverIsNewer() {
        let early = ContinuousClock.now, late = early + .seconds(1)
        XCTAssertEqual(WorkspaceUI.newest(move: early, change: late), .change)
        XCTAssertEqual(WorkspaceUI.newest(move: late, change: early), .move)
        XCTAssertEqual(WorkspaceUI.newest(move: early, change: nil), .move)
        XCTAssertEqual(WorkspaceUI.newest(move: nil, change: early), .change)
        XCTAssertNil(WorkspaceUI.newest(move: nil, change: nil))
    }

    /// A toast stays while the pointer is on it and goes once the pointer has left.
    func testAToastStaysWhileThePointerIsOnIt() async throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let toast = Toast(text: "deploys added to the sidebar", action: "Undo", seconds: 0.05)
        model.showToast(toast)
        model.holdToast(toast.id, true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.toast?.id, toast.id)
        model.holdToast(toast.id, false)
        let gone = try await eventually(timeout: .seconds(5)) { model.toast == nil }
        XCTAssertTrue(gone)
    }

    // MARK: Safe start

    func testSafeStartIsOptionByItself() {
        XCTAssertTrue(SafeStart.held(.option))
        XCTAssertTrue(SafeStart.held([.option, .capsLock]))
        XCTAssertFalse(SafeStart.held([]))
        XCTAssertFalse(SafeStart.held([.option, .command]))
        XCTAssertFalse(SafeStart.held([.option, .shift]))
        XCTAssertFalse(SafeStart.isOn, "never under the tests")
    }

    func testAnEditMadeWhileCoralWasNotRunningIsKeptToo() throws {
        let store = store()
        store.start()
        store.stop()
        let own = try text("coral.json")
        let theirs = try edit(.statusbar)
        try theirs.write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)

        let next = self.store()
        next.start()
        defer { next.stop() }
        XCTAssertEqual(try text("coral.json"), own)
        XCTAssertEqual(try text("coral-edited.json"), theirs)
        XCTAssertEqual(next.shown, .coral)
        XCTAssertEqual(next.layouts["coral-edited"]?.slot(of: "deploys"), .statusbar)
    }

    /// An edit that doesn't load is kept as much as one that does: it is refused under its new name, with the reason
    /// beside it, and the window keeps Coral's own.
    func testAnEditThatDoesNotLoadIsMovedAndRefusedAsAnySaveIs() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        try "{ not a layout".write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)
        store.follow()
        XCTAssertEqual(try text("coral.json"), CoralLayout.coral.fileText)
        XCTAssertEqual(try text("coral-edited.json"), "{ not a layout")
        XCTAssertEqual(store.shown, .coral)
        XCTAssertNotNil(store.problems["coral-edited"])
        XCTAssertEqual(store.keptEdits, [], "nothing to offer: it is no layout")
        XCTAssertTrue(try text("coral-edited.error").hasPrefix("error: layout: "))
    }

    /// An update changes what Coral's own layout says. The file the older Coral wrote is replaced, and is nobody's
    /// edit: Coral kept a hash of what it wrote.
    func testAFileAnOlderCoralWroteIsReplacedNotKept() throws {
        let older = try edit(.statusbar)
        let hash = DotfileWriter.sha256(Data(older.utf8))
        let layouts = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        try older.write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)
        try #"{"coral":"\#(hash)"}"#.write(to: layouts.appendingPathComponent(".own.json"), atomically: true, encoding: .utf8)

        let store = store()
        store.start()
        defer { store.stop() }
        XCTAssertEqual(try text("coral.json"), CoralLayout.coral.fileText)
        XCTAssertFalse(exists("coral-edited.json"))
        XCTAssertEqual(store.shown, .coral)

        // And the hash is of what is there now: the same file edited next is an edit.
        try older.write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)
        store.follow()
        XCTAssertEqual(try text("coral-edited.json"), older)
    }

    /// A folder from before Coral kept hashes: a file that differs is replaced, as every edit was then, so the first
    /// start after an update never turns an old default into a layout in the person's list.
    func testAFileFromBeforeHashesWereKeptIsReplaced() throws {
        let layouts = try XCTUnwrap(PartFiles.layoutsURL(in: folder))
        try edit(.statusbar).write(to: layouts.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)
        let store = store()
        store.start()
        defer { store.stop() }
        XCTAssertEqual(try text("coral.json"), CoralLayout.coral.fileText)
        XCTAssertFalse(exists("coral-edited.json"))
        XCTAssertTrue(exists(".own.json"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: layouts.path).sorted(),
                       [".own.json", "coral.json", "tabs-on-top.json"])
    }

    /// A link put in the place of Coral's own is moved by its name, never followed: what it points at is untouched,
    /// Coral's own is a plain file again, and the link is refused under its new name, as any link is.
    func testALinkInPlaceOfCoralsOwnIsMovedNotFollowed() throws {
        let store = store()
        store.start()
        defer { store.stop() }
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.json")
        let theirs = try edit(.statusbar)
        try theirs.write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: layouts.appendingPathComponent("coral.json"))
        try FileManager.default.createSymbolicLink(at: layouts.appendingPathComponent("coral.json"), withDestinationURL: outside)
        store.follow()

        var info = stat()
        XCTAssertEqual(lstat(layouts.appendingPathComponent("coral.json").path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(try text("coral.json"), CoralLayout.coral.fileText)
        XCTAssertEqual(lstat(layouts.appendingPathComponent("coral-edited.json").path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), theirs)
        XCTAssertEqual(store.shown, .coral)
        XCTAssertEqual(store.problems["coral-edited"], "coral-edited.json is a link: plain files only")
    }
}
