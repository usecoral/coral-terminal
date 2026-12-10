import Foundation
import XCTest
@testable import CoralKit

final class HandoffWireTests: XCTestCase {
    func testTypesRoundTrip() throws {
        try roundTrip(HandoffRequest(sessionID: "s1"))
        for action: HandoffAction.Action in [.start(kind: .claudeCode, note: nil), .start(kind: .codex, note: "edited"),
                                              .cancel, .unsupported(kind: "later")] {
            try roundTrip(HandoffAction(handoffID: UUID(), action: action))
        }
        for outcome: HandoffResult.Outcome in [.accepted(handoffID: UUID()), .started(app: "iTerm"),
                                               .rejected(reason: "This hand off ended."), .unsupported(kind: "x")] {
            try roundTrip(HandoffResult(id: UUID(), outcome: outcome))
        }
        try roundTrip(AgentHandoff(id: UUID(), stage: .ready, note: "## Done\nIt", noteIsFallback: true,
                                   kinds: [.claudeCode, .codex], failure: nil))
        try roundTrip(HandedOffFrom(oldSessionID: "old", note: "## Done\nIt", at: t0))
    }

    func testWireNames() throws {
        XCTAssertEqual(Message.handoffRequest(HandoffRequest(sessionID: "s")).type, "handoff")
        XCTAssertEqual(Message.handoffAction(HandoffAction(handoffID: UUID(), action: .cancel)).type, "handoffAction")
        XCTAssertEqual(Message.handoffResult(HandoffResult(id: UUID(), outcome: .started(app: "x"))).type, "handoffResult")
        let start = try json(HandoffAction.Action.start(kind: .codex, note: nil))
        XCTAssertEqual(start, #"{"agent":"codex","kind":"start"}"#)
    }

    /// Edge 6: an older or newer peer's values decode without throwing.
    func testUnknownValuesDecode() throws {
        let id = UUID(), h = UUID()
        let action = try decode(HandoffAction.self,
                                #"{"id":"\#(id.uuidString)","handoffID":"\#(h.uuidString)","action":{"kind":"pause"}}"#)
        XCTAssertEqual(action.action, .unsupported(kind: "pause"))
        let missing = try decode(HandoffAction.self, #"{"id":"\#(id.uuidString)","handoffID":"\#(h.uuidString)"}"#)
        XCTAssertEqual(missing.action, .unsupported(kind: ""))
        let oddAgent = try decode(HandoffAction.self,
                                  #"{"id":"\#(id.uuidString)","handoffID":"\#(h.uuidString)","action":{"kind":"start","agent":"gemini"}}"#)
        XCTAssertEqual(oddAgent.action, .start(kind: .unknown, note: nil))
        let result = try decode(HandoffResult.self, #"{"id":"\#(id.uuidString)","outcome":{"kind":"queued"}}"#)
        XCTAssertEqual(result.outcome, .unsupported(kind: "queued"))
        let bareAccepted = try decode(HandoffResult.self, #"{"id":"\#(id.uuidString)","outcome":{"kind":"accepted"}}"#)
        XCTAssertEqual(bareAccepted.outcome, .unsupported(kind: "accepted"))
        let stage = try decode(AgentHandoff.self, #"{"id":"\#(h.uuidString)","stage":"reviewing"}"#)
        XCTAssertEqual(stage, AgentHandoff(id: h, stage: .unknown))
    }

    func testUnknownMessageTypeIsIgnored() throws {
        let text = #"{"v":1,"type":"handoffPreview","id":"\#(UUID().uuidString)","deviceID":"d","sentAt":0,"nonce":"AA==","payload":{}}"#
        XCTAssertEqual(try decode(Envelope.self, text).message, .unknown(type: "handoffPreview"))
    }

    /// Edge 6: an agent from an older Mac has neither field, and they're left out when nil.
    func testAgentSummaryWithoutHandoffFields() throws {
        let summary = try decode(AgentSummary.self, #"{"id":"s1"}"#)
        XCTAssertNil(summary.handoff)
        XCTAssertNil(summary.handedOffFrom)
        let text = try json(AgentSummary(id: "s1", startedAt: t0, lastActivityAt: t0))
        XCTAssertFalse(text.contains("handoff"))
        XCTAssertFalse(text.contains("handedOffFrom"))
        var withBoth = AgentSummary(id: "s1", startedAt: t0, lastActivityAt: t0)
        withBoth.handoff = AgentHandoff(id: UUID(), stage: .writing)
        withBoth.handedOffFrom = HandedOffFrom(oldSessionID: "old", note: "n", at: t0)
        try roundTrip(withBoth)
    }

    /// Edge 7.
    func testWireNoteIsCut() {
        let long = String(repeating: "a", count: 5_000)
        XCTAssertEqual(AgentHandoff.wireNote(long).count, AgentHandoff.noteLimit + 1)
        XCTAssertTrue(AgentHandoff.wireNote(long).hasSuffix("…"))
        XCTAssertEqual(AgentHandoff.wireNote("short"), "short")
    }

    func testNoteSections() {
        let note = """
            ## Done
            Middle-out codec, score 4.8
            ## Decisions
            Keep the 5.2 target, skip the GPU path

            ## Open issues
            codec_spec is flaky on big files
            ## Next step
            Tune the dictionary size
            """
        let sections = HandoffNote.sections(note)
        XCTAssertEqual(sections.map(\.title), ["Done", "Decisions", "Open issues", "Next step"])
        XCTAssertEqual(sections[1].text, "Keep the 5.2 target, skip the GPU path")
        XCTAssertEqual(HandoffNote.lineCount(note), 4)
        XCTAssertEqual(HandoffNote.sections("Just text"), [HandoffNote.Section(title: "", text: "Just text")])
        XCTAssertEqual(HandoffNote.sections("## Done\n\n## Next\nGo").map(\.title), ["Next"])
    }
}
