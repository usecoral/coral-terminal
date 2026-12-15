import AppKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P3.3: the ways a person asks for a change to their own Coral. Pick mode, the request box, the two actions, the
/// pane's Fix, and where the box goes. The message itself is `PartRequest`'s (CoralKit's tests); here it is only
/// checked to be the one that goes.
@MainActor
final class PartAskTests: XCTestCase {
    /// What the fake seam was handed, and what it answers.
    private final class Seam {
        var calls: [(text: String, tab: String)] = []
        var answer: PartAskSent = .sent
        /// Set: each send waits here until the test lets it go.
        var hold = false
        var waiting: CheckedContinuation<Void, Never>?
    }

    private final class FakeWindow: CoralActionWindow {
        var ran: [CoralAction] = []
        func run(_ action: CoralAction) -> Bool {
            ran.append(action)
            return true
        }
    }

    private var toasts: [Toast] = []
    private var said: [String] = []

    private func make() throws -> (ui: WorkspaceUI, model: WorkspaceModel, seam: Seam) {
        let suite = "PartAskTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let model = WorkspaceModel(source: SampleWorkspace())
        let seam = Seam()
        ui.actions = model.actions
        ui.partsAvailable = { true }
        ui.announce = { [weak self] in self?.said.append($0) }
        ui.toastSink = { [weak self] in self?.toasts.append($0) }
        ui.sendToAgent = { text, tab in
            seam.calls.append((text, tab.id))
            if seam.hold { await withCheckedContinuation { seam.waiting = $0 } }
            return seam.answer
        }
        return (ui, model, seam)
    }

    private func guide() -> String { PartAsks.guidePath(PartsManager.shared.folder) }

    private static let a = PickTarget.part(id: "open-prs", tab: "claude-1")
    private static let b = PickTarget.part(id: "deploys", tab: "claude-1")
    private static let c = PickTarget.part(id: "notes", tab: "claude-1")
    private static let names = [a: "Open PRs", b: "Deploys", c: "Notes"]

    // MARK: Pick mode

    func testPickWithNothingOnScreenOpensTheBoxForSomethingNew() throws {
        let (ui, _, _) = try make()
        ui.togglePick()
        XCTAssertFalse(ui.pickMode)
        XCTAssertEqual(ui.partAsk?.target, .new)
        XCTAssertNil(ui.partAsk?.anchor)
        XCTAssertEqual(ui.partAsk?.toTab, "claude-1", "the open agent tab gets it")
    }

    func testNothingHappensWithoutParts() throws {
        let (ui, _, _) = try make()
        ui.partsAvailable = { false }
        ui.setPickTargets([Self.a], names: Self.names)
        ui.togglePick()
        XCTAssertFalse(ui.pickMode)
        XCTAssertNil(ui.partAsk)
        ui.openAsk(.new, anchor: nil)
        XCTAssertNil(ui.partAsk)
    }

    func testPickEntersOnTheFirstTargetAndSaysSo() throws {
        let (ui, _, _) = try make()
        ui.setPickTargets([Self.a, Self.b], names: Self.names)
        ui.openSearch()
        ui.openAsk(.new, anchor: nil)
        ui.togglePick()
        XCTAssertTrue(ui.pickMode)
        XCTAssertEqual(ui.pickFocus, Self.a)
        XCTAssertFalse(ui.searchShown)
        XCTAssertNil(ui.partAsk, "an open box goes")
        XCTAssertEqual(said.last, "Pick what to change. Open PRs, 1 of 2.")
        ui.togglePick()
        XCTAssertFalse(ui.pickMode)
        XCTAssertNil(ui.pickFocus)
    }

    func testKeysWrapBothWaysOverOneAndThreeTargets() throws {
        let (ui, _, _) = try make()
        ui.setPickTargets([Self.a], names: Self.names)
        ui.togglePick()
        ui.movePick(1)
        XCTAssertEqual(ui.pickFocus, Self.a)
        ui.movePick(-1)
        XCTAssertEqual(ui.pickFocus, Self.a)
        ui.endPick()

        ui.setPickTargets([Self.a, Self.b, Self.c], names: Self.names)
        ui.togglePick()
        ui.movePick(1)
        XCTAssertEqual(ui.pickFocus, Self.b)
        XCTAssertEqual(said.last, "Deploys, 2 of 3.")
        ui.movePick(1)
        ui.movePick(1)
        XCTAssertEqual(ui.pickFocus, Self.a, "past the last: the first")
        ui.movePick(-1)
        XCTAssertEqual(ui.pickFocus, Self.c, "before the first: the last")
        XCTAssertEqual(said.last, "Notes, 3 of 3.")
    }

    func testWhatEachKeyDoesWhilePicking() {
        let key = PickKeys.action
        XCTAssertEqual(key(53, []), .leave)
        XCTAssertEqual(key(123, []), .move(-1))
        XCTAssertEqual(key(126, []), .move(-1))
        XCTAssertEqual(key(124, []), .move(1))
        XCTAssertEqual(key(125, []), .move(1))
        XCTAssertEqual(key(48, []), .move(1))
        XCTAssertEqual(key(48, .shift), .move(-1))
        XCTAssertEqual(key(36, []), .pick)
        XCTAssertEqual(key(76, []), .pick)
        XCTAssertEqual(key(0, []), .swallow, "a letter never reaches the terminal behind")
        XCTAssertEqual(key(49, []), .swallow)
        XCTAssertEqual(key(40, .command), .passOn, "⌘K goes on, and ends the mode as it opens")
    }

    func testReturnPicksAndEscEnds() throws {
        let (ui, _, _) = try make()
        ui.setPickTargets([Self.a, Self.b], names: Self.names)
        ui.togglePick()
        ui.movePick(1)
        ui.pick(ui.pickFocus)
        XCTAssertFalse(ui.pickMode)
        XCTAssertEqual(ui.partAsk?.target, .part(id: "deploys", name: "Deploys"))
        XCTAssertEqual(ui.partAsk?.anchor, Self.b)

        ui.togglePick()
        XCTAssertTrue(ui.pickMode)
        ui.endPick()
        XCTAssertFalse(ui.pickMode)
        XCTAssertNil(ui.partAsk, "Esc leaves without a box")

        ui.togglePick()
        ui.pick(nil)
        XCTAssertEqual(ui.partAsk?.target, .new, "a click on nothing asks for something new")
    }

    func testTheModeEndsWhenTheNeedsCountRisesOnly() throws {
        let (ui, _, _) = try make()
        ui.setPickTargets([Self.a], names: Self.names)
        ui.togglePick()
        ui.needsCountChanged(from: 2, to: 1)
        XCTAssertTrue(ui.pickMode, "an ask answered keeps it")
        ui.needsCountChanged(from: 1, to: 2)
        XCTAssertFalse(ui.pickMode, "an ask coming in ends it")
    }

    func testTheModeEndsWithSearchADropdownOrTheLastTarget() throws {
        let (ui, _, _) = try make()
        ui.setPickTargets([Self.a, Self.b], names: Self.names)
        ui.togglePick()
        ui.openSearch()
        XCTAssertFalse(ui.pickMode)
        ui.closeSearch()
        ui.togglePick()
        ui.toggleTopMenu(.needs)
        XCTAssertFalse(ui.pickMode)
        ui.closeTopMenu()
        ui.togglePick()
        ui.setPickTargets([Self.b], names: Self.names)
        XCTAssertEqual(ui.pickFocus, Self.b, "a focus that left moves to what is there")
        ui.setPickTargets([], names: [:])
        XCTAssertFalse(ui.pickMode)
        XCTAssertNil(ui.partAsk, "the last target leaving opens no box")
    }

    // MARK: Who gets it

    func testRecipientsAreTheOpenProjectsAgentTabsInSidebarOrder() throws {
        let (ui, model, _) = try make()
        _ = ui
        let ids = PartAsks.recipients(in: model).map(\.id)
        XCTAssertEqual(ids, model.sidebarOrder(model.selectedProjectID).filter(\.isAgent).map(\.id))
        XCTAssertFalse(ids.contains("bench"), "a Terminal tab never gets a request")
        XCTAssertFalse(ids.contains("claude-3"), "nor another project's agent")
        XCTAssertEqual(ids.first, "claude-1")
        XCTAssertEqual(PartAsks.defaultRecipient(in: model), "claude-1")

        model.actions.perform(.tabFocus("bench"))
        XCTAssertEqual(model.selectedTabID, "bench")
        XCTAssertNil(PartAsks.defaultRecipient(in: model), "with a Terminal tab open the person picks")

        model.actions.perform(.projectSwitch("support-tools"))
        model.actions.perform(.tabClose("support-shell"))
        XCTAssertNil(model.selectedTab)
        XCTAssertNil(PartAsks.defaultRecipient(in: model), "no tab open")
        XCTAssertEqual(PartAsks.recipients(in: model).map(\.id), [])
    }

    func testRoutes() {
        XCTAssertEqual(PartAsks.route(for: .claudeCode), .type)
        XCTAssertEqual(PartAsks.route(for: .codex), .type)
        XCTAssertEqual(PartAsks.route(for: .antigravity), .type)
        XCTAssertEqual(PartAsks.route(for: .pi), .type)
        XCTAssertEqual(PartAsks.route(for: .copilot), .paste)
        XCTAssertEqual(PartAsks.route(for: .openCode), .paste)
    }

    func testTheGuideIsInThePartsFolder() {
        let folder = PartsManager.shared.folder
        XCTAssertEqual(PartAsks.guidePath(folder), folder.url.path + "/AGENTS.md")
        XCTAssertEqual(PartAsks.filesPath("open-prs", in: folder), folder.url.path + "/mods/open-prs")
    }

    // MARK: Sending

    func testSendTypesExactlyTheMessageIntoTheRecipient() async throws {
        let (ui, _, seam) = try make()
        ui.openAsk(.part(id: "open-prs", name: "Open PRs"), anchor: Self.a)
        ui.partAsk?.words = "add who reviews each PR"
        await ui.sendAsk()
        let expected = try XCTUnwrap(PartRequest.message("add who reviews each PR",
                                                         about: .part(id: "open-prs", name: "Open PRs"), guide: guide()))
        XCTAssertEqual(seam.calls.map(\.text), [expected])
        XCTAssertEqual(seam.calls.map(\.tab), ["claude-1"])
        XCTAssertNil(ui.partAsk, "sent: the box goes")
        XCTAssertEqual(toasts, [], "sent to the open tab: nothing to say")
    }

    func testBlankWordsSendNothing() async throws {
        let (ui, _, seam) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "  \n "
        await ui.sendAsk()
        XCTAssertTrue(seam.calls.isEmpty)
        XCTAssertNotNil(ui.partAsk)
    }

    func testAFailedSendKeepsTheBoxAndTheWords() async throws {
        let (ui, _, seam) = try make()
        seam.answer = .failed
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock in the bar"
        await ui.sendAsk()
        XCTAssertEqual(seam.calls.count, 1)
        XCTAssertEqual(ui.partAsk?.words, "a clock in the bar")
        XCTAssertEqual(ui.partAsk?.sending, false)
        XCTAssertEqual(toasts.map(\.text), ["Couldn't reach Claude 1. Your words are still here."])
    }

    func testASecondSendWhileOneIsInFlightSendsNothing() async throws {
        let (ui, _, seam) = try make()
        seam.hold = true
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        let first = Task { await ui.sendAsk() }
        while seam.waiting == nil { await Task.yield() }
        XCTAssertEqual(ui.partAsk?.sending, true)
        await ui.sendAsk()
        XCTAssertEqual(seam.calls.count, 1)
        seam.waiting?.resume()
        await first.value
        XCTAssertNil(ui.partAsk)
    }

    func testAnUnconfirmedSendClosesTheBoxSoItCantGoTwice() async throws {
        let (ui, _, seam) = try make()
        seam.answer = .unconfirmed
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        await ui.sendAsk()
        XCTAssertNil(ui.partAsk, "it may have gone in: the same words can't be sent again from here")
        XCTAssertEqual(toasts.map(\.text), ["Coral couldn't confirm it reached Claude 1. Check before sending again."])
        await ui.sendAsk()
        XCTAssertEqual(seam.calls.count, 1)
    }

    func testTheRecipientCantChangeWhileASendIsOnItsWay() async throws {
        let (ui, _, seam) = try make()
        seam.hold = true
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        let first = Task { await ui.sendAsk() }
        while seam.waiting == nil { await Task.yield() }
        ui.setAskRecipient("codex-1")
        XCTAssertEqual(ui.partAsk?.toTab, "claude-1", "it went to the one shown when ↵ was pressed")
        seam.waiting?.resume()
        await first.value
        XCTAssertNil(ui.partAsk, "and its own end still closes it")
        XCTAssertEqual(seam.calls.map(\.tab), ["claude-1"])
    }

    func testAFailedSendEndsInTheBoxThatSentIt() async throws {
        let (ui, _, seam) = try make()
        seam.hold = true
        seam.answer = .failed
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        let first = Task { await ui.sendAsk() }
        while seam.waiting == nil { await Task.yield() }
        // Another box opened meanwhile: the first one's failure is not written into it.
        ui.openAsk(.part(id: "open-prs", name: "Open PRs"), anchor: Self.a)
        ui.partAsk?.words = "something else"
        seam.waiting?.resume()
        await first.value
        XCTAssertEqual(ui.partAsk?.words, "something else")
        XCTAssertEqual(ui.partAsk?.sending, false)
        XCTAssertEqual(toasts.map(\.text), ["Couldn't reach Claude 1."])
    }

    func testTheBoxFollowsTheOpenTabUnlessThePersonPicked() throws {
        let (ui, model, _) = try make()
        ui.openAsk(.new, anchor: nil)
        XCTAssertEqual(ui.partAsk?.toTab, "claude-1")
        model.actions.perform(.tabFocus("codex-1"))
        ui.askFollowsTab()
        XCTAssertEqual(ui.partAsk?.toTab, "codex-1", "the open tab's agent gets it")
        model.actions.perform(.tabFocus("bench"))
        ui.askFollowsTab()
        XCTAssertNil(ui.partAsk?.toTab, "a Terminal tab: the person picks")
        // A pick in the menu stays through a tab switch, and goes with its project.
        ui.setAskRecipient("codex-2")
        model.actions.perform(.tabFocus("claude-1"))
        ui.askFollowsTab()
        XCTAssertEqual(ui.partAsk?.toTab, "codex-2")
        model.actions.perform(.projectSwitch("support-tools"))
        ui.askFollowsTab()
        XCTAssertEqual(ui.partAsk?.toTab, PartAsks.defaultRecipient(in: model))
        XCTAssertNotEqual(ui.partAsk?.toTab, "codex-2")
    }

    func testARecipientClosedMeanwhileSendsNothing() async throws {
        let (ui, model, seam) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        ui.setAskRecipient("codex-2")
        model.actions.perform(.tabClose("codex-2"))
        await ui.sendAsk()
        XCTAssertTrue(seam.calls.isEmpty)
        XCTAssertNotNil(ui.partAsk, "the box stays")
        XCTAssertEqual(ui.partAsk?.toTab, PartAsks.defaultRecipient(in: model))
        XCTAssertEqual(ui.partAsk?.words, "a clock")
    }

    func testATerminalTabIsRefused() async throws {
        let (ui, _, seam) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        ui.setAskRecipient("bench")
        await ui.sendAsk()
        XCTAssertTrue(seam.calls.isEmpty, "never typed into a Terminal tab")
        XCTAssertNotNil(ui.partAsk)
        XCTAssertEqual(toasts.map(\.text), ["Couldn't reach Terminal. Your words are still here."])
    }

    func testSentToAnotherTabSaysWhereWithShow() async throws {
        let (ui, model, _) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        ui.setAskRecipient("codex-1")
        await ui.sendAsk()
        let toast = try XCTUnwrap(toasts.last)
        XCTAssertEqual(toast.text, "Sent to Codex 1")
        XCTAssertEqual(toast.action, "Show")
        try XCTUnwrap(ui.toastAction(for: toast.id))()
        XCTAssertEqual(model.selectedTabID, "codex-1", "Show opens it")
    }

    func testAPasteClosesTheBoxAndSaysToPressReturn() async throws {
        let (ui, _, seam) = try make()
        seam.answer = .pasted
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        await ui.sendAsk()
        XCTAssertNil(ui.partAsk)
        XCTAssertEqual(toasts.map(\.text), ["Pasted into Claude 1. Press ↵ there to send."])
    }

    func testFixSendsTheFixingMessageForEachTrouble() async throws {
        let (ui, model, seam) = try make()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "claude-1" })
        for trouble in [PartRequest.Trouble.edit, .stopped, .neverLoaded] {
            await ui.fix("open-prs", name: "Open PRs", trouble: trouble, tab: tab)
        }
        let expected = try [PartRequest.Trouble.edit, .stopped, .neverLoaded].map { trouble in
            try XCTUnwrap(PartRequest.message(PartRequest.fixWords(trouble), about: .part(id: "open-prs", name: "Open PRs"),
                                              fixing: true, guide: guide()))
        }
        XCTAssertEqual(seam.calls.map(\.text), expected)
        XCTAssertEqual(Set(seam.calls.map(\.tab)), ["claude-1"])
        XCTAssertEqual(PartAsks.trouble(.stopped("x"), hasTree: true), .stopped)
        XCTAssertEqual(PartAsks.trouble(.edit("x"), hasTree: true), .edit)
        XCTAssertEqual(PartAsks.trouble(.edit("x"), hasTree: false), .neverLoaded)
    }

    func testTheSkillOfferHearsOnlyOfRequestsThatWentIn() async throws {
        let (ui, model, seam) = try make()
        var heard = 0
        ui.requestWentOut = { heard += 1 }
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "claude-1" })
        seam.answer = .failed
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        await ui.sendAsk()
        await ui.fix("open-prs", name: "Open PRs", trouble: .stopped, tab: tab)
        XCTAssertEqual(heard, 0, "nothing reached an agent")
        seam.answer = .sent
        await ui.sendAsk()
        XCTAssertEqual(heard, 1)
        seam.answer = .pasted
        await ui.fix("open-prs", name: "Open PRs", trouble: .stopped, tab: tab)
        XCTAssertEqual(heard, 2, "a paste the person still has to send counts: the request is in the agent's tab")
    }

    // MARK: The box

    func testABoxReplacesABoxAndSearchClosesIt() throws {
        let (ui, model, _) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "first"
        ui.openAsk(.part(id: "open-prs", name: "Open PRs"), anchor: Self.a)
        XCTAssertEqual(ui.partAsk?.target, .part(id: "open-prs", name: "Open PRs"))
        XCTAssertEqual(ui.partAsk?.words, "")
        ui.setAskRecipient("codex-1")
        // A tab switch keeps the box and its recipient.
        model.actions.perform(.tabFocus("codex-2"))
        XCTAssertEqual(ui.partAsk?.toTab, "codex-1")
        ui.openSearch()
        XCTAssertNil(ui.partAsk)
        ui.openAsk(.new, anchor: nil)
        ui.toggleTopMenu(.needs)
        XCTAssertNil(ui.partAsk)
    }

    func testNewAgentTakesTheWholeRequest() throws {
        let (ui, _, _) = try make()
        ui.openAsk(.new, anchor: nil)
        ui.askNewAgent()
        XCTAssertNotNil(ui.partAsk, "blank words: nothing happens")
        ui.partAsk?.words = "a clock"
        ui.askNewAgent()
        XCTAssertNil(ui.partAsk)
        XCTAssertTrue(ui.composerShown || ui.homeShown)
        XCTAssertEqual(ui.takeComposerPreset(),
                       PartRequest.message("a clock", about: .new, guide: guide()))
        XCTAssertNil(ui.takeComposerPreset(), "taken once")
    }

    func testNewAgentWithNowhereToStartKeepsTheWords() throws {
        let (ui, model, _) = try make()
        // Home: where loose Terminals live, and no agent can start.
        model.actions.perform(.projectSwitch(model.homeProject()))
        XCTAssertTrue(model.isHome(model.selectedProjectID))
        ui.openAsk(.new, anchor: nil)
        ui.partAsk?.words = "a clock"
        ui.askNewAgent()
        XCTAssertEqual(ui.partAsk?.words, "a clock")
        XCTAssertNil(ui.takeComposerPreset())
        XCTAssertEqual(toasts.map(\.text), ["Open a project first. Your words are still here."])
    }

    func testPlacement() {
        let window = CGSize(width: 1440, height: 900)
        let place = PartAskPlacement.place
        // The pane on the right: the box on its leading side, 12 pt off, 30% down.
        let pane = CGRect(x: 830, y: 150, width: 540, height: 700)
        XCTAssertEqual(place(pane, window, 140, 8),
                       .init(origin: CGPoint(x: 830 - 12 - 380, y: 150 + 210), width: 380, side: .leading))
        // No room before it: after it.
        let left = CGRect(x: 100, y: 100, width: 300, height: 400)
        XCTAssertEqual(place(left, window, 140, 8),
                       .init(origin: CGPoint(x: 412, y: 220), width: 380, side: .trailing))
        // No room either side: over it, centered on it.
        let wide = CGRect(x: 200, y: 100, width: 1000, height: 400)
        XCTAssertEqual(place(wide, window, 140, 8),
                       .init(origin: CGPoint(x: 700 - 190, y: 220), width: 380, side: .over))
        // Kept 12 pt inside the window.
        let low = CGRect(x: 830, y: 700, width: 540, height: 600)
        XCTAssertEqual(place(low, window, 140, 8).origin.y, 900 - 140 - 12)
        let edge = CGRect(x: 0, y: 100, width: 1440, height: 400)
        XCTAssertEqual(place(edge, window, 140, 8).origin.x, 1440 / 2 - 190)
        let small = CGSize(width: 500, height: 600)
        XCTAssertEqual(place(CGRect(x: 0, y: 0, width: 500, height: 600), small, 140, 8).origin.x, 60)
        // Nothing pointed at: 560 wide, centered, at the top given.
        XCTAssertEqual(place(nil, window, 140, 8),
                       .init(origin: CGPoint(x: (1440 - 560) / 2, y: 8), width: 560, side: .centered))
        XCTAssertEqual(place(nil, CGSize(width: 400, height: 600), 140, 8).width, 376)
    }

    func testReadingOrder() {
        let frames: [PickTarget: CGRect] = [
            Self.a: CGRect(x: 800, y: 100, width: 10, height: 10),
            Self.b: CGRect(x: 10, y: 100, width: 10, height: 10),
            Self.c: CGRect(x: 10, y: 20, width: 10, height: 10),
        ]
        XCTAssertEqual(PickOrder.order(frames), [Self.c, Self.b, Self.a])
    }

    // MARK: Actions and keys

    func testTheActionsRunByNameAndAreListedOnlyWithParts() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let window = FakeWindow()
        model.actions.window = window
        try model.actions.run("yours.pick")
        try model.actions.run("yours.ask")
        XCTAssertEqual(window.ran, [.yoursPick, .yoursAsk])

        let pick = try XCTUnwrap(CommandList.entry(for: .yoursPick))
        let ask = try XCTUnwrap(CommandList.entry(for: .yoursAsk))
        XCTAssertEqual(pick.title, "Pick what to change")
        XCTAssertEqual(ask.title, "Make it yours…")
        XCTAssertTrue(CommandList.takesFocus(.yoursAsk))
        XCTAssertFalse(CommandList.takesFocus(.yoursPick))
        XCTAssertEqual(CommandList.action(pick, in: model), .yoursPick)
        XCTAssertEqual(CommandList.action(ask, in: model), .yoursAsk)
        let saved = CommandList.partsAvailable
        defer { CommandList.partsAvailable = saved }
        CommandList.partsAvailable = { true }
        XCTAssertTrue(CommandList.available(pick, in: model))
        XCTAssertTrue(CommandList.available(ask, in: model))
        XCTAssertTrue(CommandList.matches("pick", in: model).items.contains(pick))
        CommandList.partsAvailable = { false }
        XCTAssertFalse(CommandList.available(pick, in: model))
        XCTAssertFalse(CommandList.available(ask, in: model))
        XCTAssertFalse(CommandList.matches("make it", in: model).items.contains(ask))
    }

    func testPickToChangeIsShiftCommandE() {
        XCTAssertEqual(ShortcutCommand.pickToChange.action, .yoursPick)
        XCTAssertEqual(ShortcutCommand.pickToChange.defaultCombo, .cmd("e", shift: true))
        XCTAssertEqual(ShortcutCommand.pickToChange.title, "Pick what to change")
        XCTAssertEqual(ShortcutMap.clash(.cmd("e", shift: true), except: .pickToChange, overrides: [:]), .none)
        XCTAssertEqual(ShortcutCommand.allCases.contains(.pickToChange), PartsRunnerClient.isAvailable,
                       "listed only where Parts run")
    }

    // MARK: The pane

    func testThePanesBannerNamesWhatStopped() {
        XCTAssertEqual(PartPane.title(.stopped("x"), name: "Open PRs"), "Open PRs stopped. Showing its last view.")
        XCTAssertEqual(PartPane.title(.edit("x"), name: "Open PRs"), "The new edit didn't load. Showing the last good one.")
    }
}
