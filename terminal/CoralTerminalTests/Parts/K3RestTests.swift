import AppKit
import CoralCrash
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// The rest of K3+++ (docs/39 "As built (K3+++)", Figma TS, FB, FD): text size, Send Feedback and find in a terminal,
/// for the person (keys, menus, ⌘K) and as herdr's `app.zoom_*`, `app.feedback` and `terminal.search` for mods.
/// Stand-in windows only; nothing reads the person's own.
@MainActor
final class K3RestTests: XCTestCase {
    private var window: TestModWindow!
    private let w1 = AnyHashable("w1")
    private var logged: [String] = []

    override func setUp() async throws {
        window = try TestModWindow("w1")
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.resetRates()
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.log = { [weak self] _, line in self?.logged.append(line) }
    }

    override func tearDown() async throws {
        ModWindowActions.stillMay = ModWindowActions.liveStillMay
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModWindowActions.log = { _, _ in }
    }

    private static let manifestText = #"""
    { "id": "shepherdr", "name": "Shepherdr", "kind": "mod", "version": "1.0.0", "api": 1 }
    """#

    private func run(_ name: String, _ args: [String: JSONValue] = [:], _ kind: ModActivation? = .press) throws {
        let context = ModEffectContext(mod: "shepherdr", copy: "shepherdr", event: "go", activation: kind.map { ModActivationGrant($0) },
                                       project: "core-api", window: w1, manifest: try PartManifest.read(Data(Self.manifestText.utf8)),
                                       stale: false, answer: { _, _ in false })
        ModWindowActions.run(PartAction(name, args: args), context: context)
    }

    private func refused(_ words: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(logged.contains { $0.contains(words) }, "no refusal with \(words) in \(logged)", file: file, line: line)
    }

    // MARK: Names

    /// Each new name is free from a view, known to the check, listed in the guide and in ⌘K; the sheet and the find
    /// bar open (a press only), the text size doesn't; the command line gives them as the menus run them.
    func testTheNewNamesTiersAndWords() throws {
        let names: [CoralAction.Name] = [.appZoomIn, .appZoomOut, .appZoomReset, .appFeedback, .terminalSearch]
        for name in names {
            XCTAssertEqual(name.fromViews, .free, name.rawValue)
            XCTAssertTrue(name.byName, name.rawValue)
            XCTAssertTrue(PartCheck.knownActions.contains(name.rawValue), name.rawValue)
            XCTAssertTrue(PartGuide.freeActions.map { String($0.split(separator: " ")[0]) }.contains(name.rawValue), name.rawValue)
            XCTAssertNotNil(CommandList.entry(for: name), name.rawValue)
        }
        XCTAssertTrue(CoralAction.Name.appFeedback.opensOrMoves)
        XCTAssertTrue(CoralAction.Name.terminalSearch.opensOrMoves)
        XCTAssertFalse(CoralAction.Name.appZoomIn.opensOrMoves)
        XCTAssertEqual(try CoralAction(name: "app.zoom_in"), .appZoomIn)
        XCTAssertEqual(try CoralAction(name: "app.zoom_out"), .appZoomOut)
        XCTAssertEqual(try CoralAction(name: "app.zoom_reset"), .appZoomReset)
        XCTAssertEqual(try CoralAction(name: "app.feedback"), .appFeedback)
        XCTAssertEqual(try CoralAction(name: "terminal.search"), .terminalSearch(nil))
        XCTAssertEqual(try CoralAction(name: "terminal.search", arguments: ["redirect"]), .terminalSearch("redirect"))
        XCTAssertEqual(try CoralAction(name: "terminal.search", arguments: [""]), .terminalSearch(""))
        XCTAssertThrowsError(try CoralAction(name: "app.feedback", arguments: ["Coral is great"]), "a mod can't fill the sheet")
        for bad in ["two\nlines", "esc\u{1B}[31m", "bidi\u{202E}txt", "zero\u{200B}width", "line\u{2028}sep", "filler\u{3164}", String(repeating: "a", count: 201)] {
            XCTAssertThrowsError(try CoralAction(name: "terminal.search", arguments: [bad]), bad.debugDescription)
        }
        XCTAssertEqual(CoralAction.appZoomIn.name, .appZoomIn)
        XCTAssertEqual(CoralAction.terminalSearch("x").name, .terminalSearch)
    }

    // MARK: Keys

    /// ⌘0 is Actual Size, as in every Mac terminal; the sidebar moved to ⌃⌘S and the inspector stays ⌥⌘0. ⌘+ is the
    /// = key, shown as the Mac shows it; ⌘F is the find bar, ⌘G and ⇧⌘G are kept for it.
    func testTheKeys() {
        XCTAssertEqual(ShortcutCommand.textActualSize.defaultCombo, .cmd("0"))
        XCTAssertEqual(ShortcutCommand.toggleSidebar.defaultCombo, KeyCombo(key: "s", command: true, control: true))
        XCTAssertEqual(ShortcutCommand.toggleInspector.defaultCombo, .cmd("0", option: true))
        XCTAssertEqual(ShortcutCommand.textBigger.defaultCombo.shown, "⌘+")
        XCTAssertEqual(ShortcutCommand.textSmaller.defaultCombo.shown, "⌘−")
        XCTAssertEqual(ShortcutCommand.textBigger.defaultCombo.spoken, "Command Plus")
        XCTAssertEqual(ShortcutCommand.findInTerminal.defaultCombo, .cmd("f"))
        XCTAssertEqual(ShortcutCommand.textBigger.action, .appZoomIn)
        XCTAssertEqual(ShortcutCommand.findInTerminal.action, .terminalSearch)
        XCTAssertNotNil(ShortcutMap.reserved[.cmd("g")])
        XCTAssertNotNil(ShortcutMap.reserved[.cmd("g", shift: true)])
        // No two commands share a default, and none is a reserved key.
        let defaults = ShortcutCommand.allCases.map(\.defaultCombo)
        XCTAssertEqual(Set(defaults).count, defaults.count)
        XCTAssertTrue(defaults.allSatisfy { ShortcutMap.reserved[$0] == nil })
        // Someone who moved the sidebar to ⌘0 before keeps it: Actual Size gives the key up (a swap).
        var overrides: [String: KeyCombo] = [:]
        XCTAssertTrue(ShortcutMap.set(.toggleSidebar, to: .cmd("0"), overrides: &overrides))
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("0"), overrides: overrides), .command(.toggleSidebar))
        XCTAssertEqual(ShortcutMap.combo(.textActualSize, overrides: overrides), KeyCombo(key: "s", command: true, control: true))
        // The floating composer lets the sidebar's new keys through, as it did ⌘0.
        XCTAssertEqual(WorkspaceWindowController.composerKeyGoesOn(keyCode: 1, mods: [.command, .control], key: "s"), false)
    }

    // MARK: Text size

    /// A point a press, within Settings' range; Actual Size is Settings' size again; the toast's and the chip's percent.
    func testTextSizeSteps() {
        XCTAssertEqual(TextSize.step(after: 0, .bigger, base: 13), 1)
        XCTAssertEqual(TextSize.step(after: 2, .smaller, base: 13), 1)
        XCTAssertEqual(TextSize.step(after: 5, .actual, base: 13), 0)
        XCTAssertEqual(TextSize.step(after: 11, .bigger, base: 13), 11, "24 pt is the most")
        XCTAssertEqual(TextSize.step(after: -4, .smaller, base: 13), -4, "9 pt is the least")
        XCTAssertEqual(TextSize.points(base: 13, step: 2), 15)
        XCTAssertEqual(TextSize.percent(base: 13, step: 2), 115)
        XCTAssertEqual(TextSize.percent(base: 13, step: 0), 100)
        // Settings went up under a tab with its own size: the step holds, clamped to the range.
        XCTAssertEqual(TextSize.points(base: 22, step: 5), 24)
        XCTAssertEqual(TextSize.step(after: 5, .smaller, base: 22), 1)
        XCTAssertEqual(TabItem.textStep(99), 15)
        XCTAssertEqual(TextSize.chatText(after: .standard, .bigger), .larger)
        XCTAssertEqual(TextSize.chatText(after: .larger, .bigger), .larger)
        XCTAssertEqual(TextSize.chatText(after: .smaller, .actual), .standard)
    }

    /// A tab's own size is saved with it and comes back; Actual Size saves nothing.
    func testTheStepIsKept() throws {
        var record = TabRecord(id: "t", projectID: "p", position: 0, title: "Terminal", kind: .shell, cwd: "/tmp", pinned: false,
                               created: Date(), lastSeen: Date(), textStep: 3)
        let data = try JSONEncoder().encode(record)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"text_step\":3"))
        record.textStep = nil
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(record), as: UTF8.self).contains("text_step\":3"))
    }

    // MARK: Find

    /// The bar's count says what the engine found.
    func testFindCount() {
        var state = FindState()
        XCTAssertEqual(state.count, "")
        state.text = "redirect"
        XCTAssertEqual(state.count, "", "nothing until the engine says")
        state.total = 8
        XCTAssertEqual(state.count, "8 matches")
        state.selected = 2
        XCTAssertEqual(state.count, "3 of 8")
        state.total = 1
        state.selected = nil
        XCTAssertEqual(state.count, "1 match")
        state.total = 0
        XCTAssertEqual(state.count, "No matches")
    }

    // MARK: Feedback

    /// The sheet sends what it shows: the versions line only while ticked, the email only when typed. Its mail
    /// fallback carries the same.
    func testFeedbackNote() throws {
        let ask = FeedbackAsk(versions: FeedbackAsk.versionsLine(CrashMachine(version: "0.1.7", build: "11", os: "macOS 26.1",
                                                                                model: "Mac15,6", arch: "arm64")))
        XCTAssertEqual(ask.versions, "Coral Terminal 0.1.7 (11) · macOS 26.1 · Mac15,6")
        XCTAssertFalse(ask.canSend)
        ask.text = "  \n "
        XCTAssertFalse(ask.canSend)
        ask.text = "⌘0 hid my sidebar."
        XCTAssertTrue(ask.canSend)
        XCTAssertEqual(ask.note.versions, ask.versions)
        XCTAssertNil(ask.note.email)
        XCTAssertEqual(ask.note.app, .terminal)
        XCTAssertEqual(ask.note.id, ask.note.id, "a retry is the same note")
        ask.includeVersions = false
        ask.email = "me@example.com"
        XCTAssertNil(ask.note.versions)
        XCTAssertEqual(ask.note.email, "me@example.com")
        let mail = try XCTUnwrap(ask.mailURL?.absoluteString)
        XCTAssertTrue(mail.hasPrefix("mailto:hello@usecoral.app?"))
        XCTAssertFalse(mail.contains("Mac15"), "unticked, the versions stay out of the mail too")
        ask.sending = true
        XCTAssertFalse(ask.canSend, "one Send at a time")
    }

    // MARK: From a view

    /// From a view: on a press, to the window; the sheet and the find bar never on a pointer's down; the sheet on its
    /// own, never one step of a list.
    func testFromAView() throws {
        try run("app.zoom_in")
        XCTAssertEqual(window.ran.last, .appZoomIn)
        try run("app.zoom_reset")
        XCTAssertEqual(window.ran.last, .appZoomReset)
        try run("terminal.search", ["text": .string("redirect")])
        XCTAssertEqual(window.ran.last, .terminalSearch("redirect"))
        try run("app.feedback")
        XCTAssertEqual(window.ran.last, .appFeedback)
        let count = window.ran.count
        try run("app.feedback", [:], .pointerDown)
        refused("app.feedback runs from a press, not a pointer's down")
        try run("terminal.search", [:], .pointerDown)
        refused("terminal.search runs from a press, not a pointer's down")
        try run("terminal.search", ["text": .string("a\u{202E}b")])
        XCTAssertEqual(window.ran.count, count)
        let list = try XCTUnwrap(PartAction.list(.array([PartAction("tab.next").value, PartAction("app.feedback").value])))
        ModWindowActions.run(list, context: ModEffectContext(
            mod: "shepherdr", copy: "shepherdr", event: "go", activation: ModActivationGrant(.press), project: "core-api", window: w1,
            manifest: try PartManifest.read(Data(Self.manifestText.utf8)), stale: false, answer: { _, _ in false }))
        XCTAssertEqual(window.ran.count, count)
        refused("app.feedback runs on its own, not in a list")
    }
}
