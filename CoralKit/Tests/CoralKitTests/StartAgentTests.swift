import Foundation
import XCTest
@testable import CoralKit

final class StartAgentTests: XCTestCase {
    func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try Wire.encoder().encode(value)
        XCTAssertEqual(try Wire.decoder().decode(T.self, from: data), value, file: file, line: line)
    }

    static let folders = [
        StartFolder(path: "/Users/me/shop/web", label: "shop/web", pinned: true, lastUsedAt: t0),
        StartFolder(path: "/Users/me/api", label: "api", pinned: false),
    ]

    func testTypesRoundTrip() throws {
        for folder in Self.folders { try roundTrip(folder) }
        try roundTrip(StartOptions(folders: Self.folders, kinds: [.claudeCode, .codex]))
        try roundTrip(StartAgent(folder: "/Users/me/api", kind: .codex, text: "fix it", sentAt: t0))
    }

    func testEveryOutcomeRoundTrips() throws {
        let outcomes: [StartResult.Outcome] = [
            .opening(detail: "Opening in Terminal"),
            .started(sessionID: "s9", detail: "Running"),
            .unconfirmed(detail: "Opened in Codex. Press Send there."),
            .rejected(reason: "That folder isn't on your Mac's list."),
            .unsupported(kind: "later"),
        ]
        for outcome in outcomes { try roundTrip(StartResult(requestID: UUID(), outcome: outcome)) }
    }

    func testUnknownOutcomeKind() throws {
        let id = UUID()
        let json = #"{"requestID":"\#(id.uuidString)","outcome":{"kind":"x","extra":1}}"#
        XCTAssertEqual(try decode(StartResult.self, json), StartResult(requestID: id, outcome: .unsupported(kind: "x")))
        XCTAssertEqual(try decode(StartResult.self, #"{"requestID":"\#(id.uuidString)","outcome":{"kind":"started"}}"#).outcome,
                       .started(sessionID: "", detail: ""))
    }

    func testMissingFieldsGetDefaults() throws {
        XCTAssertEqual(try decode(StartFolder.self, #"{"path":"/a"}"#), StartFolder(path: "/a", label: "", pinned: false))
        let id = UUID()
        let agent = try decode(StartAgent.self, #"{"id":"\#(id.uuidString)"}"#)
        XCTAssertEqual(agent.kind, .unknown)
        XCTAssertEqual(agent.folder, "")
        XCTAssertEqual(agent.text, "")
        XCTAssertEqual(try decode(StartOptions.self, "{}"), StartOptions(folders: [], kinds: []))
        XCTAssertEqual(StartFolder(path: "/a", label: "a", pinned: false).id, "/a")
    }

    func testSnapshotStartOptions() throws {
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio"}"#).startOptions)
        let options = StartOptions(folders: Self.folders, kinds: [.claudeCode])
        try roundTrip(Snapshot(macName: "Studio", startOptions: options))
        let data = try Wire.encoder().encode(Snapshot(macName: "Studio", startOptions: options))
        XCTAssertEqual(try Wire.decoder().decode(Snapshot.self, from: data).startOptions, options)
    }

    func testSnapshotPushAwayMinutes() throws {
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio"}"#).pushAwayMinutes)
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio","pushAwayMinutes":"soon"}"#).pushAwayMinutes)
        try roundTrip(Snapshot(macName: "Studio", pushAwayMinutes: 0))
        let data = try Wire.encoder().encode(Snapshot(macName: "Studio", pushAwayMinutes: 5))
        XCTAssertEqual(try Wire.decoder().decode(Snapshot.self, from: data).pushAwayMinutes, 5)
    }

    func testPhoneActions() throws {
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio"}"#).phoneActions)
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio","phoneActions":"no"}"#).phoneActions)
        try roundTrip(Snapshot(macName: "Studio", phoneActions: false))
        let data = try Wire.encoder().encode(Snapshot(macName: "Studio", phoneActions: false))
        XCTAssertEqual(try Wire.decoder().decode(Snapshot.self, from: data).phoneActions, false)

        let item = Samples.item(.permission(.init(title: "Run npm test")))
        let notice = PushNotice(item: item, title: "Stripe checkout", subtitle: "Codex", phoneActions: false)
        let decoded = try Wire.decoder().decode(PushNotice.self, from: Wire.encoder().encode(notice))
        XCTAssertEqual(decoded.phoneActions, false)
        XCTAssertEqual(notice.trimmed(toFit: 4096)?.phoneActions, false)
        XCTAssertNil(try Wire.decoder().decode(PushNotice.self, from: Wire.encoder().encode(PushNotice(item: item, title: "", subtitle: ""))).phoneActions)
    }

    func testEnvelopeRoundTrip() throws {
        let messages: [Message] = [
            .startAgent(StartAgent(folder: "/a", kind: .claudeCode, text: "hi", sentAt: t0)),
            .startResult(StartResult(requestID: UUID(), outcome: .opening(detail: "Opening"))),
        ]
        XCTAssertEqual(messages.map(\.type), ["startAgent", "startResult"])
        for message in messages {
            let env = Envelope(v: 1, id: UUID(), deviceID: "dev", sentAt: t0, nonce: Data(repeating: 7, count: 16), message: message)
            try roundTrip(env)
        }
    }
}
