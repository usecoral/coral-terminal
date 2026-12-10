import Foundation
import XCTest
@testable import CoralKit

final class EnvelopeTests: XCTestCase {
    static let allMessages: [Message] = [
        .snapshot(Samples.snapshot),
        .itemAdded(Samples.item(.questions(Samples.questions))),
        .itemResolved(ItemResolved(itemID: UUID(), sessionID: "s1", how: "phone")),
        .briefUpdated(BriefUpdate(sessionID: "s1", brief: Samples.brief)),
        .answer(Answer(itemID: UUID(), choice: .allowAlways)),
        .answerResult(AnswerResult(itemID: UUID(), outcome: .applied)),
        .answerDelivered(AnswerDelivered(itemID: UUID(), delivered: true)),
        .ask(Ask(id: UUID(), text: "status?", askedAt: t0)),
        .askAnswer(AskAnswer(askID: UUID(), text: "fine", links: [.openBrief(sessionID: "s1")])),
        .message(AgentMessage(id: UUID(), sessionID: "s1", text: "keep going", sentAt: t0)),
        .messageResult(MessageResult(messageID: UUID(), outcome: .queued(detail: "Arrives after its current step"))),
        .image(PhoneImage(id: UUID(), data: Data([0xFF, 0xD8, 0xFF]), fileExtension: "jpg")),
        .messageUndo(MessageUndo(messageID: UUID(), sessionID: "s1")),
        .agentUpdated(Samples.agent),
        .chats(ChatHistory(threads: [ChatThread(sessionID: "s1", entries: [ChatEntry(id: UUID(), text: "hi", sentAt: t0, outcome: .delivered(detail: "ok"))])])),
        .startAgent(StartAgent(id: UUID(), folder: "/a", kind: .codex, text: "go", sentAt: t0)),
        .startResult(StartResult(requestID: UUID(), outcome: .started(sessionID: "s2", detail: "Running"))),
        .handoffRequest(HandoffRequest(id: UUID(), sessionID: "s1")),
        .handoffAction(HandoffAction(id: UUID(), handoffID: UUID(), action: .start(kind: .codex, note: "## Done\nIt"))),
        .handoffResult(HandoffResult(id: UUID(), outcome: .started(app: "iTerm"))),
        .computerMessage(ComputerMessage(id: UUID(), chatID: UUID(), text: "open Simulator", sentAt: t0)),
        .computerControl(ComputerControl(chatID: UUID(), action: .approve, approvalID: UUID())),
        .computerChat(ComputerChatUpdate(chatID: UUID(), state: .waiting, entries: [
            ComputerEntry(kind: .approval, at: t0, text: "Allow Simulator?",
                          approval: ComputerApproval(appName: "Simulator", bundleID: "com.apple.iphonesimulator", reason: "Tap Send"),
                          screenshot: Data([0xFF, 0xD8, 0xFF]))], allowedApps: ["Calculator"], updatedAt: t0)),
        .pairingRequest(PairingRequest(signingKey: Data([4, 1]), agreementKey: Data([4, 2]), deviceName: "iPhone", proof: Data([7]))),
        .pairingConfirm(PairingConfirm(linkID: "l", macName: "Studio")),
        .revoke(Revoke(deviceID: "abc")),
        .computerNotice(ComputerNotice(chatID: UUID(), title: "Your Mac", body: "Allow Calculator?", needsYou: true)),
        .notice(PushNotice(item: Samples.item(.questions(Samples.questions)), title: "Stripe checkout",
                           subtitle: "Claude Code · shop/web")),
        .paused(RelayPaused(reason: "plan")),
        .addServer(AddServer(linkID: UUID(), name: "dev-box", deviceID: "srv", signingKey: Data([4, 1]),
                             agreementKey: Data([4, 2]), macName: "Studio")),
        .addServerResult(AddServerResult(linkID: UUID(), accepted: true)),
        .removeServer(RemoveServer(linkID: UUID())),
        .doneNotice(DoneNotice(sessionID: "s1", finishedAt: t0, title: "Fix the login bug", subtitle: "Claude Code · coral",
                               body: "Fixed the token refresh")),
        .watchAnswer(WatchAnswer(agentID: "s1", choice: .sendBack, startedAt: t0)),
    ]

    func envelope(_ message: Message) -> Envelope {
        Envelope(v: 1, id: UUID(), deviceID: "dev", sentAt: t0, nonce: Data(repeating: 7, count: 16), message: message)
    }

    func testEveryMessageRoundTrips() throws {
        for message in Self.allMessages {
            let env = envelope(message)
            try roundTrip(env)
            let text = try json(env)
            XCTAssertTrue(text.contains(#""type":"\#(message.type)""#), text)
        }
        XCTAssertEqual(Set(Self.allMessages.map(\.type)).count, 34)
    }

    func testAgentMessageTypeStrings() {
        XCTAssertEqual(Message.message(AgentMessage(sessionID: "s", text: "t", sentAt: t0)).type, "message")
        XCTAssertEqual(Message.messageResult(MessageResult(messageID: UUID(), outcome: .delivered(detail: ""))).type, "messageResult")
        XCTAssertEqual(Message.image(PhoneImage(id: UUID(), data: Data(), fileExtension: "png")).type, "image")
        XCTAssertEqual(Message.agentUpdated(Samples.agent).type, "agentUpdated")
        XCTAssertEqual(Message.chats(ChatHistory(threads: [])).type, "chats")
    }

    func testAnswerDeliveredRoundTripsAndToleratesMissingFlag() throws {
        let id = UUID()
        let env = envelope(.answerDelivered(AnswerDelivered(itemID: id, delivered: false)))
        try roundTrip(env)
        XCTAssertEqual(env.message.type, "answerDelivered")
        let u = UUID().uuidString
        let bare = #"{"v":1,"type":"answerDelivered","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","payload":{"itemID":"\#(id.uuidString)"}}"#
        XCTAssertEqual(try decode(Envelope.self, bare).message, .answerDelivered(AnswerDelivered(itemID: id, delivered: false)))
    }

    func testPausedRoundTripsAndToleratesMissingReason() throws {
        let env = envelope(.paused(RelayPaused(reason: "plan")))
        try roundTrip(env)
        XCTAssertEqual(env.message.type, "paused")
        XCTAssertTrue(try json(env).contains(#""payload":{"reason":"plan"}"#))
        let u = UUID().uuidString
        let bare = #"{"v":1,"type":"paused","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","payload":{}}"#
        XCTAssertEqual(try decode(Envelope.self, bare).message, .paused(RelayPaused(reason: "")))
    }

    func testDoneNoticeRoundTripsAndToleratesMissingTexts() throws {
        let env = envelope(.doneNotice(DoneNotice(sessionID: "s1", finishedAt: t0, title: "Task", subtitle: "Codex · web",
                                                  body: "Done")))
        try roundTrip(env)
        XCTAssertEqual(env.message.type, "doneNotice")
        let u = UUID().uuidString
        let bare = #"{"v":1,"type":"doneNotice","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","#
            + #""payload":{"sessionID":"s9","finishedAt":1700000000000}}"#
        guard case .doneNotice(let notice) = try decode(Envelope.self, bare).message else { return XCTFail("not a done notice") }
        XCTAssertEqual(notice, DoneNotice(sessionID: "s9", finishedAt: t0, title: "", subtitle: "", body: "Finished"))
        XCTAssertEqual(DoneNotice(sessionID: "s", finishedAt: t0, title: String(repeating: "a", count: 300), subtitle: "",
                                  body: "").title.count, DoneNotice.textLimit)
    }

    func testHeldActionRoundTripsAndToleratesUnknownKinds() throws {
        let id = UUID()
        let env = envelope(.heldAction(HeldAction(kind: .start, id: id)))
        try roundTrip(env)
        XCTAssertEqual(env.message.type, "heldAction")
        let u = UUID().uuidString
        let bare = #"{"v":1,"type":"heldAction","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","#
            + #""payload":{"kind":"teleport","id":"\#(id.uuidString)"}}"#
        XCTAssertEqual(try decode(Envelope.self, bare).message, .heldAction(HeldAction(kind: .unknown, id: id)))
    }

    func testDoneNoticeTrimsToTheByteBudget() throws {
        let hebrew = String(repeating: "סיימתי לתקן את באג ההתחברות ", count: 20)
        let emoji = String(repeating: "👨‍👩‍👧‍👦🏳️‍🌈", count: 100)
        let full = DoneNotice(sessionID: "s1", finishedAt: t0, title: emoji, subtitle: hebrew, body: hebrew + emoji)
        XCTAssertGreaterThan(try Wire.encoder().encode(full).count, 1500)

        let trimmed = try XCTUnwrap(full.trimmed(toFit: 1500))
        XCTAssertLessThanOrEqual(try Wire.encoder().encode(trimmed).count, 1500)
        XCTAssertEqual(trimmed.sessionID, "s1")
        XCTAssertEqual(trimmed.finishedAt, t0)
        // Whole characters only: each cut text is a prefix of the original, then "…".
        for (cut, whole) in [(trimmed.title, full.title), (trimmed.subtitle, full.subtitle), (trimmed.body, full.body)]
            where cut != whole && !cut.isEmpty {
            XCTAssertTrue(cut.hasSuffix("…"))
            XCTAssertTrue(whole.hasPrefix(String(cut.dropLast())), "split a character: \(cut)")
        }
        // The body goes first: a budget the title and subtitle fit leaves them whole.
        let small = DoneNotice(sessionID: "s1", finishedAt: t0, title: "Fix the login", subtitle: "Claude Code · coral",
                               body: emoji)
        let fitted = try XCTUnwrap(small.trimmed(toFit: 300))
        XCTAssertLessThanOrEqual(try Wire.encoder().encode(fitted).count, 300)
        XCTAssertEqual(fitted.title, "Fix the login")
        XCTAssertEqual(fitted.subtitle, "Claude Code · coral")
        XCTAssertTrue(fitted.body.hasSuffix("…"))
        XCTAssertEqual(small.trimmed(toFit: 10_000), small)
        XCTAssertNil(small.trimmed(toFit: 20))
    }

    func testJSONKeys() throws {
        let object = try JSONSerialization.jsonObject(with: Wire.encoder().encode(envelope(.revoke(Revoke(deviceID: "x"))))) as? [String: Any]
        XCTAssertEqual(Set(object?.keys ?? [:].keys), ["v", "type", "id", "deviceID", "sentAt", "nonce", "payload"])
        XCTAssertEqual(object?["sentAt"] as? Int, 1_700_000_000_000)
        XCTAssertEqual(object?["nonce"] as? String, Data(repeating: 7, count: 16).base64EncodedString())
    }

    func testUnknownTypeDecodesWithoutThrowing() throws {
        let u = UUID().uuidString
        let json = #"{"v":1,"type":"liveActivity","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","#
            + #""payload":{"anything":[1,{"x":null}]}}"#
        let env = try decode(Envelope.self, json)
        XCTAssertEqual(env.message, .unknown(type: "liveActivity"))
        XCTAssertEqual(env.message.type, "liveActivity")
        let noPayload = #"{"v":1,"type":"liveActivity","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA=="}"#
        XCTAssertEqual(try decode(Envelope.self, noPayload).message, .unknown(type: "liveActivity"))
    }

    func testReportTypeIsUnknown() throws {
        let u = UUID().uuidString
        let json = #"{"v":1,"type":"report","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","payload":{"run":{}}}"#
        XCTAssertEqual(try decode(Envelope.self, json).message, .unknown(type: "report"))
    }

    func testUnknownEncodesEmptyPayload() throws {
        let text = try json(envelope(.unknown(type: "future")))
        XCTAssertTrue(text.contains(#""payload":{}"#), text)
        XCTAssertTrue(text.contains(#""type":"future""#), text)
        try roundTrip(envelope(.unknown(type: "future")))
    }

    func testMissingRequiredKeysThrow() throws {
        let full = try JSONSerialization.jsonObject(with: Wire.encoder().encode(envelope(.revoke(Revoke(deviceID: "x"))))) as! [String: Any]
        for key in ["v", "type", "id", "deviceID", "sentAt", "nonce", "payload"] {
            var partial = full
            partial[key] = nil
            let data = try JSONSerialization.data(withJSONObject: partial)
            XCTAssertThrowsError(try Wire.decoder().decode(Envelope.self, from: data), "missing \(key)")
        }
    }

    func testConvenienceInit() {
        let a = Envelope(deviceID: "d", message: .revoke(Revoke(deviceID: "x")))
        let b = Envelope(deviceID: "d", message: .revoke(Revoke(deviceID: "x")))
        XCTAssertEqual(a.v, Envelope.currentVersion)
        XCTAssertEqual(a.nonce.count, 16)
        XCTAssertNotEqual(a.nonce, b.nonce)
        XCTAssertNotEqual(a.id, b.id)
    }
}

// MARK: Watchdog (M7 §1)

extension EnvelopeTests {
    var watch: AgentWatchSummary {
        AgentWatchSummary(phase: .finished, asks: [.init(text: "Add the dark icons", status: .done),
                                                   .init(text: "Update the README", status: .open, nudges: 2),
                                                   .init(text: "Bump the version", status: .unsure)],
                          startedAt: t0)
    }

    func testWatchAnswerAndSummaryRoundTrip() throws {
        try roundTrip(watch)
        for choice in [WatchAnswer.Choice.watch, .notNow, .stopWatching, .sendBack] {
            try roundTrip(WatchAnswer(agentID: "s1", choice: choice, startedAt: t0))
        }
        XCTAssertEqual(watch.doneCount, 1)
        XCTAssertEqual(watch.openCount, 1)
        var agent = Samples.agent
        agent.watch = watch
        try roundTrip(agent)
        try roundTrip(envelope(.agentUpdated(agent)))
    }

    func testWatchAnswerEnvelopeRoundTrips() throws {
        let answer = WatchAnswer(agentID: "s1", choice: .watch, startedAt: t0)
        let env = envelope(.watchAnswer(answer))
        try roundTrip(env)
        XCTAssertEqual(env.message.type, "watchAnswer")
        XCTAssertTrue(try json(env).contains(#""choice":"watch""#))
    }

    func testAgentSummaryWithoutWatchDecodesNil() throws {
        let text = try json(Samples.agent)
        XCTAssertFalse(text.contains(#""watch""#))
        XCTAssertNil(try decode(AgentSummary.self, text).watch)
        // A watch this build can't read leaves the agent readable.
        let broken = String(text.dropLast()) + #","watch":{"asks":7}}"#
        XCTAssertNil(try decode(AgentSummary.self, broken).watch)
    }

    func testUnknownWatchValuesDecodeToUnknown() throws {
        let summary = try decode(AgentWatchSummary.self,
                                 #"{"phase":"paused","asks":[{"text":"x","status":"maybe"}],"startedAt":1700000000000}"#)
        XCTAssertEqual(summary.phase, .unknown)
        XCTAssertEqual(summary.asks, [.init(text: "x", status: .unknown, nudges: 0)])
        XCTAssertEqual(summary.startedAt, t0)
        let id = UUID()
        let answer = try decode(WatchAnswer.self,
                                #"{"id":"\#(id.uuidString)","agentID":"s1","choice":"later","startedAt":1700000000000}"#)
        XCTAssertEqual(answer, WatchAnswer(id: id, agentID: "s1", choice: .unknown, startedAt: t0))
        XCTAssertEqual(try decode(HeldAction.self, #"{"kind":"watch","id":"\#(id.uuidString)"}"#).kind, .watch)
        // An older Mac or phone sees an unknown type.
        let u = UUID().uuidString
        let bare = #"{"v":1,"type":"watchAnswer2","id":"\#(u)","deviceID":"d","sentAt":1,"nonce":"AAAAAAAAAAAAAAAAAAAAAA==","payload":{}}"#
        XCTAssertNoThrow(try decode(Envelope.self, bare))
    }

    func testDoneNoticeWithAndWithoutOpenAsks() throws {
        let plain = DoneNotice(sessionID: "s1", finishedAt: t0, title: "Task", subtitle: "Codex · web", body: "Done")
        try roundTrip(plain)
        let text = try json(plain)
        XCTAssertFalse(text.contains("openAsks"))
        XCTAssertFalse(text.contains("watchStartedAt"))
        XCTAssertNil(try decode(DoneNotice.self, text).openAsks)
        let open = DoneNotice(sessionID: "s1", finishedAt: t0, title: "Task", subtitle: "Codex · web",
                              body: "Did 1 of 3 · skipped: Update the README", openAsks: 1, watchStartedAt: t0)
        try roundTrip(open)
        try roundTrip(envelope(.doneNotice(open)))
        XCTAssertTrue(try json(open).contains(#""openAsks":1"#))
        XCTAssertEqual(open.trimmed(toFit: 4000)?.openAsks, 1)
    }
}
