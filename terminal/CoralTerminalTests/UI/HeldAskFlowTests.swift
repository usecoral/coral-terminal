import CoralKit
import TerminalKit
import XCTest
@testable import CoralTerminal

/// Real asks on a tab (T3.1, T3.4): the host's events through the window's model, with a fake link that records what
/// was sent. Sample asks keep their own path (`AskIntegrationTests`).
@MainActor
final class HeldAskFlowTests: XCTestCase {
    private var sent: [(answerID: UUID, askID: UUID, reply: Data)] = []
    private var released: [UUID] = []

    private func model() -> WorkspaceModel {
        let model = WorkspaceModel(source: SampleWorkspace())
        sent = []
        released = []
        model.sendHeldAnswer = { [unowned self] askID, reply in
            let id = UUID()
            sent.append((id, askID, reply))
            return id
        }
        model.releaseHeldAsk = { [unowned self] in released.append($0) }
        return model
    }

    private func bash() throws -> [UInt8] { try HeldAskCardTests.envelope("A1-claude-PermissionRequest.json") }
    private func web() throws -> [UInt8] { try HeldAskCardTests.envelope("A3-claude-PermissionRequest.json") }

    private func status(_ model: WorkspaceModel, _ tab: String) -> AgentStatus? {
        model.tabs.first { $0.id == tab }?.status
    }

    func testARealAskPutsItsCardAndNeedsYou() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        let request = try XCTUnwrap(model.ask(for: "codex-1"))
        XCTAssertEqual(request.id, "held·\(ask.uuidString)")
        XCTAssertEqual(request.agent, AskAgent(kind: .codex, name: "Codex 1"))
        guard case .command(let p) = request.content else { return XCTFail("not a command") }
        XCTAssertEqual(p.detail, #"python3 -c "print(6*7)""#)
        XCTAssertEqual(status(model, "codex-1"), .needsYou)
        XCTAssertTrue(model.showsHeldAsk(on: "codex-1"))
    }

    /// Flipped to Terminal: Codex's cards (shown or waiting) leave quietly and go back to the agent, whose prompt
    /// shows only then. Claude Code's stay for Chat: its own dialog asks too, and either answer wins.
    func testReleasingATabsAsksReturnsCodexsWithNoToastAndKeepsClaudes() throws {
        let model = model()
        let codex = UUID(), claude = UUID(), codexQuestion = UUID()
        model.putHeldAsk(id: codex, payload: try HeldAskCardTests.envelope("A2-codex-PermissionRequest.json"), on: "codex-1")
        model.putHeldAsk(id: claude, payload: try bash(), on: "codex-1")
        model.putHeldAsk(id: codexQuestion, payload: try HeldAskCardTests.envelope("Q4-codex-PreToolUse.json"), on: "codex-1")
        XCTAssertEqual(model.releaseHeldAsks(on: "codex-1"), [codex, codexQuestion])
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(claude.uuidString)", "Claude's card is next, for Chat")
        XCTAssertTrue(model.showsHeldAsk(on: "codex-1"))
        model.resolveHeldAsk(id: codex, state: .withdrawn)
        XCTAssertNil(model.toast, "handed back here, so no \"Answered elsewhere\"")
    }

    /// Clear ask on Codex's real card, or closing its tab: the shown ask (and on close, the waiting ones) go back to
    /// the agent, whose prompt would otherwise never ask, and their end needs no toast.
    func testDroppedCardsGoBackToTheAgent() throws {
        let model = model()
        let shown = UUID(), waiting = UUID(), other = UUID()
        let codex = try HeldAskCardTests.envelope("A2-codex-PermissionRequest.json")
        model.putHeldAsk(id: shown, payload: codex, on: "codex-1")
        model.putHeldAsk(id: waiting, payload: try bash(), on: "codex-1")
        model.clearAsk(for: "codex-1")
        XCTAssertEqual(released, [shown])
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(waiting.uuidString)", "the waiting one is next")
        model.resolveHeldAsk(id: shown, state: .withdrawn)
        XCTAssertNil(model.toast)

        // Claude Code's card: its own dialog asks already, so it stays held there.
        model.clearAsk(for: "codex-1")
        XCTAssertEqual(released, [shown])

        model.putHeldAsk(id: other, payload: codex, on: "codex-1")
        model.putHeldAsk(id: waiting, payload: try bash(), on: "codex-1")
        model.closeTab("codex-1")
        XCTAssertEqual(released, [shown, other, waiting])
    }

    /// A Terminal tab shows no card: the agent's own prompt asks (the window hands those back before this, too).
    func testATerminalTabsAskGoesBackToTheAgent() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "bench")
        XCTAssertNil(model.ask(for: "bench"))
        XCTAssertEqual(released, [ask])
    }

    /// No card, no tab: the ask goes back to the agent, so nothing waits on it unseen.
    func testAsksWithNoCardOrNoTabGoBackToTheAgent() throws {
        let model = model()
        let asks = [UUID(), UUID(), UUID()]
        // A plan with no text: Claude's own Yes / No answers it.
        let emptyPlan: [String: Any] = ["payload": ["hook_event_name": "PermissionRequest", "tool_name": "ExitPlanMode",
                                                    "tool_input": [String: Any]()]]
        model.putHeldAsk(id: asks[0], payload: Array(try JSONSerialization.data(withJSONObject: emptyPlan)), on: "codex-1")
        model.putHeldAsk(id: asks[1], payload: Array("garbage".utf8), on: "codex-1")
        model.putHeldAsk(id: asks[2], payload: try bash(), on: "no-such-tab")
        XCTAssertNil(model.ask(for: "codex-1"))
        XCTAssertEqual(status(model, "codex-1"), .working)
        XCTAssertEqual(released, asks)
    }

    /// A plan's first choice sends the mode its card named (T3.7), and a question its answers (T3.6).
    func testPlanAndQuestionCardsSendTheirReplies() throws {
        let model = model()
        let plan = try HeldAskCardTests.envelope("P1-claude-PermissionRequest.json")
        model.putHeldAsk(id: UUID(), payload: plan, on: "codex-1")
        guard case .plan(let shown)? = model.ask(for: "codex-1")?.content else { return XCTFail("no plan card") }
        model.answerAsk(for: "codex-1", with: .plan(.autoMode, note: nil))
        XCTAssertEqual(sent.last?.reply, HeldAskCard.reply(.plan(.autoMode, note: nil), payload: plan, shown: .plan(shown)))
        let question = try HeldAskCardTests.envelope("Q1-claude-PermissionRequest.json")
        model.putHeldAsk(id: UUID(), payload: question, on: "codex-1")
        guard case .questions? = model.ask(for: "codex-1")?.content else { return XCTFail("no question card") }
        model.answerAsk(for: "codex-1", with: .questions([QuestionAnswer(picks: [1])]))
        XCTAssertEqual(sent.last?.reply, HeldAskCard.reply(.questions([QuestionAnswer(picks: [1])]), payload: question))
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(released.isEmpty)
    }

    /// One already here (sent again by a sync) is neither shown twice nor handed back.
    func testTheSameAskAgainIsIgnored() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        XCTAssertTrue(released.isEmpty)
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(ask.uuidString)")
    }

    /// At most 16 wait behind the shown card; the next goes back to the agent.
    func testTooManyWaitingGoBackToTheAgent() throws {
        let model = model()
        model.putHeldAsk(id: UUID(), payload: try bash(), on: "codex-1")
        for _ in 0..<WorkspaceModel.maxWaitingAsks { model.putHeldAsk(id: UUID(), payload: try web(), on: "codex-1") }
        XCTAssertTrue(released.isEmpty)
        let over = UUID()
        model.putHeldAsk(id: over, payload: try web(), on: "codex-1")
        XCTAssertEqual(released, [over])
    }

    func testAnsweredInTheAgentTheCardLeavesWithAToast() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.resolveHeldAsk(id: ask, state: .withdrawn)
        XCTAssertNil(model.ask(for: "codex-1"))
        XCTAssertEqual(model.toast?.text, "Answered elsewhere")
        XCTAssertTrue(sent.isEmpty)
    }

    /// Claude Code's card waits in Chat while its tab shows Terminal; answered in that terminal, nothing to tell.
    func testAnsweredOnATabShowingTerminalLeavesQuietly() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.resolveHeldAsk(id: ask, state: .withdrawn) { $0 == "codex-1" }
        XCTAssertNil(model.ask(for: "codex-1"))
        XCTAssertNil(model.toast)
    }

    func testAnsweredByAnotherAppTheCardLeavesQuietly() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.resolveHeldAsk(id: ask, state: .answered)
        XCTAssertNil(model.ask(for: "codex-1"))
        XCTAssertNil(model.toast)
    }

    func testAnsweredHereSendsTheReplyAndWonSaysTheChoice() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        XCTAssertNil(model.ask(for: "codex-1"), "the card leaves at once")
        XCTAssertEqual(status(model, "codex-1"), .working)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.askID, ask)
        XCTAssertEqual(sent.first?.reply, AgentHookReply.allow)
        XCTAssertNil(model.toast, "the toast waits for the host")
        // The host's end of this ask comes too; it needs no toast of its own.
        model.resolveHeldAsk(id: ask, state: .answered)
        XCTAssertNil(model.toast)
        model.heldAnswerResult(answerID: try XCTUnwrap(sent.first?.answerID), outcome: .won)
        XCTAssertEqual(model.toast?.text, "Allowed once")
    }

    func testDenySendsCoralsDefaultDeny() throws {
        let model = model()
        model.putHeldAsk(id: UUID(), payload: try bash(), on: "codex-1")
        model.answerAsk(for: "codex-1", with: .permission(.deny))
        XCTAssertEqual(sent.first?.reply, AgentHookReply.userDeny(""))
        model.heldAnswerResult(answerID: try XCTUnwrap(sent.first?.answerID), outcome: .won)
        XCTAssertEqual(model.toast?.text, "Denied")
    }

    func testAnswersThatDidntWinSaySo() throws {
        let model = model()
        // The test target has an `AnswerOutcome` of its own, so each outcome is written where the model takes it.
        let results: [(String, (WorkspaceModel, UUID) -> Void)] = [
            ("Didn't reach the agent. Check its screen.", { $0.heldAnswerResult(answerID: $1, outcome: .lost) }),
            ("Didn't reach the agent. Check its screen.", { $0.heldAnswerResult(answerID: $1, outcome: .unknown) }),
            ("Already answered elsewhere", { $0.heldAnswerResult(answerID: $1, outcome: .already(.withdrawn, by: 0)) }),
        ]
        for (line, result) in results {
            model.dismissToast()
            sent = []
            model.putHeldAsk(id: UUID(), payload: try bash(), on: "codex-1")
            model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
            result(model, try XCTUnwrap(sent.first?.answerID))
            XCTAssertEqual(model.toast?.text, line)
        }
        model.dismissToast()
        sent = []
        model.putHeldAsk(id: UUID(), payload: try bash(), on: "codex-1")
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        model.heldAnswerResult(answerID: try XCTUnwrap(sent.first?.answerID), outcome: .already(.answered, by: 3))
        XCTAssertNil(model.toast, "another app answered: nothing to say")
        model.heldAnswerResult(answerID: UUID(), outcome: .won)
        XCTAssertNil(model.toast, "not an answer of this window's")
    }

    /// Nothing went out: the ask goes back to the agent, so its own prompt asks again.
    func testNoLinkSaysItDidntReachAndHandsItBack() throws {
        let model = model()
        model.sendHeldAnswer = nil
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        XCTAssertNil(model.ask(for: "codex-1"))
        XCTAssertEqual(model.toast?.text, "Didn't reach the agent. Check its screen.")
        XCTAssertEqual(released, [ask])
    }

    func testStatesFollowTheHostButACardHoldsNeedsYou() throws {
        let model = model()
        model.setHostState(.done, of: "codex-1")
        XCTAssertEqual(status(model, "codex-1"), .done)
        model.setHostState(.gone, of: "codex-1")
        XCTAssertEqual(status(model, "codex-1"), .idle)
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.setHostState(.working, of: "codex-1")
        XCTAssertEqual(status(model, "codex-1"), .needsYou, "the card still shows")
        model.resolveHeldAsk(id: ask, state: .withdrawn)
        XCTAssertEqual(status(model, "codex-1"), .working, "the host's last word once the card left")
        model.setHostState(.idle, of: "codex-1")
        XCTAssertEqual(status(model, "codex-1"), .idle)
    }

    func testASecondAskWaitsForTheFirst() throws {
        let model = model()
        let first = UUID(), second = UUID()
        model.putHeldAsk(id: first, payload: try bash(), on: "codex-1")
        model.putHeldAsk(id: second, payload: try web(), on: "codex-1")
        model.putHeldAsk(id: first, payload: try bash(), on: "codex-1")
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(first.uuidString)")
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(second.uuidString)")
        XCTAssertEqual(status(model, "codex-1"), .needsYou)
        model.answerAsk(for: "codex-1", with: .permission(.deny))
        XCTAssertEqual(sent.map(\.askID), [first, second])
        XCTAssertNil(model.ask(for: "codex-1"))
    }

    func testAQueuedAskThatEndsNeverShows() throws {
        let model = model()
        let first = UUID(), second = UUID()
        model.putHeldAsk(id: first, payload: try bash(), on: "codex-1")
        model.putHeldAsk(id: second, payload: try web(), on: "codex-1")
        model.resolveHeldAsk(id: second, state: .withdrawn)
        XCTAssertNil(model.toast, "it never showed")
        model.resolveHeldAsk(id: first, state: .withdrawn)
        XCTAssertNil(model.ask(for: "codex-1"))
    }

    func testSampleAsksKeepTheirOwnToastAndSendNothing() throws {
        let model = model()
        let a1 = try XCTUnwrap(AskFixtures.fixture("A1")).request
        model.putAsk(a1, on: "codex-1")
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        XCTAssertEqual(model.toast?.text, "Allowed once · sample, nothing sent")
        XCTAssertTrue(sent.isEmpty)
    }

    func testASampleAskOverARealOneHandsBackToIt() throws {
        let model = model()
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try bash(), on: "codex-1")
        model.putAsk(try XCTUnwrap(AskFixtures.fixture("A1")).request, on: "codex-1")
        XCTAssertFalse(model.showsHeldAsk(on: "codex-1"))
        model.answerAsk(for: "codex-1", with: .permission(.allowOnce))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(model.ask(for: "codex-1")?.id, "held·\(ask.uuidString)")
    }
}
