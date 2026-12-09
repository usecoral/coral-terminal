import Foundation
import XCTest
@testable import CoralKit

let t0 = Date(timeIntervalSince1970: 1_700_000_000)

func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
    let data = try Wire.encoder().encode(value)
    let back = try Wire.decoder().decode(T.self, from: data)
    XCTAssertEqual(back, value, String(decoding: data, as: UTF8.self), file: file, line: line)
}

func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try Wire.decoder().decode(T.self, from: Data(json.utf8))
}

func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try Wire.encoder().encode(value), as: UTF8.self)
}

enum Samples {
    static let brief = Brief(title: "Checkout", titleLocked: true, autoTitle: "Fix checkout", goal: "Ship it", done: ["a"],
                             now: "b", next: ["c"], youSaid: ["d"], open: ["e?"], images: ["x/y.png"], updatedAt: t0)
    static let alert = StuckAlert(kind: .repeatedError, since: t0, errorText: "boom", repeatCount: 3, costPerMinuteUSD: 0.5,
                                  spentUSD: 2, budgetUSD: 10)
    static let turn = TurnResult(summary: "Done", duration: 61.5, files: [FileChange(path: "a/b.swift", added: 3, removed: 1)],
                                 costUSD: 0.25, finishedAt: t0)
    static let agent = AgentSummary(id: "s1", kind: .codex, task: "Fix tests", folder: "shop/web", state: .needsYou,
                                    startedAt: t0, lastActivityAt: t0.addingTimeInterval(5), waitingSince: t0, brief: brief,
                                    lastTurn: turn, stuck: alert)
    static let permission = QueueItem.Permission(title: "Run npm test", detail: "npm test", alwaysLabel: "Always npm",
                                                 folder: "shop", branch: "main", reason: "to check")
    static let questions = [QueueItem.Question(text: "Which DB?", header: "DB",
                                               options: [.init(label: "Postgres", description: "solid"), .init(label: "SQLite")],
                                               multiSelect: true)]
    static func item(_ content: QueueItem.Content, policy: PhonePolicy = .answer) -> QueueItem {
        QueueItem(id: UUID(), sessionID: "s1", askedAt: t0, toolName: "Bash", content: content, policy: policy)
    }
    static let run = BatonRun(id: UUID(), folder: "shop", goal: "Build checkout", planFile: "PLAN.md", contextLimit: 150_000,
                              branch: "baton/2026-10-10-2300", commits: ["abc123"], startedAt: t0, endedAt: t0.addingTimeInterval(60),
                              phases: [BatonPhase(title: "Plan", state: .done), BatonPhase(title: "Build", state: .active)],
                              currentPhase: 1, spentUSD: 3.5,
                              limits: SafetyLimits(newBranch: true, commitBeforeHandoff: false, spendCapUSD: 20,
                                                   onlyAllowedCommands: true, maxFailures: 3, until: t0),
                              handoffs: 2, sessions: [SessionLink(sessionID: "s1", title: "Plan", startedAt: t0, endedAt: t0,
                                                                     phase: 0, note: "## Done\n- plan")],
                              questionsWaiting: 1)
    static let snapshot = Snapshot(macName: "Studio", agents: [agent], queue: [item(.permission(permission))], baton: run)
}

final class ModelCodingTests: XCTestCase {
    func testRoundTripEveryModelAndCase() throws {
        try roundTrip(Samples.brief)
        try roundTrip(Brief())
        try roundTrip(Samples.turn)
        try roundTrip(TurnResult())
        for kind in StuckAlert.Kind.allCases { try roundTrip(StuckAlert(kind: kind, since: t0)) }
        try roundTrip(Samples.alert)
        for kind in AgentKind.allCases {
            for state in AgentState.allCases {
                var a = Samples.agent
                a.kind = kind
                a.state = state
                try roundTrip(a)
            }
        }
        try roundTrip(AgentSummary(id: "bare", startedAt: t0, lastActivityAt: t0))
        for policy in PhonePolicy.allCases {
            try roundTrip(Samples.item(.permission(Samples.permission), policy: policy))
        }
        try roundTrip(Samples.item(.permission(QueueItem.Permission(title: "t"))))
        try roundTrip(Samples.item(.questions(Samples.questions)))
        try roundTrip(Samples.item(.stuck(Samples.alert)))
        try roundTrip(Samples.item(.unsupported(kind: "future")))
        for choice: Answer.Choice in [.allow, .allowAlways, .deny(message: "no"), .answers(["Which DB?": "Postgres"])] {
            try roundTrip(Answer(itemID: UUID(), choice: choice))
        }
        let outcomes: [AnswerResult.Outcome] = [.applied, .answeredElsewhere(where: "mac"), .expired, .needsMac(reason: "r"),
                                                .rejected(reason: "r"), .unsupported(kind: "future")]
        for outcome in outcomes { try roundTrip(AnswerResult(itemID: UUID(), outcome: outcome)) }
        try roundTrip(AnswerDelivered(itemID: UUID(), delivered: true))
        try roundTrip(AnswerDelivered(itemID: UUID(), delivered: false))
        for state in BatonPhase.State.allCases { try roundTrip(BatonPhase(title: "p", state: state)) }
        try roundTrip(Samples.run)
        var ended = Samples.run
        ended.stopReason = "Spend cap reached"
        try roundTrip(ended)
        try roundTrip(Ask(id: UUID(), text: "What's left?", askedAt: t0))
        try roundTrip(Ask(id: UUID(), text: "Why so slow?", askedAt: t0, sessionID: "s1"))
        try roundTrip(AskAnswer(askID: UUID(), text: "Two tests", source: AskSource(label: "From the Brief", sessionID: "s1", updatedAt: t0),
                                links: [.answerItem(itemID: UUID()), .openBrief(sessionID: "s1"), .unsupported(kind: "future")]))
        try roundTrip(AskAnswer(askID: UUID(), text: "One waits", items: [
            AskItem(kind: .waiting, sessionID: "s1", itemID: UUID(), title: "Stripe checkout", note: "Wants to migrate"),
            AskItem(kind: .agent, sessionID: "s2", title: "Docs", note: "Working"),
            AskItem(kind: .past, sessionID: "s3", title: "Pricing", note: "Shipped", at: t0),
        ], followUps: ["What did it change?"]))
        try roundTrip(Samples.snapshot)
        try roundTrip(AgentSummary(id: "yolo", startedAt: t0, lastActivityAt: t0, runsWithoutAsking: true))
        try roundTrip(AgentSummary(id: "remote", folder: "shop/web", startedAt: t0, lastActivityAt: t0, server: "dev-box",
                                   serverOffline: "Can't reach dev-box · Retrying…"))
        try roundTrip(AgentMessage(id: UUID(), sessionID: "s1", text: "go", sentAt: t0, allowWithoutAsking: true))
        try roundTrip(AgentMessage(id: UUID(), sessionID: "s1", text: "", sentAt: t0,
                                   images: [MessageImage(id: UUID(), blobID: UUID()), MessageImage(id: UUID(), blobID: UUID())]))
        try roundTrip(PhoneImage(id: UUID(), data: Data([0x89, 0x50, 0x4E, 0x47]), fileExtension: "png"))
        try roundTrip(ChatEntry(id: UUID(), text: "", sentAt: t0, outcome: nil, imageCount: 2))
        try roundTrip(ChatEntry(id: UUID(), text: "go", sentAt: t0, outcome: .undone))
        try roundTrip(MessageResult(messageID: UUID(), outcome: .undone))
        try roundTrip(MessageUndo(messageID: UUID(), sessionID: "s1"))
        try roundTrip(Answer(itemID: UUID(), choice: .answers(["Q": ""]), images: [MessageImage(id: UUID(), blobID: UUID())]))
        try roundTrip(StartAgent(folder: "/x", kind: .claudeCode, text: "", sentAt: t0,
                                 images: [MessageImage(id: UUID(), blobID: UUID())]))
        try roundTrip(ChatEntry(id: UUID(), text: "hi", sentAt: t0, outcome: .queued(detail: "later")))
        try roundTrip(ChatEntry(id: UUID(), text: "hi", sentAt: t0))
        try roundTrip(ChatThread(sessionID: "s1", entries: [ChatEntry(id: UUID(), text: "a", sentAt: t0)]))
        try roundTrip(ChatHistory(threads: [ChatThread(sessionID: "s1", entries: [])]))
        XCTAssertFalse(try json(ChatEntry(id: UUID(), text: "hi", sentAt: t0)).contains("outcome"))
        try roundTrip(AgentMessage(id: UUID(), sessionID: "s1", text: "Use Postgres", sentAt: t0))
        for outcome: MessageResult.Outcome in [.delivered(detail: "Sent to its Claude Code session"),
                                               .queued(detail: "Arrives after its current step"),
                                               .rejected(reason: "This agent ended.")] {
            try roundTrip(MessageResult(messageID: UUID(), outcome: outcome))
        }
        try roundTrip(ItemResolved(itemID: UUID(), sessionID: "s1", how: "terminal"))
        try roundTrip(BriefUpdate(sessionID: "s1", brief: Samples.brief))
        try roundTrip(PairingRequest(signingKey: Data([1, 2]), agreementKey: Data([3]), deviceName: "iPhone", proof: Data([9])))
        try roundTrip(PairingConfirm(linkID: "l", macName: "Studio"))
        try roundTrip(Revoke(deviceID: "abc"))
    }

    func testMinimalPayloadsDecodeWithDefaults() throws {
        let id = UUID()
        let u = id.uuidString
        let agent = try decode(AgentSummary.self, #"{"id":"s1"}"#)
        XCTAssertEqual(agent, AgentSummary(id: "s1", kind: .unknown, task: "", folder: "", state: .idle,
                                           startedAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)))
        let item = try decode(QueueItem.self, #"{"id":"\#(u)","sessionID":"s"}"#)
        XCTAssertEqual(item.content, .unsupported(kind: ""))
        XCTAssertEqual(item.policy, .macOnly)
        XCTAssertEqual(item.toolName, "")
        XCTAssertEqual(try decode(QueueItem.Content.self, #"{"kind":"permission"}"#), .permission(.init(title: "")))
        XCTAssertEqual(try decode(QueueItem.Content.self, #"{"kind":"questions"}"#), .questions([]))
        XCTAssertEqual(try decode(QueueItem.Question.self, "{}"), QueueItem.Question(text: ""))
        XCTAssertEqual(try decode(QueueItem.Option.self, "{}"), QueueItem.Option(label: ""))
        XCTAssertEqual(try decode(Answer.self, #"{"itemID":"\#(u)","choice":{"kind":"deny"}}"#),
                       Answer(itemID: id, choice: .deny(message: "")))
        XCTAssertEqual(try decode(Answer.self, #"{"itemID":"\#(u)","choice":{"kind":"answers"}}"#).choice, .answers([:]))
        XCTAssertEqual(try decode(AnswerResult.self, #"{"itemID":"\#(u)"}"#).outcome, .unsupported(kind: ""))
        XCTAssertEqual(try decode(AnswerResult.self, #"{"itemID":"\#(u)","outcome":{"kind":"needsMac"}}"#).outcome, .needsMac(reason: ""))
        XCTAssertEqual(try decode(AnswerDelivered.self, #"{"itemID":"\#(u)"}"#), AnswerDelivered(itemID: id, delivered: false))
        XCTAssertEqual(try decode(StuckAlert.self, "{}"), StuckAlert(kind: .unknown, since: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(try decode(TurnResult.self, "{}"), TurnResult())
        XCTAssertEqual(try decode(FileChange.self, "{}"), FileChange(path: ""))
        XCTAssertEqual(try decode(BatonPhase.self, "{}"), BatonPhase(title: "", state: .pending))
        XCTAssertEqual(try decode(SafetyLimits.self, "{}"), SafetyLimits())
        XCTAssertEqual(try decode(SessionLink.self, #"{"sessionID":"s"}"#).title, "")
        let run = try decode(BatonRun.self, #"{"id":"\#(u)"}"#)
        XCTAssertNil(run.stopReason)
        XCTAssertEqual(run, BatonRun(id: id, startedAt: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(try decode(Ask.self, #"{"id":"\#(u)"}"#).text, "")
        XCTAssertEqual(try decode(AskAnswer.self, #"{"askID":"\#(u)"}"#), AskAnswer(askID: id, text: ""))
        XCTAssertEqual(try decode(AskSource.self, "{}"), AskSource(label: ""))
        XCTAssertEqual(try decode(AskItem.self, #"{"kind":"chart"}"#), AskItem(kind: .unknown, title: ""))
        let message = try decode(AgentMessage.self, #"{"id":"\#(u)","sessionID":"s1"}"#)
        XCTAssertEqual(message, AgentMessage(id: id, sessionID: "s1", text: "", sentAt: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(try decode(MessageResult.self, #"{"messageID":"\#(u)"}"#).outcome, .unsupported(kind: ""))
        XCTAssertFalse(try decode(AgentSummary.self, #"{"id":"s1"}"#).runsWithoutAsking)
        XCTAssertFalse(message.allowWithoutAsking)
        XCTAssertEqual(try decode(ChatEntry.self, #"{"id":"\#(u)"}"#),
                       ChatEntry(id: id, text: "", sentAt: Date(timeIntervalSince1970: 0), outcome: nil))
        XCTAssertEqual(try decode(ChatThread.self, #"{"sessionID":"s1"}"#), ChatThread(sessionID: "s1", entries: []))
        XCTAssertEqual(try decode(ChatHistory.self, "{}"), ChatHistory(threads: []))
        XCTAssertEqual(try decode(Snapshot.self, "{}"), Snapshot(macName: ""))
        XCTAssertEqual(try decode(ItemResolved.self, #"{"itemID":"\#(u)","sessionID":"s"}"#).how, "")
        XCTAssertEqual(try decode(BriefUpdate.self, #"{"sessionID":"s"}"#).brief, Brief())
        XCTAssertEqual(try decode(PairingConfirm.self, #"{"linkID":"l"}"#).macName, "")
        XCTAssertEqual(try decode(PairingRequest.self, #"{"signingKey":"AQ==","agreementKey":"Ag=="}"#).proof, Data())
    }

    func testTurnFailure() throws {
        // An older Mac sends no `failure`: the turn decodes as before.
        let old = try decode(TurnResult.self, #"{"summary":"Done","files":[],"costUSD":0.25}"#)
        XCTAssertEqual(old, TurnResult(summary: "Done", costUSD: 0.25))
        XCTAssertNil(old.failure)
        XCTAssertFalse(try json(Samples.turn).contains("failure"))
        let failed = TurnResult(finishedAt: t0, failure: "Model exo-free has been deprecated.")
        try roundTrip(failed)
        XCTAssertEqual(try decode(TurnResult.self, try json(failed)).failure, "Model exo-free has been deprecated.")
    }

    func testMissingIdentityFieldsThrow() {
        XCTAssertThrowsError(try decode(AgentSummary.self, "{}"))
        XCTAssertThrowsError(try decode(QueueItem.self, #"{"sessionID":"s"}"#))
        XCTAssertThrowsError(try decode(QueueItem.self, #"{"id":"\#(UUID().uuidString)"}"#))
        XCTAssertThrowsError(try decode(Answer.self, #"{"choice":{"kind":"allow"}}"#))
        XCTAssertThrowsError(try decode(BatonRun.self, "{}"))
        XCTAssertThrowsError(try decode(Ask.self, "{}"))
        XCTAssertThrowsError(try decode(AgentMessage.self, #"{"id":"\#(UUID().uuidString)"}"#))
        XCTAssertThrowsError(try decode(AgentMessage.self, #"{"sessionID":"s1"}"#))
        XCTAssertThrowsError(try decode(MessageResult.self, "{}"))
        XCTAssertThrowsError(try decode(ChatEntry.self, "{}"))
        XCTAssertThrowsError(try decode(ChatThread.self, "{}"))
        XCTAssertThrowsError(try decode(AskAnswer.self, "{}"))
        XCTAssertThrowsError(try decode(Revoke.self, "{}"))
        XCTAssertThrowsError(try decode(QueueItem.Content.self, "{}"))
    }

    func testUnknownKeysIgnored() throws {
        let json = #"{"id":"s1","kind":"claudeCode","future":{"deep":[1,2]},"brief":{"goal":"g","newField":true},"#
            + #""lastTurn":{"files":[{"path":"p","color":"red"}],"x":1},"startedAt":0,"lastActivityAt":0}"#
        let agent = try decode(AgentSummary.self, json)
        XCTAssertEqual(agent.brief?.goal, "g")
        XCTAssertEqual(agent.lastTurn?.files, [FileChange(path: "p")])
        let item = try decode(QueueItem.self, #"{"id":"\#(UUID().uuidString)","sessionID":"s","extra":1,"#
            + #""content":{"kind":"permission","title":"t","newThing":"x"}}"#)
        XCTAssertEqual(item.content, .permission(.init(title: "t")))
    }

    func testUnknownKindDecodesToUnsupported() throws {
        XCTAssertEqual(try decode(QueueItem.Content.self, #"{"kind":"diffReview","files":[]}"#), .unsupported(kind: "diffReview"))
        XCTAssertEqual(try decode(AnswerResult.Outcome.self, #"{"kind":"queued"}"#), .unsupported(kind: "queued"))
        XCTAssertEqual(try decode(MessageResult.Outcome.self, #"{"kind":"later"}"#), .unsupported(kind: "later"))
        XCTAssertEqual(try decode(AskLink.self, #"{"kind":"openDiff","path":"x"}"#), .unsupported(kind: "openDiff"))
    }

    func testMessageOutcomeKeys() throws {
        func keys(_ outcome: MessageResult.Outcome) throws -> [String: String] {
            let data = try Wire.encoder().encode(outcome)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        }
        XCTAssertEqual(try keys(.delivered(detail: "d")), ["kind": "delivered", "detail": "d"])
        XCTAssertEqual(try keys(.queued(detail: "q")), ["kind": "queued", "detail": "q"])
        XCTAssertEqual(try keys(.rejected(reason: "r")), ["kind": "rejected", "reason": "r"])
    }

    func testUnknownChoiceKindThrows() {
        XCTAssertThrowsError(try decode(Answer.Choice.self, #"{"kind":"maybe"}"#))
    }

    func testUnknownRawValuesFallBack() throws {
        XCTAssertEqual(try decode(PhonePolicy.self, #""touchID""#), .macOnly)
        XCTAssertEqual(try decode(AgentKind.self, #""gemini""#), .unknown)
        XCTAssertEqual(try decode(AgentState.self, #""sleeping""#), .idle)
        XCTAssertEqual(try decode(StuckAlert.Kind.self, #""loop""#), .unknown)
        XCTAssertEqual(try decode(BatonPhase.State.self, #""paused""#), .pending)
        XCTAssertEqual(AgentKind.unknown.displayName, "Agent")
        XCTAssertEqual(AgentKind.claudeCode.displayName, "Claude Code")
        XCTAssertEqual(AgentKind.codex.displayName, "Codex")
        XCTAssertEqual(AgentKind.copilot.displayName, "Copilot")
        XCTAssertEqual(try decode(AgentKind.self, #""copilot""#), .copilot)
        XCTAssertEqual(AgentKind.openCode.displayName, "OpenCode")
        XCTAssertEqual(try decode(AgentKind.self, #""grok""#), .grok)
        XCTAssertEqual(AgentKind.grok.displayName, "Grok")
        XCTAssertEqual(try decode(AgentKind.self, #""antigravity""#), .antigravity)
        XCTAssertEqual(AgentKind.antigravity.displayName, "Antigravity")
    }

    func testDatesAreIntegerMilliseconds() throws {
        let ask = Ask(id: UUID(), text: "x", askedAt: Date(timeIntervalSince1970: 1_700_000_000.123))
        let text = try json(ask)
        XCTAssertTrue(text.contains(#""askedAt":1700000000123"#), text)
        XCTAssertFalse(text.contains("1700000000123."), text)
        let u = UUID().uuidString
        let fromInt = try decode(Ask.self, #"{"id":"\#(u)","askedAt":1700000000123}"#)
        let fromFloat = try decode(Ask.self, #"{"id":"\#(u)","askedAt":1700000000123.0}"#)
        XCTAssertEqual(fromInt.askedAt, ask.askedAt)
        XCTAssertEqual(fromFloat.askedAt, ask.askedAt)
        XCTAssertEqual(try decode(Ask.self, #"{"id":"\#(u)","askedAt":1500.5}"#).askedAt, Date(timeIntervalSince1970: 1.5005))
    }

    func testBriefDecodesEmptyObject() throws {
        let brief = try decode(Brief.self, "{}")
        XCTAssertEqual(brief, Brief())
        XCTAssertTrue(brief.isEmpty)
        XCTAssertFalse(Samples.brief.isEmpty)
        XCTAssertTrue(Brief(title: "only a title", images: ["a.png"]).isEmpty)
    }

    func testReportSettingsRoundTripAndDonePushDefault() throws {
        try roundTrip(ReportSettings(morningPush: true, hour: 8, minute: 30, timeZone: "Asia/Jerusalem", donePush: false))
        try roundTrip(ReportSettings(morningPush: false, hour: 7, minute: 0, timeZone: "UTC"))
        XCTAssertTrue(try json(ReportSettings(morningPush: true, hour: 8, minute: 0, timeZone: "UTC", donePush: false))
            .contains(#""donePush":false"#))
        let old = try decode(ReportSettings.self, #"{"morningPush":true,"hour":9,"minute":15,"timeZone":"UTC"}"#)
        XCTAssertTrue(old.donePush)
        XCTAssertEqual(old.hour, 9)
    }

    func testTaggedEnumShape() throws {
        let perm = try json(QueueItem.Content.permission(.init(title: "t", alwaysLabel: "a")))
        XCTAssertEqual(perm, #"{"alwaysLabel":"a","kind":"permission","title":"t"}"#)
        XCTAssertEqual(try json(QueueItem.Content.stuck(StuckAlert(kind: .spendRate, since: t0))),
                       #"{"alert":{"kind":"spendRate","since":1700000000000},"kind":"stuck"}"#)
        XCTAssertEqual(try json(Answer.Choice.deny(message: "no")), #"{"kind":"deny","message":"no"}"#)
        XCTAssertEqual(try json(Answer.Choice.answers(["q": "a"])), #"{"answers":{"q":"a"},"kind":"answers"}"#)
        XCTAssertEqual(try json(AnswerResult.Outcome.answeredElsewhere(where: "mac")), #"{"kind":"answeredElsewhere","where":"mac"}"#)
        XCTAssertEqual(try json(AskLink.openBrief(sessionID: "s/1")), #"{"kind":"openBrief","sessionID":"s/1"}"#)
        XCTAssertEqual(try json(Revoke(deviceID: "d")), #"{"deviceID":"d"}"#)
        XCTAssertEqual(try json(PairingConfirm(linkID: "a", macName: "b")), #"{"linkID":"a","macName":"b"}"#)
        XCTAssertTrue(try json(PairingRequest(signingKey: Data([0xfb, 0xff]), agreementKey: Data(), deviceName: "", proof: Data()))
            .contains(#""signingKey":"+/8=""#))
    }
}

extension ModelCodingTests {
    func testQueueItemContextRoundTrip() throws {
        let question = QueueItem.Question(text: "Which provider?", header: nil,
                                          options: [QueueItem.Option(label: "Stripe", description: nil)], multiSelect: false)
        let item = QueueItem(id: UUID(), sessionID: "s1", askedAt: t0, toolName: "AskUserQuestion",
                             content: .questions([question]), context: "**What I found**\n- a stub checkout")
        try roundTrip(item)
        XCTAssertTrue(try json(item).contains(#""context":"**What I found**\n- a stub checkout""#))
    }

    func testQueueItemWithoutContextDecodes() throws {
        let old = try decode(QueueItem.self, """
            {"id":"6F1C3B7A-2D4E-4B8F-9A0C-1E2F3A4B5C6D","sessionID":"s1","askedAt":1700000000000,
             "toolName":"AskUserQuestion","policy":"macOnly",
             "content":{"kind":"questions","questions":[{"text":"Ship it?","options":[{"label":"Yes"}],"multiSelect":false}]}}
            """)
        XCTAssertNil(old.context)
        XCTAssertEqual(old.sessionID, "s1")
    }
}

extension ModelCodingTests {
    func testAgentSummaryServerFields() throws {
        let old = try decode(AgentSummary.self, #"{"id":"s1","folder":"shop/web","state":"working"}"#)
        XCTAssertNil(old.server)
        XCTAssertNil(old.serverOffline)
        let new = try decode(AgentSummary.self, #"""
            {"id":"s1","folder":"shop/web","server":"dev-box","serverOffline":"Can't reach dev-box · Retrying…"}
            """#)
        XCTAssertEqual(new.server, "dev-box")
        XCTAssertEqual(new.serverOffline, "Can't reach dev-box · Retrying…")
        XCTAssertEqual(new.folder, "shop/web")
        // A local session writes neither key, so an old phone sees the same payload as before.
        let local = try json(AgentSummary(id: "s1", startedAt: t0, lastActivityAt: t0))
        XCTAssertFalse(local.contains("server"))
        XCTAssertTrue(try json(AgentSummary(id: "s1", startedAt: t0, lastActivityAt: t0, server: "dev-box"))
            .contains(#""server":"dev-box""#))
    }

    func testUsageFieldsRoundTripAndOldJSON() throws {
        try roundTrip(TurnResult(costUSD: 1, tokens: 410_000, billing: .plan))
        try roundTrip(ConversationEntry(id: "e", kind: .turnEnd, costUSD: 1, tokens: 9, billing: .extraUsage))
        try roundTrip(AwayTurn(sessionID: "s", title: "t", kind: .claudeCode, folder: "/", finishedAt: t0, tokens: 3,
                               billing: .apiKey))
        try roundTrip(AwayReport(since: t0, until: t0, usage: [AwayUsage(kind: .codex, percentLeft: 40, usedPercent: 5)],
                                 spentBilling: .apiKey))
        try roundTrip(BatonRun(startedAt: t0, billing: .plan, weekLeftPercent: 61, weekUsedPercent: 22))
        try roundTrip(SafetyLimits(keepWeekPercent: 35))

        let turn = try decode(TurnResult.self, #"{"summary":"x"}"#)
        XCTAssertNil(turn.tokens)
        XCTAssertNil(turn.billing)
        let entry = try decode(ConversationEntry.self, #"{"id":"e","kind":"turnEnd"}"#)
        XCTAssertNil(entry.tokens)
        XCTAssertNil(entry.billing)
        let away = try decode(AwayTurn.self, #"{"sessionID":"s","finishedAt":0}"#)
        XCTAssertNil(away.tokens)
        XCTAssertNil(away.billing)
        let report = try decode(AwayReport.self, #"{"id":"00000000-0000-0000-0000-000000000001","since":0,"until":0}"#)
        XCTAssertEqual(report.usage, [])
        XCTAssertNil(report.spentBilling)
        XCTAssertEqual(try decode(SafetyLimits.self, "{}").keepWeekPercent, 20)
        let run = try decode(BatonRun.self, #"{"id":"00000000-0000-0000-0000-000000000001"}"#)
        XCTAssertNil(run.billing)
        XCTAssertNil(run.weekLeftPercent)
        XCTAssertNil(run.weekUsedPercent)
    }

    func testKeepWeekPercentClamps() throws {
        XCTAssertEqual(try decode(SafetyLimits.self, #"{"keepWeekPercent":150}"#).keepWeekPercent, 90)
        XCTAssertEqual(try decode(SafetyLimits.self, #"{"keepWeekPercent":-4}"#).keepWeekPercent, 0)
        XCTAssertEqual(try decode(SafetyLimits.self, #"{"keepWeekPercent":0}"#).keepWeekPercent, 0)
        XCTAssertEqual(SafetyLimits(keepWeekPercent: 200).keepWeekPercent, 90)
    }

    func testUnknownBillingInPayload() throws {
        XCTAssertEqual(try decode(TurnResult.self, #"{"billing":"something_new"}"#).billing, .unknown)
    }
}

extension ModelCodingTests {
    func testOptionPreviewParsesFromAskUserQuestion() throws {
        let input = try decode(JSONValue.self, """
            {"questions":[{"question":"Which direction?","header":"Direction","multiSelect":false,"options":[
              {"label":"Product is the homepage","description":"One big question","preview":"┌──┐\\n│ab│\\n└──┘\\n\\n"},
              {"label":"I'll send references","description":"You share sites","preview":"  \\n "}]}]}
            """)
        let q = try XCTUnwrap(AgentHookReply.questions(tool: "AskUserQuestion", input: input)?.first)
        XCTAssertEqual(q.options[0].preview, "┌──┐\n│ab│\n└──┘")
        XCTAssertNil(q.options[1].preview)
    }

    func testOptionPreviewRoundTripAndOldShape() throws {
        let option = QueueItem.Option(label: "A", description: "d", preview: "│x│")
        try roundTrip(option)
        XCTAssertTrue(try json(option).contains(#""preview":"│x│""#))
        let old = try decode(QueueItem.Option.self, #"{"label":"B","description":"d"}"#)
        XCTAssertNil(old.preview)
        XCTAssertFalse(try json(old).contains("preview"))
    }

    func testOptionPreviewIsCutAtALineEnd() {
        let line = String(repeating: "x", count: 99)
        let long = Array(repeating: line, count: 60).joined(separator: "\n")
        let cut = QueueItem.Option(label: "A", preview: long).preview ?? ""
        XCTAssertLessThanOrEqual(cut.count, QueueItem.Option.maxPreview)
        XCTAssertTrue(cut.hasSuffix(line))
    }
}

extension ModelCodingTests {
    func testStartAgentCarriesItsModel() throws {
        try roundTrip(StartAgent(folder: "/x", kind: .claudeCode, text: "go", sentAt: t0, model: "opus"))
        try roundTrip(StartAgent(folder: "/x", kind: .openCode, text: "go", sentAt: t0, model: "google/gemini-2.5-flash"))
        XCTAssertFalse(try json(StartAgent(folder: "/x", kind: .codex, text: "go", sentAt: t0)).contains("model"))
    }

    /// An older phone sends no model: the agent starts on its default.
    func testStartAgentWithoutModelDecodesToNil() throws {
        let start = try decode(StartAgent.self, #"{"id":"\#(UUID().uuidString)","folder":"/x","kind":"codex","text":"hi"}"#)
        XCTAssertNil(start.model)
        XCTAssertEqual(start.kind, .codex)
    }

    /// An older Mac sends no models.
    func testStartOptionsWithoutModelsDecodesToNone() throws {
        let options = try decode(StartOptions.self, #"{"folders":[],"kinds":["claudeCode"]}"#)
        XCTAssertEqual(options.models, [])
        XCTAssertNil(options.models(for: .claudeCode))
    }

    func testStartOptionsModelsRoundTrip() throws {
        let claude = AgentModels(kind: .claudeCode, defaultName: "Opus 5.5",
                                 models: [AgentModel(id: "opus", name: "Opus 5.5", detail: "For complex work"),
                                          AgentModel(id: "claude-opus-4-8", name: "Opus 4.8", more: true)])
        let options = StartOptions(folders: [], kinds: [.claudeCode, .codex],
                                   models: [claude, AgentModels(kind: .codex, models: [])])
        try roundTrip(options)
        XCTAssertEqual(options.models(for: .claudeCode), claude)
        XCTAssertNil(options.models(for: .codex), "an empty list offers nothing")
    }

    func testAgentModelWithOnlyAnIDNamesItselfByIt() throws {
        let model = try decode(AgentModel.self, #"{"id":"gpt-6-astra"}"#)
        XCTAssertEqual(model, AgentModel(id: "gpt-6-astra", name: "gpt-6-astra", detail: "", more: false))
    }
}
