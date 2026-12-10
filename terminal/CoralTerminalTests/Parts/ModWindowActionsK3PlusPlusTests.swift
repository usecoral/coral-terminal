import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// K3++ · what K3+ left for later (docs/39 "As built (K3++)"): only what is the person's own already. herdr's
/// `app.help` is Settings › Keyboard shortcuts, `app.whats_new` is About's What's new page, `overlay.close` is a floating
/// panel's × or the peek's Esc, `<mod>.<command>` is the mod's own ⌘K row, and a layout menu's
/// `terminal.right_click { to }` sets where right-clicks go. Stand-in windows only; nothing reads the person's own.
@MainActor
final class ModWindowActionsK3PlusPlusTests: XCTestCase {
    private var window: TestModWindow!
    private let w1 = AnyHashable("w1")
    private var logged: [String] = []
    private var sent: [(String, String, AnyHashable)] = []

    override func setUp() async throws {
        let layout = try CoralLayout.load(Data(#"""
        { "name": "mine", "api": 1,
          "columns": ["coral/sidebar", "coral/canvas", "coral/inspector"],
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": { "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
                      "trailing": ["coral/pick", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"] },
          "floating": [{ "mod": "shepherdr", "width": 320, "height": 160 }] }
        """#.utf8))
        window = try TestModWindow("w1", layout: layout)
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.resetRates()
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.log = { [weak self] _, line in self?.logged.append(line) }
        ModWindowActions.sendCommand = { [weak self] command, mod, window in self?.sent.append((command, mod, window)) }
    }

    override func tearDown() async throws {
        ModWindowActions.stillMay = ModWindowActions.liveStillMay
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModWindowActions.log = { _, _ in }
        ModWindowActions.sendCommand = { PartsManager.shared.sendCommand($0, of: $1, window: $2) }
    }

    private static let manifestText = #"""
    { "id": "shepherdr", "name": "Shepherdr", "kind": "mod", "version": "1.0.0", "api": 1,
      "keys": { "go": { "title": "Go to the board" }, "refresh": { "title": "Refresh the herd" } } }
    """#

    private func context(_ kind: ModActivation? = .press, copy: String = "shepherdr") throws -> ModEffectContext {
        ModEffectContext(mod: "shepherdr", copy: copy, event: "go", activation: kind.map { ModActivationGrant($0) }, project: "core-api",
                         window: w1, manifest: try PartManifest.read(Data(Self.manifestText.utf8)), stale: false, answer: { _, _ in false })
    }

    private func run(_ name: String, _ args: [String: JSONValue] = [:], _ kind: ModActivation? = .press, copy: String = "shepherdr") throws {
        ModWindowActions.run(PartAction(name, args: args), context: try context(kind, copy: copy))
    }

    private func list(_ actions: [PartAction]) throws -> PartAction { try XCTUnwrap(PartAction.list(.array(actions.map(\.value)))) }

    private func refused(_ words: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(logged.contains { $0.contains(words) }, "no refusal with \(words) in \(logged)", file: file, line: line)
    }

    // MARK: The registry

    /// Each new name has its tier, says whether it opens or moves, parses as the command line gives it, is known to the
    /// check and listed in the guide; none is a new ⌘K row (the person's own is where it was).
    func testTheNewNamesTiersAndWords() throws {
        let names: [CoralAction.Name] = [.appHelp, .appWhatsNew, .overlayClose]
        for name in names {
            XCTAssertEqual(name.fromViews, .free, name.rawValue)
            XCTAssertTrue(name.byName, name.rawValue)
            XCTAssertTrue(PartCheck.knownActions.contains(name.rawValue), name.rawValue)
            XCTAssertTrue(PartGuide.freeActions.map { String($0.split(separator: " ")[0]) }.contains(name.rawValue), name.rawValue)
            XCTAssertNil(CommandList.entry(for: name), name.rawValue)
        }
        XCTAssertTrue(CoralAction.Name.appHelp.opensOrMoves)
        XCTAssertTrue(CoralAction.Name.appWhatsNew.opensOrMoves)
        XCTAssertFalse(CoralAction.Name.overlayClose.opensOrMoves, "a view may close itself on its own Esc")
        XCTAssertEqual(try CoralAction(name: "app.help"), .settingsOpen(.keyboardShortcuts))
        XCTAssertEqual(try CoralAction(name: "app.whats_new"), .appWhatsNew)
        XCTAssertEqual(try CoralAction(name: "overlay.close"), .overlayClose(nil))
        XCTAssertEqual(try CoralAction(name: "overlay.close", arguments: ["terminal-peek"]), .overlayClose("terminal-peek"))
        XCTAssertThrowsError(try CoralAction(name: "overlay.close", arguments: ["consent"]), "no other overlay is closed by name")
        XCTAssertEqual(ModActivationRules.costs(ModEffect(kind: "run", args: ["name": .string("app.whats_new")])), ["run", "url.open"],
                       "a page in the browser is a link's one a press")
        XCTAssertEqual(ModActivationRules.allowed(ModEffect(kind: "run", args: ["name": .string("overlay.close")])), ModActivationRules.any)
        XCTAssertEqual(ModActivationRules.allowed(ModEffect(kind: "run", args: ["name": .string("shepherdr.go")])), ModActivationRules.opening,
                       "a mod's command opens what it likes: never from a key, a notice or a pointer's up")
    }

    // MARK: Help and What's new

    /// `app.help` opens Settings at Keyboard shortcuts with Settings' own rules: it takes no click for a moment, and
    /// never opens on a pointer's down.
    func testHelpIsTheKeyboardShortcutsPage() throws {
        try run("app.help")
        XCTAssertEqual(window.ran.last, .settingsOpen(.keyboardShortcuts))
        XCTAssertEqual(window.settingsHeld, 1)
        let count = window.ran.count
        try run("app.help", [:], .pointerDown)
        XCTAssertEqual(window.ran.count, count)
        refused("app.help runs from a press, not a pointer's down")
        try run("app.help", ["section": .string("about")])
        refused("app.help takes no arguments")
    }

    /// `app.whats_new` opens About's page, on its own press only: never in a list.
    func testWhatsNewRunsOnItsOwn() throws {
        try run("app.whats_new")
        XCTAssertEqual(window.ran.last, .appWhatsNew)
        let count = window.ran.count
        ModWindowActions.run(try list([PartAction("tab.next"), PartAction("app.whats_new")]), context: try context())
        XCTAssertEqual(window.ran.count, count)
        refused("app.whats_new runs on its own, not in a list")
        XCTAssertEqual(CoralAction.whatsNewPage, "https://usecoral.app/log", "the page About's What's new ↗ opens")
    }

    // MARK: Closing what floats

    /// With no id, a view's `overlay.close` puts away its own floating panel as its × does; then the peek; a block's or
    /// a menu's, which has no panel, means the peek; `terminal-peek` names only the peek; nothing else closes by name.
    func testOverlayCloseIsThePanelsCrossOrThePeeksEsc() throws {
        try run("overlay.close", [:], .key)
        XCTAssertEqual(window.ui.floatingClosed, ["shepherdr"], "its own panel, as its × puts it away")
        try run("overlay.close")
        refused("neither a peek nor this view's floating panel is open")

        XCTAssertTrue(window.ui.openPeek("codex-1", name: "Codex"))
        try run("overlay.close")
        XCTAssertNil(window.ui.peek, "the peek, as its Esc closes it")

        window.ui.showYours("shepherdr", tab: nil)
        XCTAssertTrue(window.ui.openPeek("codex-1", name: "Codex"))
        try run("overlay.close", ["id": .string("terminal-peek")])
        XCTAssertNil(window.ui.peek)
        XCTAssertTrue(window.ui.floatingClosed.isEmpty, "the peek alone: the panel stays")

        XCTAssertTrue(window.ui.openPeek("codex-1", name: "Codex"))
        try run("overlay.close", [:], .press, copy: "shepherdr.b.board")
        XCTAssertNil(window.ui.peek, "a block has no panel of its own: the peek")
        XCTAssertTrue(window.ui.floatingClosed.isEmpty)

        try run("overlay.close", ["id": .string("consent")])
        refused("overlay.close closes this view's own floating panel, or Coral's peek")
        try run("overlay.close", ["id": .string("terminal-peek"), "all": .bool(true)])
        refused("overlay.close takes { id? }")
    }

    // MARK: The mod's own commands

    /// `<mod>.<command>` sends the command to the mod's copies in the copy's window, as its ⌘K row does: only one
    /// listed under `keys`, the mod's own, with no arguments, from a press and never from a command, never in a list.
    func testAViewRunsItsOwnListedCommands() throws {
        try run("shepherdr.go", [:])
        XCTAssertEqual(sent.map(\.0), ["go"])
        XCTAssertEqual(sent.first?.1, "shepherdr")
        XCTAssertEqual(sent.first?.2, w1, "to the window that holds the copy")
        XCTAssertTrue(logged.contains("shepherdr.go ran"))

        try run("shepherdr.nope")
        refused("shepherdr.nope is not a command listed under keys in mod.json")
        try run("orrery.fly")
        refused("\"orrery.fly\" is not an action Coral has, nor one of this mod's commands")
        try run("shepherdr.go", ["fast": .bool(true)])
        refused("a mod's own command takes no arguments")
        try run("shepherdr.refresh", [:], .command)
        refused("a mod's command doesn't run another of its commands")
        ModWindowActions.run(try list([PartAction("tab.next"), PartAction("shepherdr.refresh")]), context: try context())
        refused("shepherdr.refresh runs on its own, not in a list")
        XCTAssertEqual(sent.map(\.0), ["go"], "nothing else was sent")

        // Review: never from a pointer's down (its command may start an agent), and one a press, so a press can't
        // multiply its caps through its copies' command budgets.
        try run("shepherdr.go", [:], .pointerDown)
        refused("a mod's own command runs from a press or a menu item")
        XCTAssertEqual(sent.map(\.0), ["go"])
        let effect = ModEffect(kind: "run", args: ["name": .string("shepherdr.go")])
        XCTAssertEqual(ModActivationRules.costs(effect), ["run", "command"])
        XCTAssertEqual(ModActivationRules.costs(ModEffect(kind: "run", args: ["name": .string("tab.next")])), ["run"])
        let grant = ModActivationGrant(.press)
        XCTAssertNil(grant.take(ModActivationRules.costs(effect)))
        XCTAssertEqual(grant.take(ModActivationRules.costs(effect)), "command", "one command a press")

        // Coral's names come first: a command can't stand in for one of Coral's actions.
        XCTAssertTrue(ModWindowActions.listsCommand("go", manifest: try PartManifest.read(Data(Self.manifestText.utf8)), mod: "shepherdr"))
        XCTAssertFalse(ModWindowActions.listsCommand("gone", manifest: try PartManifest.read(Data(Self.manifestText.utf8)), mod: "shepherdr"))
    }

    /// The check knows a mod's own listed command and still warns of a name that is neither Coral's nor the mod's.
    func testTheCheckKnowsTheModsOwnCommands() {
        let findings = PartCheck(manifest: Data(Self.manifestText.utf8), code: ["view.js": """
        export function view(data) {
          return { type: "stack", children: [
            { type: "button", props: { label: "Go", action: { action: "shepherdr.go" } } },
            { type: "button", props: { label: "Fly", action: { action: "orrery.fly" } } },
          ] };
        }
        """]).findings().map(\.description)
        XCTAssertFalse(findings.contains { $0.contains("shepherdr.go") }, "\(findings)")
        XCTAssertTrue(findings.contains { $0.contains("orrery.fly") }, "\(findings)")
    }

    /// A key named as one of Coral's actions is said at check time: a view's run of that name is Coral's.
    func testTheCheckSaysWhenACommandIsCoralsName() {
        let manifest = #"{ "id": "overlay", "name": "Overlay", "kind": "mod", "version": "1.0.0", "api": 1, "keys": { "close": { "title": "Shut it" } } }"#
        let findings = PartCheck(manifest: Data(manifest.utf8), code: ["view.js": #"export function view(data) { return { type: "text", props: { text: "hi" } }; }"#])
            .findings().map(\.description)
        XCTAssertTrue(findings.contains { $0.contains("overlay.close is one of Coral's actions") }, "\(findings)")
    }

    // MARK: A layout's menu

    /// `terminal.right_click { to }` from a layout's menu sets where right-clicks go: "program" on, "menu" off, none
    /// flips; anything else changes nothing.
    func testRightClickTakesHerdrsTo() {
        XCTAssertEqual(TerminalMenuAction.rightClicksToProgram(["to": .string("program")], now: false), true)
        XCTAssertEqual(TerminalMenuAction.rightClicksToProgram(["to": .string("program")], now: true), true)
        XCTAssertEqual(TerminalMenuAction.rightClicksToProgram(["to": .string("menu")], now: true), false)
        XCTAssertEqual(TerminalMenuAction.rightClicksToProgram([:], now: true), false)
        XCTAssertEqual(TerminalMenuAction.rightClicksToProgram([:], now: false), true)
        XCTAssertNil(TerminalMenuAction.rightClicksToProgram(["to": .string("everywhere")], now: false))
        XCTAssertNil(TerminalMenuAction.rightClicksToProgram(["to": .number(1)], now: false))
    }
}
