@testable import CoralHistory
import CoralKit
import XCTest

/// The model and effort a session runs on, from fixture lines only: no real transcript is read.
final class SessionModelTests: XCTestCase {
    private func read(_ l: String...) -> SessionModel? {
        SessionModel.read(lines: Transcript.lines(Data(l.joined(separator: "\n").utf8)))
    }

    private func reply(_ model: String, effort: String? = "medium", sidechain: Bool = false) -> String {
        let e = effort.map { #","effort":"\#($0)""# } ?? ""
        return #"{"type":"assistant","isSidechain":\#(sidechain),"message":{"model":"\#(model)","content":[]}\#(e)}"#
    }

    private func answer(_ text: String) -> String {
        #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>\#(text)</local-command-stdout>"}}"#
    }

    func testClaudeNewestReplyWins() {
        XCTAssertEqual(read(reply("claude-opus-5-5"), reply("claude-opus-5-6", effort: "high")),
                       SessionModel(name: "Opus 5.6", effort: "high"))
        XCTAssertEqual(read(reply("claude-opus-5-6"), reply("claude-haiku-5-5", sidechain: true), reply("<synthetic>")),
                       SessionModel(name: "Opus 5.6", effort: "medium"), "a subagent's and a made-up reply don't count")
    }

    func testClaudeSwitchShowsBeforeTheNextReply() {
        XCTAssertEqual(read(reply("claude-opus-5-6"), answer("Set model to `Fable 5.2` for this session only"))?.name, "Fable 5.2")
        XCTAssertEqual(read(reply("claude-opus-5-6"), answer("Set effort level to xhigh (this session only): Deeper")),
                       SessionModel(name: "Opus 5.6", effort: "xhigh"))
        XCTAssertEqual(read(reply("claude-opus-5-6"), answer("Kept model as `Opus 5.5`"), answer("Cancelled")),
                       SessionModel(name: "Opus 5.6", effort: "medium"))
        XCTAssertNil(read(#"{"type":"user","message":{"role":"user","content":"Set model to `X`"}}"#), "a prompt's own words")
    }

    func testOtherAgents() {
        XCTAssertEqual(read(#"{"type":"turn_context","payload":{"model":"gpt-6.3-astra","effort":"medium"}}"#),
                       SessionModel(name: "GPT-6.3-Astra", effort: "medium"))
        XCTAssertEqual(read(#"{"type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-carbon-medium"}"#),
                       SessionModel(name: "Gemini 4 Carbon", effort: "medium"))
        XCTAssertEqual(read(#"{"type":"model_change","provider":"anthropic","modelId":"claude-opus-5-5"}"#,
                            #"{"type":"thinking_level_change","thinkingLevel":"high"}"#),
                       SessionModel(name: "Opus 5.5", effort: "high"))
        XCTAssertEqual(read(#"{"type":"assistant.message","data":{"model":"gpt-6-luna"}}"#,
                            #"{"type":"model.turn_ended","data":{"model":"gpt-4o-mini"}}"#)?.name, "GPT-6-Luna")
    }

    func testPiLevelBeforeItsReply() {
        let level = #"{"type":"thinking_level_change","thinkingLevel":"high"}"#
        let reply = #"{"type":"message","message":{"role":"assistant","model":"claude-opus-5-5","content":[]}}"#
        XCTAssertEqual(read(level, reply, reply), SessionModel(name: "Opus 5.5", effort: "high"))
        XCTAssertEqual(read(level, reply, #"{"type":"thinking_level_change","thinkingLevel":"low"}"#)?.effort, "low")
        XCTAssertEqual(read(level, reply, #"{"type":"model_change","modelId":"claude-fable-5-2"}"#),
                       SessionModel(name: "Fable 5.2", effort: "high"))
    }

    func testNames() {
        XCTAssertEqual(SessionModel.label("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(SessionModel.label("claude-3-5-sonnet-20241022"), "Sonnet 3.5")
        XCTAssertEqual(SessionModel.label("claude-opus-5-6[1m]"), "Opus 5.6")
        XCTAssertEqual(SessionModel.label("mai-code-1.1-flash"), "mai-code-1.1-flash")
        XCTAssertNil(SessionModel.label("two\nlines"))
        XCTAssertNil(SessionModel.label(String(repeating: "x", count: 61)))
        XCTAssertNil(SessionModel.label(""))
    }
}
