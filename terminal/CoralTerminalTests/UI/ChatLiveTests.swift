import XCTest
@testable import CoralTerminal

/// Chat for live agents (T5.1, T5.8): which started tabs get Chat, when Claude Code is ready for a message, and the
/// faces that follow.
@MainActor
final class ChatLiveTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func launch(_ kind: AgentKind = .claudeCode, _ state: TabLaunch.State = .started,
                        sample: Bool = false) -> TabLaunch {
        TabLaunch(kind: kind, agentName: "Claude 4", projectFolder: "/tmp/core-api", workingFolder: "/tmp/core-api",
                  task: "", sessionID: "6f1c0a52-8d3e-4b7a-9c21-1e2f3a4b5c6d", state: state, isSample: sample)
    }

    private func tab(_ id: String, kind: AgentKind = .claudeCode) -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: "Title \(id)", kind: kind, agentName: "Claude 4",
                model: "Opus", branch: "main", status: .working, detail: "4m", last: "", next: nil, lastSeen: "now")
    }

    // MARK: allows

    func testStartedClaudeCodexAndAntigravityWhileLinkedGetChat() {
        XCTAssertTrue(ChatLive.allows(launch(.claudeCode), linked: true))
        XCTAssertTrue(ChatLive.allows(launch(.codex), linked: true))
        XCTAssertTrue(ChatLive.allows(launch(.antigravity), linked: true))
        XCTAssertTrue(ChatLive.allows(launch(.pi), linked: true))
        XCTAssertEqual(ChatLive.hookAgent(.pi), .pi)
    }

    // MARK: suggestion (screens as Claude Code 2.1.357 draws them, 2026-12-24)

    private func claude(_ prompt: String, footer: String = "  ⏵⏵ auto mode on (shift+tab to cycle)", width: Int = 60) -> String {
        let rule = String(repeating: "─", count: width)
        return "⏺ Should I fix it?\n\n\(rule)\n\(prompt)\n\(rule)\n\(footer)\n"
    }

    private func suggests(_ screen: String, row: Int = 3, column: Int = 2, kind: AgentKind = .claudeCode) -> String? {
        ChatLive.suggestion(kind, screen: screen, cursor: (row, column))
    }

    func testASuggestionHasTheCursorInFrontOfIt() {
        XCTAssertEqual(suggests(claude("❯ yes, fix it")), "yes, fix it")
        XCTAssertEqual(suggests(claude("❯ yes, fix it and\n  add the test", width: 20)), "yes, fix it and add the test")
    }

    func testADraftIsNoSuggestion() {
        XCTAssertNil(suggests(claude("❯ yes, fix it"), column: 13))
        // The caret on a draft's empty second line is at column 2 too, a row further down.
        XCTAssertNil(suggests(claude("❯ hello\n  "), row: 4))
    }

    func testNothingIsSuggestedByAnEmptyBoxAnExampleADialogOrAWorkingAgent() {
        XCTAssertNil(suggests(claude("❯ ")))
        XCTAssertNil(suggests(claude("❯ Try \"refactor <filepath>\"")))
        XCTAssertNil(suggests(claude("❯ yes, fix it", footer: "  esc to interrupt")))
        XCTAssertNil(suggests(claude("❯ No, exit", footer: " enter to confirm · esc to cancel")))
        XCTAssertNil(suggests("❯ yes, fix it", row: 0))
        XCTAssertNil(suggests(claude("❯ yes, fix it"), row: 90))
        XCTAssertNil(suggests(claude("❯ yes, fix it"), kind: .codex))
    }

    // MARK: pi (screens as pi 1.10 draws them in a 100-column terminal, 2026-12-15)

    private let piRule = String(repeating: "─", count: 100)
    private let piFooter = "/Users/x/proj\n0.0%/128k (auto)                                              (fake) fake"

    func testPiIdleEditorIsReadyAndEmpty() {
        let idle = "\n\n\(piRule)\n\n\(piRule)\n\(piFooter)"
        XCTAssertTrue(ChatLive.ready(.pi, screen: idle, started: false))
        XCTAssertTrue(ChatLive.inputEmpty(.pi, screen: idle))
        XCTAssertFalse(ChatLive.working(.pi, screen: idle))
        XCTAssertTrue(ChatLive.agentShowing(.pi, screen: idle, hooked: false))
    }

    func testPiDraftIsReadyButNotEmpty() {
        let draft = "\n\(piRule)\ndraft words\n\(piRule)\n\(piFooter)"
        XCTAssertTrue(ChatLive.ready(.pi, screen: draft, started: false))
        XCTAssertFalse(ChatLive.inputEmpty(.pi, screen: draft))
    }

    func testPiTakesNoMessageWhileWorkingOrWithADialogOpen() {
        let working = "── ⠼ Working " + String(repeating: "─", count: 80) + "\n\n\(piRule)\n\(piFooter)"
        XCTAssertTrue(ChatLive.working(.pi, screen: working))
        XCTAssertFalse(ChatLive.ready(.pi, screen: working, started: true))
        XCTAssertFalse(ChatLive.inputEmpty(.pi, screen: working))
        let dialog = "\(piRule)\n\n Coral: allow git push?\n git push --dry-run\n\n → Yes\n   No\n\n ↑↓ navigate  enter select  escape/ctrl+c cancel\n\n\(piRule)\n\(piFooter)"
        XCTAssertFalse(ChatLive.ready(.pi, screen: dialog, started: true), "Return would answer the dialog")
        XCTAssertFalse(ChatLive.inputEmpty(.pi, screen: dialog))
        XCTAssertTrue(ChatLive.agentShowing(.pi, screen: dialog, hooked: false))
        XCTAssertFalse(ChatLive.ready(.pi, screen: "pi starting...", started: false), "no editor yet")
    }

    /// pi's own pickers in the editor's place and its slash menu under it (pi 1.10): Return would pick, so not ready.
    func testPiTakesNoMessageWhileAPickerIsOpen() {
        let thinking = "hi\nok\n\(piRule)\nThinking Level\nShift+Tab cycles thinking levels in-session\n>\n→ ✓ off       No reasoning\n  Enter to select · Ctrl+S to set as default · Escape/Ctrl+C to cancel\n\(piRule)\n\(piFooter)"
        let fork = " Fork from Message\n Select a user message to copy the active path up to that point into a new session\n\(piRule)\n› hi\n  Message 1 of 1\n\(piRule)\n\(piFooter)"
        let slash = " ok\n\(piRule)\n/\n\(piRule)\n→ settings       Open settings menu\n  model          <provider/model> — Select model (opens selector UI)\n  (1/24)\n\(piFooter)"
        let retrying = "── ⠋ Retrying (1/3) in 2s… " + String(repeating: "─", count: 60) + "\n\n\(piRule)\n\(piFooter)"
        for (name, screen) in [("thinking", thinking), ("fork", fork), ("slash", slash), ("retrying", retrying)] {
            XCTAssertFalse(ChatLive.ready(.pi, screen: screen, started: true), name)
            XCTAssertFalse(ChatLive.inputEmpty(.pi, screen: screen), name)
        }
        XCTAssertTrue(ChatLive.working(.pi, screen: retrying))
        // A reply above the editor may hold "→" or "(1/2)": only the editor's place and below count.
        let reply = "→ Step one\n(1/2)\n\(piRule)\n\n\(piRule)\n\(piFooter)"
        XCTAssertTrue(ChatLive.ready(.pi, screen: reply, started: true))
        XCTAssertTrue(ChatLive.inputEmpty(.pi, screen: reply))
    }

    func testEverythingElseStaysTerminalOnly() {
        XCTAssertFalse(ChatLive.allows(launch(.claudeCode), linked: false), "no v5 host")
        XCTAssertFalse(ChatLive.allows(launch(.claudeCode, .starting), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.claudeCode, .failed(.missing(executable: "claude"))), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.claudeCode, .plain), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.copilot), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.openCode), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.shell), linked: true))
        XCTAssertFalse(ChatLive.allows(launch(.codex, sample: true), linked: true))
    }

    func testHookAgents() {
        XCTAssertEqual(ChatLive.hookAgent(.claudeCode), .claudeCode)
        XCTAssertEqual(ChatLive.hookAgent(.codex), .codex)
        XCTAssertEqual(ChatLive.hookAgent(.antigravity), .antigravity)
        XCTAssertNil(ChatLive.hookAgent(.copilot))
    }

    // MARK: Antigravity (screens from Antigravity CLI 1.5.26, 2026-12-08)

    private let agyRule = String(repeating: "─", count: 60)
    private let agyFooter = "? for shortcuts                                   auto · Gemini 4 Carbon · medium"

    private func agy(_ prompt: [String], footer: String? = nil, above: [String] = ["  OK"]) -> String {
        (above + [agyRule] + prompt + [agyRule, footer ?? agyFooter]).joined(separator: "\n")
    }

    func testAntigravityIdlePromptIsReadyAndEmpty() {
        for prompt in [">", "> Auto mode: edits & safe commands auto-approved (shift+tab to cycle)",
                       "> Plan mode: research & plan only (shift+tab to cycle)"] {
            let screen = agy([prompt])
            XCTAssertTrue(ChatLive.ready(.antigravity, screen: screen, started: false), prompt)
            XCTAssertTrue(ChatLive.inputEmpty(.antigravity, screen: screen), prompt)
            XCTAssertFalse(ChatLive.working(.antigravity, screen: screen), prompt)
            XCTAssertTrue(ChatLive.agentShowing(.antigravity, screen: screen, hooked: false), prompt)
        }
    }

    func testAntigravityDraftIsReadyButNotEmpty() {
        let one = agy(["> draft words"], footer: "                     auto · Gemini 4 Carbon · medium")
        XCTAssertTrue(ChatLive.ready(.antigravity, screen: one, started: false))
        XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: one))
        let digits = agy(["> 3 tests fail"])
        XCTAssertTrue(ChatLive.ready(.antigravity, screen: digits, started: false), "a draft may start with a digit")
        XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: digits))
        let quoted = agy(["> see this:", "> quoted line"])
        XCTAssertTrue(ChatLive.ready(.antigravity, screen: quoted, started: false), "a draft's own > line")
        let two = agy(["> first line", "  second line"])
        XCTAssertTrue(ChatLive.ready(.antigravity, screen: two, started: false), "the lower rule moves down")
        XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: two))
    }

    /// agy can open a permission list at any moment of a turn: a message typed then could approve it.
    func testAntigravityTakesNoMessageWhileWorking() {
        let working = agy([">"], footer: "esc to cancel                       auto · Gemini 4 Carbon · medium",
                          above: ["⣟  Running command... 5s"])
        XCTAssertFalse(ChatLive.ready(.antigravity, screen: working, started: true))
        XCTAssertTrue(ChatLive.working(.antigravity, screen: working))
        XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: working))
        let queued = agy([">"], footer: "  Press up to edit queued messages            Gemini 4 Carbon · medium",
                         above: ["▸ Now reply SECOND. (alt+m to send immediately)"])
        XCTAssertTrue(ChatLive.working(.antigravity, screen: queued))
        XCTAssertFalse(ChatLive.ready(.antigravity, screen: queued, started: true))
        XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: queued))
    }

    func testAntigravityListsTakeKeysSoItIsNotReady() {
        let trust = """
        Do you trust the contents of this project?
        > Yes, I trust this folder
          No, exit
          ↑/↓ Navigate · enter Confirm
                                                        auto · Gemini 4 Carbon · medium
        """
        let question = """
        \(agyRule)
        Question 1/1: Which color do you prefer?
        > 1. Red
          2. Blue
          3. Write-in...
          ↑/↓ Navigate · enter Select · esc Skip · ctrl+r Review
        esc to cancel                                  auto · Gemini 4 Carbon · medium
        """
        let edit = """
        Accept this file edit?
        > 1. Yes, accept this change
          2. No, reject this change
          ↑/↓ Navigate · f full diff · ctrl+r Review
        esc to cancel                                         Gemini 4 Carbon · medium
        """
        for screen in [trust, question, edit] {
            XCTAssertFalse(ChatLive.ready(.antigravity, screen: screen, started: true), screen)
            XCTAssertFalse(ChatLive.inputEmpty(.antigravity, screen: screen), screen)
            XCTAssertTrue(ChatLive.agentShowing(.antigravity, screen: screen, hooked: false), screen)
        }
    }

    func testAntigravityNotReadyBeforeItsPromptBoxShows() {
        let banner = "  Antigravity CLI 1.5.26\n  Gemini 4 Carbon (Medium)"
        XCTAssertFalse(ChatLive.ready(.antigravity, screen: banner, started: true))
        XCTAssertFalse(ChatLive.agentShowing(.antigravity, screen: banner, hooked: false))
    }

    // MARK: claudeReady

    func testClaudeReadyMarkers() {
        for started in [false, true] {
            XCTAssertTrue(ChatLive.claudeReady("> \n  ? for shortcuts", started: started))
            XCTAssertTrue(ChatLive.claudeReady("✻ Thinking… (esc to interrupt)", started: started))
            XCTAssertTrue(ChatLive.claudeReady("  ⏵⏵ accept edits on (shift+tab to cycle)", started: started))
        }
    }

    func testClaudeNotReadyOnADialogOrNothing() {
        let trust = "Do you trust the files in this folder?\nEnter to confirm · Esc to cancel\n? for shortcuts"
        let proceed = "Do you want to proceed?\n❯ 1. Yes\n  2. No\nEsc to cancel · Tab to amend"
        for started in [false, true] {
            XCTAssertFalse(ChatLive.claudeReady(trust, started: started))
            XCTAssertFalse(ChatLive.claudeReady(proceed, started: started))
        }
        XCTAssertFalse(ChatLive.claudeReady("", started: false))
        XCTAssertFalse(ChatLive.claudeReady("Welcome to Claude Code", started: false))
    }

    func testAStartedClaudeIsReadyWithNoMarker() {
        // A hook ran, so the prompt box is drawn even when its footer says none of the markers.
        XCTAssertTrue(ChatLive.claudeReady("> \n  ctrl+t to hide tasks", started: true))
        XCTAssertFalse(ChatLive.claudeReady("> \n  ctrl+t to hide tasks", started: false))
    }

    func testOnlyTheBottomOfTheScreenCounts() {
        // An old prompt footer far above a dialog drawn now: not ready.
        let old = "? for shortcuts\n" + (1...20).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertFalse(ChatLive.claudeReady(old, started: false))
        // An approval answered long ago, with the composer back at the bottom: Codex is ready.
        let answered = "Yes, proceed (y)\n" + (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n› Ask Codex"
        XCTAssertTrue(ChatLive.codexReady(answered))
    }

    // MARK: codexReady

    func testCodexNotReadyWhileAListTakesReturn() {
        XCTAssertTrue(ChatLive.codexReady("› Ask Codex to do anything\n\n  gpt-6-luna · 100% context left"))
        XCTAssertFalse(ChatLive.codexReady("Would you like to run the following command?\n› 1. Yes, proceed (y)\n"
            + "  3. No, and tell Codex what to do differently (esc)"))
        XCTAssertFalse(ChatLive.codexReady("Select Model and Effort\n› 1. gpt-6-luna\n  enter select · esc back"))
        XCTAssertFalse(ChatLive.codexReady("Trust this folder?\n› 1. Trust and continue\n  enter continue · esc quit"))
    }

    // MARK: agentShowing (T5.16)

    func testAnAgentShowsOnceItsScreenIsDrawn() {
        let typed = "~/code/app % sh /tmp/coral-start.sh\n"
        XCTAssertFalse(ChatLive.agentShowing(.claudeCode, screen: typed, hooked: false))
        XCTAssertFalse(ChatLive.agentShowing(.codex, screen: typed, hooked: false), "Codex isn't ready on a blank screen")
        XCTAssertTrue(ChatLive.agentShowing(.claudeCode, screen: typed, hooked: true), "a hook says it's past startup")
        XCTAssertTrue(ChatLive.agentShowing(.claudeCode, screen: "> \n  ⏸ manual mode on · ? for shortcuts", hooked: false))
        XCTAssertTrue(ChatLive.agentShowing(.claudeCode, screen: "Do you trust the files in this folder?\n"
            + "Enter to confirm · Esc to cancel", hooked: false), "a dialog is its screen too")
        XCTAssertTrue(ChatLive.agentShowing(.codex, screen: "› Ask Codex to do anything\n\n  gpt-6-luna · 100% context left",
                                            hooked: false))
        XCTAssertTrue(ChatLive.agentShowing(.codex, screen: "Trust this folder?\n  enter continue · esc quit", hooked: false))
    }

    /// Claude Code's folder trust as it draws it (2026-12-23). A message's Return would pick "No, exit".
    func testTodaysFolderTrustTakesNoMessage() {
        let screen = """
         Trust this folder?
         /Users/x/app
         Files here can run code without asking. Learn more: https://code.claude.com/docs/en/permissions
         ❯ No, exit
           Yes, I trust this folder
         enter to confirm · esc to cancel
        """
        XCTAssertFalse(ChatLive.ready(.claudeCode, screen: screen, started: true))
        XCTAssertFalse(ChatLive.inputEmpty(.claudeCode, screen: screen))
        XCTAssertTrue(ChatLive.agentShowing(.claudeCode, screen: screen, hooked: false))
        XCTAssertEqual(ChatLive.terminalAsk(.claudeCode, screen: screen, needsYou: true, hooked: true), .folderTrust)
    }

    func testADialogOnlyTheScreenShowsIsNamed() {
        let trust = "Do you trust the files in this folder?\n❯ 1. Yes, proceed\n  2. No, exit\nEnter to confirm · Esc to cancel"
        XCTAssertEqual(ChatLive.terminalAsk(.claudeCode, screen: trust, needsYou: true, hooked: true), .folderTrust)
        XCTAssertEqual(ChatLive.terminalAsk(.claudeCode, screen: trust, needsYou: false, hooked: false), .folderTrust,
                       "asked before its first hook")
        XCTAssertNil(ChatLive.terminalAsk(.claudeCode, screen: trust, needsYou: false, hooked: true),
                     "a reply may hold the same words")
        XCTAssertEqual(ChatLive.terminalAsk(.codex, screen: "Trust this folder?\n  enter continue · esc quit",
                                            needsYou: false, hooked: false), .folderTrust)
        XCTAssertEqual(ChatLive.terminalAsk(.claudeCode, screen: "Pick a login\nEnter to confirm · Esc to cancel",
                                            needsYou: true, hooked: true), .other)
        XCTAssertNil(ChatLive.terminalAsk(.claudeCode, screen: "> \n  ? for shortcuts", needsYou: true, hooked: true))
        XCTAssertNil(ChatLive.terminalAsk(.copilot, screen: trust, needsYou: true, hooked: false))
        XCTAssertEqual(ChatLive.TerminalAsk.folderTrust.line("Claude 5"), "Claude 5 asks if you trust this folder")
    }

    // MARK: Faces

    private func ui(launches: [String: TabLaunch]) throws -> WorkspaceUI {
        let suite = "ChatLiveTests-\(UUID().uuidString)"
        suites.append(suite)
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        ui.newAgentFace = { .chat }
        ui.isTerminalOnly = { [unowned ui] id in
            guard let launch = launches[id] else { return false }
            return !ChatLive.shows(launch, linked: ui.liveChat)
        }
        return ui
    }

    func testAStartingAgentShowsChatButTakesNoMessage() {
        let starting = launch(.claudeCode, .starting)
        XCTAssertTrue(ChatLive.shows(starting, linked: true))
        XCTAssertFalse(ChatLive.allows(starting, linked: true))
        XCTAssertTrue(ChatLive.shows(launch(.codex), linked: true))
        XCTAssertTrue(ChatLive.shows(starting, linked: false), "the link may still be coming up")
        XCTAssertFalse(ChatLive.shows(launch(.claudeCode), linked: false), "no v5 host")
        XCTAssertFalse(ChatLive.shows(launch(.copilot, .starting), linked: true))
        XCTAssertFalse(ChatLive.shows(launch(.claudeCode, .starting, sample: true), linked: true))
        XCTAssertFalse(ChatLive.shows(launch(.claudeCode, .failed(.noAnswer)), linked: true), "its banner is on Terminal")
        XCTAssertFalse(ChatLive.shows(launch(.claudeCode, .awaitingRestore), linked: true))
    }

    func testAStartNeverMovesTheFace() throws {
        for state in [TabLaunch.State.starting, .started] {
            let ui = try ui(launches: ["t": launch(.claudeCode, state)])
            ui.liveChat = true
            XCTAssertEqual(ui.face(for: tab("t")), .chat, "\(state)")
        }
    }

    func testATerminalOnlyLaunchedTabStaysOnTerminal() throws {
        let ui = try ui(launches: ["t": launch(.copilot, .starting)])
        ui.liveChat = true
        let t = tab("t")
        XCTAssertEqual(ui.face(for: t), .terminal)
        ui.setFace(.chat, for: t)
        XCTAssertEqual(ui.face(for: t), .terminal)
        XCTAssertNil(ui.faces["t"])
    }

    func testALiveTabFollowsTheDefaultAndSwitches() throws {
        let ui = try ui(launches: ["t": launch(.codex)])
        let t = tab("t", kind: .codex)
        XCTAssertEqual(ui.face(for: t), .terminal, "not linked yet")
        ui.liveChat = true
        XCTAssertEqual(ui.face(for: t), .chat)
        ui.setFace(.terminal, for: t)
        XCTAssertEqual(ui.face(for: t), .terminal)
        ui.toggleFace(t)
        XCTAssertEqual(ui.face(for: t), .chat)
    }

    func testFacesMovedByTheLinkAreTold() throws {
        let ui = try ui(launches: ["t": launch(.claudeCode), "s": launch(.copilot, .starting)])
        let t = tab("t"), s = tab("s"), shell = tab("sh", kind: .shell)
        ui.liveChat = true
        XCTAssertEqual(ui.face(for: t), .chat)
        var told: [String: TabFace] = [:]
        ui.faceChanged = { told[$0] = $1 }
        let terminalFocus = ui.terminalFocusRequest
        ui.changingFaces(of: [t, s, shell], selected: "t") { ui.liveChat = false }
        XCTAssertEqual(told, ["t": .terminal], "only the tab whose face moved")
        XCTAssertEqual(ui.terminalFocusRequest, terminalFocus + 1, "the selected tab's terminal takes the keyboard")
        told = [:]
        let composerFocus = ui.composerFocusRequest
        ui.changingFaces(of: [t, s, shell], selected: "s") { ui.liveChat = true }
        XCTAssertEqual(told, ["t": .chat])
        XCTAssertEqual(ui.composerFocusRequest, composerFocus, "not the selected tab")
    }

    // MARK: The message box

    func testClearAndRestoreTheComposer() throws {
        let ui = try ui(launches: [:])
        ui.chats.drafts["t"] = "fix the build"
        ui.setComposerHasText(true, for: "t")
        ui.clearComposer("t")
        XCTAssertEqual(ui.chats.drafts["t"] ?? "", "")
        XCTAssertFalse(ui.composersWithText.contains("t"))
        XCTAssertEqual(ui.composerClears["t"], 1)
        ui.restoreComposer("t", text: "fix the build")
        XCTAssertEqual(ui.chats.drafts["t"], "fix the build")
        XCTAssertTrue(ui.composersWithText.contains("t"))
        XCTAssertEqual(ui.composerRestores["t"], 1)
    }

    func testRestoreGoesInFrontOfNewTyping() throws {
        XCTAssertEqual(ChatLive.restored("old", into: "new"), "old\n\nnew")
        XCTAssertEqual(ChatLive.restored("old", into: ""), "old")
        let ui = try ui(launches: [:])
        ui.chats.drafts["t"] = "new"
        ui.restoreComposer("t", text: "old")
        XCTAssertEqual(ui.chats.drafts["t"], "old\n\nnew")
        XCTAssertEqual(ui.composerRestores["t"], 1)
    }
}
