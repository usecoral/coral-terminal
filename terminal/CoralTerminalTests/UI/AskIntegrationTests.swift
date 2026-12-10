import XCTest
@testable import CoralTerminal

/// The ask cards on a tab (U.4): a fixture put on a tab, answered, cleared, and which keys reach the card.
/// Nothing is sent anywhere.
@MainActor
final class AskIntegrationTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    private func fixture(_ id: String) -> AskRequest {
        guard let f = AskFixtures.fixture(id) else {
            XCTFail("no fixture \(id)")
            return AskFixtures.q1.request
        }
        return f.request
    }

    // MARK: The sample's own asks

    func testSampleAsksAreTheScreenOneCommandsAsA1Cards() throws {
        let model = sample()
        let rm = try XCTUnwrap(model.ask(for: "claude-1"))
        XCTAssertEqual(rm.agent, AskAgent(kind: .claudeCode, name: "Claude 1"))
        guard case .command(let p) = rm.content else { return XCTFail("not a command card") }
        XCTAssertEqual(p.detail, "rm -rf src/")
        XCTAssertEqual(p.reason, "Deletes 48 files. 6 aren't committed.")
        let tf = try XCTUnwrap(model.ask(for: "claude-3"))
        XCTAssertEqual(tf.agent.name, "Claude 3")
        guard case .command(let t) = tf.content else { return XCTFail("not a command card") }
        XCTAssertEqual(t.detail, "terraform destroy -target=module.staging_v1")
        XCTAssertEqual(t.reason, "Removes 14 resources from the old staging stack.")
        XCTAssertEqual(tf.waitingLine, "terraform destroy -target=module.staging_v1")
    }

    // MARK: Put, answer, clear

    func testPuttingAFixtureOnATabSetsNeedsYouAndThatTabsAgent() throws {
        let model = sample()
        XCTAssertEqual(model.tabs.first { $0.id == "codex-1" }?.status, .working)
        let before = model.totalNeedsCount
        model.putAsk(fixture("Q1"), on: "codex-1")
        let ask = try XCTUnwrap(model.ask(for: "codex-1"))
        XCTAssertEqual(ask.agent, AskAgent(kind: .codex, name: "Codex 1"))
        XCTAssertEqual(ask.content, fixture("Q1").content)
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "codex-1" })
        XCTAssertEqual(tab.status, .needsYou)
        XCTAssertEqual(tab.subtitle, "Codex 1 · needs you")
        XCTAssertEqual(model.totalNeedsCount, before + 1)
        XCTAssertEqual(model.needsCount("core-api"), 2)
        XCTAssertTrue(model.needsYouItems().map(\.id).contains("codex-1"))
        XCTAssertEqual(model.pickUp(in: "core-api").first?.status, .needsYou)
    }

    func testANotePlaceholderNamesTheTabsAgent() throws {
        let model = sample()
        model.putAsk(fixture("Q3"), on: "codex-3")
        guard case .questions(let q) = try XCTUnwrap(model.ask(for: "codex-3")).content else { return XCTFail() }
        XCTAssertEqual(q.notePlaceholder, "Add a note for Codex 3 (optional)")
    }

    func testTheSameFixtureTwiceIsAFreshCard() throws {
        let model = sample()
        let ui = WorkspaceUI()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "codex-1" })
        model.putAsk(fixture("Q1"), on: tab.id)
        let first = try XCTUnwrap(ui.askCard(for: tab, in: model.actions))
        XCTAssertTrue(first === ui.askCard(for: tab, in: model.actions), "the card lives while its ask waits")
        model.putAsk(fixture("Q1"), on: tab.id)
        let second = try XCTUnwrap(ui.askCard(for: tab, in: model.actions))
        XCTAssertFalse(first === second)
    }

    func testShellsTakeNoAsk() {
        let model = sample()
        model.putAsk(fixture("A1"), on: "bench")
        XCTAssertNil(model.ask(for: "bench"))
        XCTAssertEqual(model.tabs.first { $0.id == "bench" }?.status, .idle)
    }

    func testAnsweringByKeyClearsTheAskSetsWorkingAndSaysWhatWasChosen() throws {
        let model = sample()
        let ui = WorkspaceUI()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "claude-1" })
        let card = try XCTUnwrap(ui.askCard(for: tab, in: model.actions))
        XCTAssertEqual(card.handle(.commandReturn), .answered(.permission(.allowOnce)))
        XCTAssertNil(model.ask(for: "claude-1"))
        XCTAssertEqual(model.tabs.first { $0.id == "claude-1" }?.status, .working)
        XCTAssertEqual(model.toast?.text, "Allowed once · sample, nothing sent")
        XCTAssertNil(ui.askCard(for: tab, in: model.actions))
    }

    func testAnsweringAQuestionSaysThePick() throws {
        let model = sample()
        let ui = WorkspaceUI()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "claude-1" })
        model.putAsk(fixture("Q1"), on: tab.id)
        let card = try XCTUnwrap(ui.askCard(for: tab, in: model.actions))
        card.handle(.char("1"))
        card.handle(.return)
        XCTAssertNil(model.ask(for: tab.id))
        XCTAssertEqual(model.toast?.text, "Picked Cache hot queries · sample, nothing sent")
    }

    func testToastLines() {
        let a1 = fixture("A1"), a6 = fixture("A6"), p1 = fixture("P1"), q4 = fixture("Q4"), a5 = fixture("A5")
        XCTAssertEqual(AskAnswer.permission(.deny).toastLine(for: a1), "Denied · sample, nothing sent")
        XCTAssertEqual(AskAnswer.permission(.always).toastLine(for: a1), "Always allowed · sample, nothing sent")
        XCTAssertEqual(AskAnswer.permission(.deny).toastLine(for: a6), "Kept it stopped · sample, nothing sent")
        XCTAssertEqual(AskAnswer.plan(.autoMode, note: nil).toastLine(for: p1),
                       "Approved the plan in auto mode · sample, nothing sent")
        XCTAssertEqual(AskAnswer.questions([QuestionAnswer(picks: [0]), QuestionAnswer(picks: [1]),
                                            QuestionAnswer(picks: [0])]).toastLine(for: q4),
                       "Answered 3 questions · sample, nothing sent")
        XCTAssertEqual(AskAnswer.form(.declined).toastLine(for: a5), "Declined the form · sample, nothing sent")
        for line in [AskAnswer.permission(.allowForTask).toastLine(for: a1)] {
            XCTAssertFalse(line.contains("\u{2014}"))
        }
    }

    func testClearingRemovesTheAskAndSetsWorking() {
        let model = sample()
        model.clearAsk(for: "claude-3")
        XCTAssertNil(model.ask(for: "claude-3"))
        XCTAssertEqual(model.tabs.first { $0.id == "claude-3" }?.status, .working)
        XCTAssertNil(model.toast)
        // Nothing to clear: the status is left alone.
        model.setStatus(.done, of: "claude-3")
        model.clearAsk(for: "claude-3")
        XCTAssertEqual(model.tabs.first { $0.id == "claude-3" }?.status, .done)
    }

    func testClosingATabDropsItsAsk() {
        let model = sample()
        model.closeTab("claude-1")
        XCTAssertNil(model.ask(for: "claude-1"))
    }

    func testASecretFlipsTheTabToTerminal() throws {
        let model = sample()
        let ui = WorkspaceUI()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "codex-3" })
        model.putAsk(fixture("Q7"), on: tab.id)
        // In Chat (⌘E from the Terminal face agent tabs open on), the card offers the switch.
        ui.setFace(.chat, for: tab)
        XCTAssertEqual(ui.face(for: tab), .chat)
        let card = try XCTUnwrap(ui.askCard(for: tab, in: model.actions))
        XCTAssertEqual(card.handle(.commandE), .handled)
        XCTAssertEqual(ui.face(for: tab), .terminal)
        // Still waiting: the agent's own screen takes the answer.
        XCTAssertNotNil(model.ask(for: tab.id))
        XCTAssertEqual(model.ask(for: tab.id)?.waitingLine, "a secret")
    }

    // MARK: Routing

    private static let answerKeys: [AskKey] = [.commandReturn, .optionCommandReturn, .commandDelete, .commandO]
    private static let otherKeys: [AskKey] = [.char("1"), .char("a"), .return, .shiftReturn, .up, .down, .tab, .space,
                                              .delete, .commandE, AskKey(base: .character("v"), command: true)]

    private func route(_ key: AskKey, _ face: TabFace, empty: Bool, _ focus: AskKeyRoute.Focus = .composer)
        -> AskKeyRoute {
        AskKeyRoute.route(key: key, face: face, composerEmpty: empty, focus: focus)
    }

    func testChatWithAnEmptyComposerGivesTheCardEveryKeyFirst() {
        for key in Self.answerKeys + Self.otherKeys + [.escape] {
            XCTAssertEqual(route(key, .chat, empty: true), .card, "\(key)")
            // Nothing text-like focused (the transcript): the same.
            XCTAssertEqual(route(key, .chat, empty: true, .other), .card, "\(key)")
        }
    }

    func testChatWithTextInTheComposerOnlyAnswerKeysAndEscReachTheCard() {
        // ⌘⌫ deletes back to the line's start in a message being typed: never Deny or Decline from there.
        XCTAssertEqual(route(.commandDelete, .chat, empty: false), .pass)
        for key in Self.answerKeys.filter({ $0 != .commandDelete }) + [.escape, .optionD] {
            XCTAssertEqual(route(key, .chat, empty: false), .card, "\(key)")
            XCTAssertEqual(route(key, .chat, empty: false, .other), .card, "\(key)")
        }
        for key in Self.otherKeys {
            XCTAssertEqual(route(key, .chat, empty: false), .pass, "\(key)")
        }
    }

    func testTerminalOnlyAnswerKeysReachTheCard() {
        for empty in [true, false] {
            for key in Self.answerKeys {
                XCTAssertEqual(route(key, .terminal, empty: empty, .other), .card, "\(key)")
            }
            for key in Self.otherKeys + [.escape, .optionD] {
                XCTAssertEqual(route(key, .terminal, empty: empty, .other), .pass, "\(key)")
            }
        }
    }

    func testAnotherTextFieldKeepsItsKeys() {
        for face in [TabFace.chat, .terminal] {
            for empty in [true, false] {
                for key in Self.answerKeys + Self.otherKeys + [.escape] {
                    XCTAssertEqual(route(key, face, empty: empty, .otherText), .pass, "\(face) \(key)")
                }
            }
        }
    }

    func testTypingStartsYourOwnWordsOnlyThroughAnEmptyComposer() {
        // A question card types your own words from a letter only when the router hands it the letter.
        let card = AskCardState(request: fixture("Q1"))
        for (empty, focus, expected) in [(true, AskKeyRoute.Focus.composer, true), (true, .other, true),
                                         (false, .composer, false), (true, .otherText, false)] {
            let routed = route(.char("h"), .chat, empty: empty, focus) == .card
            XCTAssertEqual(routed, expected, "empty \(empty) focus \(focus)")
        }
        XCTAssertEqual(card.handle(.char("h")), .handled)
        XCTAssertEqual(card.field, .ownWords)
    }

    func testAnIgnoredKeyStillGoesOn() {
        // Return on a command card with an empty composer: routed to the card, which ignores it, so the
        // composer gets it.
        let card = AskCardState(request: fixture("A1"))
        XCTAssertEqual(route(.return, .chat, empty: true), .card)
        XCTAssertEqual(card.handle(.return), .ignored)
        XCTAssertEqual(card.handle(.commandDelete), .answered(.permission(.deny)))
    }
}
