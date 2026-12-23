import CoralHistory
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The agents' own pickers as Claude Code 2.1.355 and Codex 0.180.0 draw them (captured 2026-12-23), and the keys Coral
/// presses in them.
@MainActor
final class ModelSwitchTests: XCTestCase {
    /// An agent that draws its picker and moves it by the keys, as the real ones do.
    @MainActor
    final class Agent {
        enum Page { case prompt, effort, models, confirm, codexModels, codexEffort, codexMore, strange }
        var page = Page.prompt
        var keys: [ModelSwitch.Key] = []
        var typed: [String] = []
        var said = ""
        var words = "", grey = false, narrow = false
        var level = 1, row = 0, asks = false, wrong = false, opens = true, refuses = false, slow = 0
        var yes = "Yes, switch to Haiku 5.5"
        let codex: Bool
        static let levels = ["low", "medium", "high", "xhigh", "max"]
        static let claude = [("Default (recommended)", "Use the default model (currently Opus 5.6) · $4/$20 per Mtok"), ("Opus", "Opus 5.6 · For complex work"),
                             ("Fable", "Fable 5.2 · For your toughest challenges"), ("Sonnet ✔", "Sonnet 5.6 · Most efficient"), ("Haiku", "Haiku 5.5 · Fastest for quick answers")]
        static let gpt = ["GPT-6.3 Astra (current)", "GPT-6.2 Sol", "GPT-6.2 Astra", "GPT-6.1 Terra", "GPT-6.1 Sol", "GPT-6 Astra", "GPT-6 Sol", "GPT-6 Luna", "GPT-5.6 Sol", "GPT-5.6 Terra", "GPT-5.6 Luna"]
        static let efforts = ["Low (default)", "Medium (current)", "High", "Extra high", "Persistent", "More reasoning…"]
        var model = "GPT-6.3 Astra"
        init(codex: Bool = false) { self.codex = codex }

        private func list(_ rows: [String], mark: String) -> String {
            rows.enumerated().map { "\($0.offset == row ? mark : " ") \($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        }
        /// 60 columns break the hints in two.
        var screen: String {
            narrow ? drawn.replacingOccurrences(of: "esc to cancel", with: "esc to\n  cancel") : drawn
        }
        private var drawn: String {
            switch page {
            case .prompt:
                return codex ? "\(said)\n────────────\n› Ask Codex to do anything\n────────────\n  GPT-6.3 Astra medium · /tmp/proj"
                    : "❯ hello\n⏺ Hello there.\n\(said)\n────────────\n❯ \(words)\n────────────\n  ⏵⏵ auto mode on (shift+tab to cycle)"
            case .effort:
                let at = [1, 10, 19, 27, 40][level]
                return "▔▔▔▔▔\n  Effort\n                        Faster                             Smarter\n                        "
                    + String(repeating: "─", count: at) + "▲" + String(repeating: "─", count: 41 - at) + "      Ultracode  off\n"
                    + "                        low     medium     high     xhigh      max      tab to toggle\n"
                    + (level == 4 ? "   May use excessive tokens\n  ←/→ to adjust · enter to use this session only · esc to cancel"
                        : "  ←/→ to adjust · s to use this session only · enter to save · esc to cancel")
            case .models:
                return "  Select model\n  Your pick is the default for new sessions. For other models, use --model.\n"
                    + list(Self.claude.map { $0.0.padding(toLength: 25, withPad: " ", startingAt: 0) + $0.1 }, mark: "  ❯")
                    + "\n                              prompts over 100k)\n  ● High effort ←/→ to adjust\n  ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel"
            case .confirm:
                return "  Switch model?\n  Your next response will be slower and use more tokens\n" + list([yes, "No, go back"], mark: "  ❯")
                    + "\n  enter to confirm · esc to cancel"
            case .codexModels:
                let from = max(0, row - 7)
                return "  Select Model and Effort\n" + Self.gpt.enumerated().filter { (from..<from + 8).contains($0.offset) }
                    .map { "\($0.offset == row ? "›" : " ") \($0.offset < 9 ? "\($0.offset + 1). " : "    ")\($0.element.padding(toLength: 26, withPad: " ", startingAt: 0))A model." }
                    .joined(separator: "\n") + "\n↓\n  enter select · esc back"
            case .codexEffort:
                return "  Select Reasoning Level for \(model)\n" + list(Self.efforts.map { $0.padding(toLength: 20, withPad: " ", startingAt: 0) + "Words" }, mark: "›")
                    + (row == 5 ? "\n  enter select · esc back" : "\n  enter default · s session · esc back")
            case .codexMore:
                return "  Advanced Reasoning\n  ⚠ Consumes usage limits faster\n" + list(["Max    For difficult problems", "Ultra  For demanding work"], mark: "›")
                    + "\n  enter default · s session · esc back"
            case .strange: return "  Something new\n  Enter to confirm · Esc to cancel"
            }
        }
        func press(_ key: ModelSwitch.Key) {
            keys.append(key)
            switch (page, key) {
            case (_, .escape): page = page == .codexEffort ? .codexModels : page == .codexMore ? .codexEffort : .prompt
            case (.effort, .left): level = max(0, level - 1)
            case (.effort, .right): level = min(4, level + 1)
            case (.effort, .session), (.effort, .enter):
                said = "❯ /effort\n  ⎿  Set effort level to \(Self.levels[level]) (this session\n     only): Words"; page = .prompt
            case (.models, .session), (.models, .enter):
                if asks { page = .confirm; row = 0 } else { finish(Self.claude[row].1.components(separatedBy: " · ")[0]) }
            case (.confirm, .enter): finish("Haiku 5.5")
            case (.codexModels, .enter): model = wrong ? "GPT-9" : Self.gpt[row].replacingOccurrences(of: " (current)", with: ""); page = .codexEffort; row = 1
            case (.codexEffort, .enter) where row == 5: page = .codexMore; row = 0
            case (.codexEffort, .session), (.codexEffort, .enter):
                said = "• Model changed to \(model.lowercased().replacingOccurrences(of: " ", with: "-")) \(["low", "medium", "high", "xhigh"][row]) for this session only"; page = .prompt
            case (.codexMore, .session): said = "• Model changed to \(model.lowercased().replacingOccurrences(of: " ", with: "-")) \(["max", "ultra"][row]) for this session only"; page = .prompt
            case (.prompt, .space): words = grey ? "" : words + " "
            case (.prompt, .backspace): if !grey { words.removeLast() }
            case (_, .up): row = max(0, row - 1)
            case (_, .down): row = min((page == .codexModels ? 11 : page == .models ? 5 : page == .codexMore ? 2 : 6) - 1, row + 1)
            default: break
            }
        }
        private func finish(_ name: String) { said = "❯ /model\n  ⎿  Set model to \(name) for this session only"; page = .prompt }

        var seams: ModelSwitch.Seams {
            .init(screen: { self.screen }, type: { text in
                self.typed.append(text)
                if self.refuses { self.page = .strange; return false }
                guard self.opens else { return true }
                self.page = self.codex ? .codexModels : text == "/effort" ? .effort : .models
                self.row = self.codex ? 0 : 3
                return true
            }, press: { self.press($0); return true }, sleep: { _ in await Task.yield() })
        }
    }

    private let opus = SessionModel(name: "Opus 5.6", effort: "medium")
    private let astra = SessionModel(name: "GPT-6.3-Astra", effort: "medium")

    private func run(_ agent: Agent, _ to: ModelChange.To, newChats: Bool = false, confirmed: Bool = false) async -> ModelSwitch.Outcome {
        await ModelSwitch.run(ModelChange(to: to, forNewChats: newChats, confirmed: confirmed), kind: agent.codex ? .codex : .claudeCode,
                              now: agent.codex ? astra : opus, seams: agent.seams)
    }

    func testClaudeEffortIsForThisSessionOnly() async {
        let agent = Agent()
        let outcome = await run(agent, .effort("xhigh"))
        XCTAssertEqual(outcome, .done(SessionModel(name: "Opus 5.6", effort: "xhigh")))
        XCTAssertEqual(agent.typed, ["/effort"], "a level typed with it would be saved for every new chat")
        XCTAssertEqual(agent.keys, [.right, .right, .session])
    }

    func testAtMaxReturnIsTheSessionKey() async {
        let agent = Agent()
        let outcome = await run(agent, .effort("max"))
        XCTAssertEqual(outcome, .done(SessionModel(name: "Opus 5.6", effort: "max")))
        XCTAssertEqual(agent.keys, [.right, .right, .right, .enter])
    }

    func testClaudeModelTakesItsOwnRowAndTheEffortShown() async {
        let agent = Agent()
        let outcome = await run(agent, .model(ModelOption(id: "opus", name: "Opus 5.6")))
        XCTAssertEqual(outcome, .done(SessionModel(name: "Opus 5.6", effort: "high")))
        XCTAssertEqual(agent.keys, [.up, .up, .session], "not the Default row")
    }

    func testUseForNewChatsPressesReturn() async {
        let agent = Agent()
        let outcome = await run(agent, .model(ModelOption(id: "fable", name: "Fable 5.2")), newChats: true)
        XCTAssertEqual(outcome, .done(SessionModel(name: "Fable 5.2", effort: "high")))
        XCTAssertEqual(agent.keys, [.up, .enter])
    }

    func testClaudesOwnQuestionIsThePersonsToAnswer() async {
        let haiku = ModelChange.To.model(ModelOption(id: "haiku", name: "Haiku 5.5"))
        let agent = Agent()
        agent.asks = true
        var outcome = await run(agent, haiku)
        XCTAssertEqual(outcome, .asks)
        XCTAssertEqual(agent.keys, [.down, .session, .escape])
        XCTAssertEqual(agent.page, .prompt)
        agent.keys = []
        outcome = await run(agent, haiku, confirmed: true)
        XCTAssertEqual(outcome, .done(SessionModel(name: "Haiku 5.5", effort: "high")))
        XCTAssertEqual(agent.keys, [.down, .session, .enter])
    }

    func testCodexEffortAndItsSecondPage() async {
        let agent = Agent(codex: true)
        var outcome = await run(agent, .effort("high"))
        XCTAssertEqual(outcome, .done(SessionModel(name: "GPT-6.3-Astra", effort: "high")))
        XCTAssertEqual(agent.keys, [.enter, .down, .session])
        agent.keys = []
        outcome = await run(agent, .effort("ultra"))
        XCTAssertEqual(outcome, .done(SessionModel(name: "GPT-6.3-Astra", effort: "ultra")))
        XCTAssertEqual(agent.keys, [.enter, .down, .down, .down, .down, .enter, .down, .session])
    }

    /// Its rows after the ninth have no number, and it doesn't have the level the chat runs at.
    func testCodexModelFarDownTheListAtItsOwnDefault() async {
        let agent = Agent(codex: true)
        let outcome = await run(agent, .model(ModelOption(id: "gpt-5.6-luna", name: "GPT-5.6-Luna", efforts: ["low", "high"])))
        XCTAssertEqual(outcome, .done(SessionModel(name: "GPT-5.6-Luna", effort: "low")))
        XCTAssertEqual(agent.keys, Array(repeating: .down, count: 10) + [.enter, .up, .session])
    }

    func testAnythingUnexpectedIsClosedAndChangesNothing() async {
        // A model that isn't in the list.
        var agent = Agent()
        var outcome = await run(agent, .model(ModelOption(id: "x", name: "Opus 9")))
        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(agent.keys.contains(.session) || agent.keys.contains(.enter))
        XCTAssertEqual(agent.page, .prompt)
        // Codex opens the levels of another model than the one asked for.
        agent = Agent(codex: true)
        agent.wrong = true
        outcome = await run(agent, .model(ModelOption(id: "gpt-5.6-luna", name: "GPT-5.6-Luna", efforts: ["low", "medium"])))
        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(agent.keys.contains(.session))
        XCTAssertEqual(agent.page, .prompt)
        // No picker came: no key at all.
        agent = Agent()
        agent.opens = false
        outcome = await run(agent, .effort("low"))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(agent.keys, [])
        // One is open already, by the person's own hand.
        agent.page = .effort
        outcome = await run(agent, .effort("low"))
        XCTAssertEqual(outcome, .busy)
        XCTAssertEqual(agent.keys, [])
    }

    /// Another question's "Yes" (a permission) is never the one the person said.
    func testAYesToSomethingElseIsNeverPressed() async {
        let agent = Agent()
        agent.asks = true
        agent.yes = "Yes"
        let outcome = await run(agent, .model(ModelOption(id: "haiku", name: "Haiku 5.5")), confirmed: true)
        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(agent.keys.contains(.enter))
    }

    /// The agent took no command: whatever it shows now isn't Coral's to close.
    func testNoKeyWhenTheCommandDidNotGoIn() async {
        for codex in [false, true] {
            let agent = Agent(codex: codex)
            agent.refuses = true
            let outcome = await run(agent, .effort("low"))
            XCTAssertEqual(outcome, .failed)
            XCTAssertEqual(agent.keys, [])
        }
    }

    func testAMessageNeverAnswersAnOpenPicker() {
        for page in [Agent.Page.effort, .models, .confirm] {
            let agent = Agent()
            agent.page = page
            XCTAssertFalse(ChatLive.claudeReady(agent.screen, started: true))
            agent.level = 4
            XCTAssertFalse(ChatLive.claudeReady(agent.screen, started: true))
        }
        let ultra = "• Hi\n──────────\n» Ask Codex to do anything\n──────────\n                U L T R A"
        XCTAssertTrue(ChatLive.inputEmpty(.codex, screen: ultra))
        XCTAssertFalse(ChatLive.inputEmpty(.codex, screen: ultra.replacingOccurrences(of: "Ask Codex to do anything", with: "my draft")))
    }

    func testANarrowTerminalsWrappedHint() async {
        let agent = Agent()
        agent.narrow = true
        agent.page = .confirm
        XCTAssertEqual(ModelSwitch.picker(on: agent.screen)?.kind, .confirm)
        XCTAssertFalse(ChatLive.claudeReady(agent.screen, started: true), "a message's Return would answer it")
        agent.page = .prompt
        let effort = await run(agent, .effort("high"))
        XCTAssertEqual(effort, .done(SessionModel(name: "Opus 5.6", effort: "high")))
        agent.asks = true
        let model = await run(agent, .model(ModelOption(id: "haiku", name: "Haiku 5.5")))
        XCTAssertEqual(model, .asks)
        XCTAssertEqual(agent.page, .prompt, "its question is closed, never left open")
    }

    func testAGreySuggestionIsNoDraft() async {
        let agent = Agent()
        agent.words = "run the tests"
        agent.grey = true
        let suggestion = await ModelSwitch.onlySuggests(.claudeCode, seams: agent.seams)
        XCTAssertTrue(suggestion)
        agent.words = "my draft"
        agent.grey = false
        let draft = await ModelSwitch.onlySuggests(.claudeCode, seams: agent.seams)
        XCTAssertFalse(draft)
        XCTAssertEqual(agent.words, "my draft", "left as it was")
        agent.page = .confirm
        agent.keys = []
        let dialog = await ModelSwitch.onlySuggests(.claudeCode, seams: agent.seams)
        XCTAssertFalse(dialog)
        XCTAssertEqual(agent.keys, [], "no key into a dialog")
    }

    // MARK: The line

    func testScrolling() {
        XCTAssertEqual(ModelDial.step(dx: 0, dy: 1, precise: false), 14)
        XCTAssertEqual(ModelDial.step(dx: 0, dy: -300, precise: true), -14)
        XCTAssertEqual(ModelDial.step(dx: 5, dy: 1, precise: true), 5)
        XCTAssertEqual(ModelDial.settled(1.39, from: 1, sum: 14, last: 4), 2, "one notch is one level")
        XCTAssertEqual(ModelDial.settled(1.02, from: 1, sum: 0.7, last: 4), 1)
        XCTAssertEqual(ModelDial.settled(4.2, from: 4, sum: 14, last: 4), 4)
    }

    func testADialSendsOnceAndGoesBackWhenItFails() {
        let dial = ModelDial(levels: ["low", "medium", "high"], level: "medium")
        var sent: [ModelChange] = []
        var end: (@MainActor (ModelSwitch.Outcome) -> Void)?
        dial.change = { sent.append($0); end = $1 }
        dial.start(); dial.step(1); dial.revert()
        XCTAssertEqual(dial.level, "medium")
        dial.start(); dial.commit()
        XCTAssertEqual(sent, [], "nothing changed, nothing sent")
        dial.start(); dial.step(1); dial.step(1); dial.commit(); dial.commit()
        XCTAssertEqual(sent, [ModelChange(to: .effort("high"))])
        dial.start()
        XCTAssertFalse(dial.open, "one change at a time")
        end?(.failed)
        XCTAssertEqual(dial.level, "medium")
        dial.pick(ModelOption(id: "haiku", name: "Haiku 5.5"))
        end?(.asks)
        XCTAssertNil(dial.panel, "the window keeps the question (`WorkspaceUI.modelAsks`) and hands it to the tab's dial")
        dial.ask(sent.last!)
        XCTAssertTrue(dial.isAsking)
        dial.confirm()
        XCTAssertEqual(sent.last?.confirmed, true)
    }

    func testLevelsComeFromTheAgentsOwnLists() {
        XCTAssertEqual(Effort.levels(["low", "ultra", "persistent", "medium"]), ["low", "medium", "ultra"])
        XCTAssertEqual(Effort.id("Extra high"), "xhigh")
        XCTAssertNil(Effort.id("Persistent"))
    }

    /// The word and its line, drawn for a look: `CORAL_DIAL_SHOTS=folder`.
    func testDraws() throws {
        for (at, open) in [(0.0, 0.0), (1, 0), (1, 1), (2.5, 1), (4, 1), (4, 0)] {
            let view = EffortWord(at: at, open: open, names: ["Low", "Medium", "High", "Extra high", "Max"], still: false)
            let renderer = ImageRenderer(content: view)
            let size = try XCTUnwrap(renderer.nsImage?.size)
            XCTAssertEqual(size.width, open == 1 ? EffortWord.line : size.width)
            XCTAssertGreaterThan(size.width, 15)
        }
    }
}
