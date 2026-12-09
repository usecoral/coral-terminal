import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// Who has the keys between the sidebar's tab list and a tab's ask card (Figma 5k): a click on a tab that needs
/// you gives them to its picker, ↑ ↓ in the list go on past it, ↵ goes in, Esc in the card comes back, and only
/// one of the two shows a ring. Nothing is sent anywhere.
@MainActor
final class KeysOwnerTests: XCTestCase {
    private func makeUI() throws -> WorkspaceUI {
        let suite = "KeysOwnerTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    private func tab(_ id: String, in model: WorkspaceModel) throws -> TabItem {
        try XCTUnwrap(model.tabs.first { $0.id == id })
    }

    /// The UI with VoiceOver's lines caught instead of said.
    private func listening(_ ui: WorkspaceUI) -> () -> [String] {
        var said: [String] = []
        ui.announce = { said.append($0) }
        return { said }
    }

    // MARK: The card's ring

    func testCardHasArrowKeysTruthTable() {
        func has(_ face: TabFace = .chat, empty: Bool = true, _ focus: AskKeyRoute.Focus = .other,
                 list: Bool = false) -> Bool {
            AskKeyRoute.cardHasArrowKeys(face: face, composerEmpty: empty, focus: focus, listHasKeys: list)
        }
        XCTAssertTrue(has())
        XCTAssertTrue(has(.chat, empty: true, .composer))
        XCTAssertFalse(has(list: true), "the list has the keys")
        XCTAssertFalse(has(empty: false), "the message box has text")
        XCTAssertFalse(has(empty: false, .composer))
        XCTAssertFalse(has(.chat, empty: true, .otherText), "another text field is typing")
        XCTAssertFalse(has(.terminal), "the Terminal face")
        XCTAssertFalse(has(.terminal, empty: true, .composer))
    }

    func testTheWindowsRingFollowsListTypingAndFocus() throws {
        let model = sample()
        let ui = try makeUI()
        let claude = try tab("claude-1", in: model)
        model.selectTab(claude.id)
        XCTAssertNotNil(model.ask(for: claude.id))
        // Agent tabs open on Terminal, where the card never has ↑ ↓; the ring lives in Chat (⌘E).
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude))
        ui.setFace(.chat, for: claude)
        XCTAssertTrue(ui.cardHasArrowKeys(for: claude))

        ui.takeListKeys(.tabs)
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude), "one ring: the row's")
        ui.releaseListKeys()
        XCTAssertTrue(ui.cardHasArrowKeys(for: claude))

        ui.setComposerHasText(true, for: claude.id)
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude))
        ui.setComposerHasText(false, for: claude.id)
        XCTAssertTrue(ui.cardHasArrowKeys(for: claude))

        ui.setOtherTextFocused(true)
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude))
        ui.setOtherTextFocused(false)

        ui.setFace(.terminal, for: claude)
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude))
    }

    // MARK: The list first

    func testListKeysMapping() {
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 125, mods: []), .move(1))
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 126, mods: []), .move(-1))
        // Arrow keys carry the function and keypad flags; those don't count.
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 125, mods: [.function, .numericPad]), .move(1))
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 36, mods: []), .enter)
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 76, mods: []), .enter)
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 53, mods: []), .leave)
        // ⌘↵, ⇧↓ and a digit end the list's keys and go on, so the card still answers them.
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 36, mods: .command), .release)
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 125, mods: .shift), .release)
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 19, mods: []), .release)
    }

    func testDownOnANeedsYouRowGoesOnToTheNextTab() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        model.putAsk(try XCTUnwrap(AskFixtures.fixture("Q1")).request, on: "codex-1")
        let order = model.visibleTabOrder()
        let at = try XCTUnwrap(order.firstIndex(of: "codex-1"))
        XCTAssertLessThan(at, order.count - 1)
        model.selectTab("codex-1")
        ui.takeListKeys(.tabs)
        let card = try XCTUnwrap(ui.askCard(for: try tab("codex-1", in: model), in: model.actions))

        // ↓ is the list's (the window asks the list before the card).
        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 125, mods: []), .move(1))
        ui.moveInList(1, actions: model.actions)
        XCTAssertEqual(model.selectedTabID, order[at + 1])
        XCTAssertEqual(card.focus, 0, "the card's option didn't move")
        XCTAssertEqual(ui.listKeys, .tabs)
        XCTAssertEqual(said(), [], "arriving with ↑ ↓ says nothing extra")
    }

    func testEnterOnANeedsYouRowGivesTheKeysToTheCard() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        model.putAsk(try XCTUnwrap(AskFixtures.fixture("Q1")).request, on: "codex-1")
        let codex = try tab("codex-1", in: model)
        model.selectTab(codex.id)
        ui.setFace(.chat, for: codex)
        ui.takeListKeys(.tabs)
        let requests = ui.terminalFocusRequest

        XCTAssertEqual(WorkspaceUI.listAction(keyCode: 36, mods: []), .enter)
        ui.enterList(actions: model.actions)
        XCTAssertNil(ui.listKeys)
        XCTAssertEqual(ui.terminalFocusRequest, requests + 1, "the face's own field takes the keyboard")
        XCTAssertEqual(said(), ["Codex 1 asks: How should search close the last 14 ms?, 3 options"])

        // Now the card has ↓: the message box is empty and focused.
        XCTAssertTrue(ui.cardHasArrowKeys(for: codex))
        XCTAssertEqual(AskKeyRoute.route(key: .down, face: .chat, composerEmpty: true, focus: .composer), .card)
        let card = try XCTUnwrap(ui.askCard(for: codex, in: model.actions))
        XCTAssertEqual(card.handle(.down), .handled)
        XCTAssertEqual(card.focus, 1)
    }

    func testEnterInTheTerminalFaceGivesTheKeysToTheAgentsScreen() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        let claude = try tab("claude-1", in: model)
        model.selectTab(claude.id)
        ui.setFace(.terminal, for: claude)
        ui.takeListKeys(.tabs)
        let requests = ui.terminalFocusRequest
        ui.enterList(actions: model.actions)
        XCTAssertNil(ui.listKeys)
        XCTAssertEqual(ui.terminalFocusRequest, requests + 1)
        XCTAssertFalse(ui.cardHasArrowKeys(for: claude), "the card never has ↑ ↓ in Terminal")
        XCTAssertEqual(said(), ["Claude 1 asks: rm -rf src/"])
    }

    func testEnterOnATabWithoutAnAskOnlyReleases() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        model.selectTab("codex-1")
        XCTAssertNil(model.ask(for: "codex-1"))
        ui.takeListKeys(.tabs)
        let requests = ui.terminalFocusRequest
        ui.enterList(actions: model.actions)
        XCTAssertNil(ui.listKeys)
        XCTAssertEqual(ui.terminalFocusRequest, requests)
        XCTAssertEqual(said(), [])
    }

    // MARK: Clicks

    func testOpeningANeedsYouTabGivesTheKeysToItsPicker() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        ui.setFace(.chat, for: try tab("claude-1", in: model))
        ui.takeListKeys(.tabs)
        model.selectTab("claude-1")
        ui.focusOpened("claude-1", model: model)
        XCTAssertNil(ui.listKeys, "no row ring")
        XCTAssertEqual(said(), ["Claude 1 asks: rm -rf src/"])
        XCTAssertTrue(ui.cardHasArrowKeys(for: try tab("claude-1", in: model)))
    }

    func testOpeningAnyOtherTabKeepsTheOldWay() throws {
        let model = sample()
        let ui = try makeUI()
        let said = listening(ui)
        ui.takeListKeys(.tabs)
        let requests = ui.terminalFocusRequest
        model.selectTab("codex-1")
        ui.focusOpened("codex-1", model: model)
        XCTAssertEqual(ui.listKeys, .tabs, "unchanged: the opener decides about the list")
        XCTAssertEqual(ui.terminalFocusRequest, requests + 1)
        XCTAssertEqual(said(), [])
    }

    // MARK: Esc

    func testEscTheCardDidntUseGoesBackToTheList() {
        XCTAssertTrue(AskKeyRoute.escapeGoesToList(face: .chat, sidebarShown: true, composerEmpty: true, focus: .composer))
        XCTAssertTrue(AskKeyRoute.escapeGoesToList(face: .chat, sidebarShown: true, composerEmpty: true, focus: .other))
        XCTAssertFalse(AskKeyRoute.escapeGoesToList(face: .chat, sidebarShown: false, composerEmpty: true, focus: .composer),
                       "sidebar folded: Esc goes on as before")
        XCTAssertFalse(AskKeyRoute.escapeGoesToList(face: .terminal, sidebarShown: true, composerEmpty: true, focus: .other),
                       "Terminal: the agent's own Esc")
        XCTAssertFalse(AskKeyRoute.escapeGoesToList(face: .chat, sidebarShown: true, composerEmpty: true, focus: .otherText))
        XCTAssertFalse(AskKeyRoute.escapeGoesToList(face: .chat, sidebarShown: true, composerEmpty: false, focus: .composer),
                       "a message being typed keeps its Esc")
    }

    func testEscNeverAnswersAnyCard() {
        for fixture in AskFixtures.all {
            let state = AskCardState(request: fixture.request)
            var answered = false
            state.onAnswer = { _ in answered = true }
            for _ in 0..<3 { state.handle(.escape) }
            XCTAssertNil(state.answer, fixture.id)
            XCTAssertFalse(answered, fixture.id)
        }
    }

    // MARK: Renders

    /// Draws the Q1 card with its ring (as the dock holds it), Q1 while the tab list has the keys, the A5 form's
    /// buttons and a sidebar row with its ring, light and dark, when `CORAL_RENDER_DIR` is set.
    func testRenders() throws {
        guard let dir = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"], !dir.isEmpty else {
            throw XCTSkip("set CORAL_RENDER_DIR to draw the keys rings")
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func card(_ id: String) throws -> AskCardState {
            AskCardState(request: try XCTUnwrap(AskFixtures.fixture(id)).request)
        }
        let model = sample()
        let ui = try makeUI()
        model.selectTab("codex-1")
        ui.takeListKeys(.tabs)
        let row = try tab("codex-1", in: model)
        let shots: [(String, AnyView)] = [
            ("keys-Q1-active", AnyView(dockShot(try card("Q1"), ring: true, active: true))),
            ("keys-Q1-inactive", AnyView(dockShot(try card("Q1"), ring: false, active: false))),
            ("keys-A5-form", AnyView(dockShot(try card("A5"), ring: true, active: true))),
            ("keys-Q3-he-active", AnyView(dockShot(AskCardState(request: HebrewSamples.q3.request), ring: true,
                                                   active: true))),
            ("keys-row", AnyView(RowShot(tab: row, model: model, ui: ui)
                .frame(width: Sidebar.width - 16)
                .padding(16)
                .background(Theme.chrome))),
        ]
        for (name, view) in shots {
            for dark in [false, true] {
                try render(view.environment(\.colorScheme, dark ? .dark : .light), dark: dark,
                           to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    private func dockShot(_ state: AskCardState, ring: Bool, active: Bool) -> some View {
        AskDock(state: state, showsContext: true, maxHeight: 900)
            .environment(\.askKeysRing, ring)
            .environment(\.askCardActive, active)
            .environment(\.askEnterAnswers, !active)
            .frame(width: AskStyle.maxWidth)
            .padding(24)
            .background(Theme.canvas)
            .environment(\.chatStaticRender, true)
    }

    private struct RowShot: View {
        let tab: TabItem
        let model: WorkspaceModel
        let ui: WorkspaceUI
        @Namespace private var selection
        @Namespace private var marks

        var body: some View {
            TabRow(tab: tab, selected: true, actions: model.actions, ui: ui, selection: selection, marks: marks, morph: false)
        }
    }

    private func render(_ view: some View, dark: Bool, to url: URL) throws {
        var image: NSImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            image = renderer.nsImage
        }
        let drawn = try XCTUnwrap(image)
        let tiff = try XCTUnwrap(drawn.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }

    // MARK: VoiceOver

    func testAnnouncements() throws {
        func said(_ id: String) throws -> String { try XCTUnwrap(AskFixtures.fixture(id)).request.announcement }
        XCTAssertEqual(try said("Q1"), "Claude 1 asks: How should search close the last 14 ms?, 3 options")
        XCTAssertEqual(try said("Q2"), "Claude 1 asks: Which checks should run before the PR?, 4 options")
        XCTAssertEqual(try said("Q4"), "Codex 3 asks: What should the badge show?")
        XCTAssertEqual(try said("Q6"), "Codex 3 asks: Which license should the README name?")
        XCTAssertEqual(try said("Q7"), "Codex 3 asks: a secret")
        XCTAssertEqual(try said("P1"), "Claude 1 has a plan")
        XCTAssertEqual(try said("A1"), "Claude 1 asks: npm test -- search --coverage")
        for fixture in AskFixtures.all {
            XCTAssertFalse(fixture.request.announcement.contains("\u{2014}"), fixture.id)
            XCTAssertFalse(fixture.request.announcement.contains("\u{2013}"), fixture.id)
        }
    }
}
