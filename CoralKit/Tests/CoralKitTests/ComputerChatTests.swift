import Foundation
import XCTest
@testable import CoralKit

final class ComputerChatTests: XCTestCase {
    func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try Wire.encoder().encode(value)
        XCTAssertEqual(try Wire.decoder().decode(T.self, from: data), value, file: file, line: line)
    }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Wire.decoder().decode(T.self, from: Data(json.utf8))
    }

    let approval = ComputerApproval(appName: "Simulator", bundleID: "com.apple.iphonesimulator", reason: "Tap Send")
    let turn = ComputerTurnInfo(state: .working, step: 2, done: ["Opened Calculator"], startedAt: t0)

    func testTypesRoundTrip() throws {
        try roundTrip(ComputerMessage(chatID: UUID(), text: "Open Simulator", sentAt: t0))
        try roundTrip(approval)
        try roundTrip(ComputerControl(chatID: UUID(), action: .approve, approvalID: approval.id))
        try roundTrip(ComputerNotice(chatID: UUID(), title: "Your Mac", body: "Done", needsYou: false))
        try roundTrip(turn)
        try roundTrip(StartOptions(folders: [], kinds: [.codex], computerUse: false, computerUnavailable: "No Screen Recording"))
    }

    func testEveryCaseRoundTrips() throws {
        for action in ComputerControl.Action.allCases {
            try roundTrip(ComputerControl(chatID: UUID(), action: action))
        }
        for kind in ComputerEntry.Kind.allCases {
            try roundTrip(ComputerEntry(kind: kind, at: t0, text: "x", turn: turn, approval: approval, answer: .allowed,
                                        screenshot: Data([1, 2])))
        }
        for answer in ComputerEntry.Answer.allCases {
            try roundTrip(ComputerEntry(kind: .approval, at: t0, answer: answer))
        }
        for state in ComputerTurnInfo.State.allCases {
            try roundTrip(ComputerTurnInfo(state: state, step: 1, done: ["a"], startedAt: t0, endedAt: t0, summary: "s"))
        }
        for state in ComputerChatUpdate.State.allCases {
            try roundTrip(ComputerChatUpdate(chatID: UUID(), state: state, entries: [ComputerEntry(kind: .reply, at: t0)],
                                             allowedApps: ["Calculator"], endReason: "Idle", updatedAt: t0))
        }
    }

    func testScreenshotSurvives() throws {
        let jpeg = Data((0..<4096).map { UInt8($0 % 251) })
        let entry = ComputerEntry(kind: .approval, at: t0, approval: approval, screenshot: jpeg)
        let back = try Wire.decoder().decode(ComputerEntry.self, from: try Wire.encoder().encode(entry))
        XCTAssertEqual(back.screenshot, jpeg)
        XCTAssertEqual(back.approval, approval)
    }

    func testUnknownRawValues() throws {
        let id = UUID().uuidString
        XCTAssertEqual(try decode(ComputerControl.self, #"{"chatID":"\#(id)","action":"later"}"#).action, .unknown)
        XCTAssertEqual(try decode(ComputerChatUpdate.self, #"{"chatID":"\#(id)","state":"later"}"#).state, .unknown)
        XCTAssertEqual(try decode(ComputerEntry.self, #"{"id":"\#(id)","kind":"later"}"#).kind, .unknown)
        XCTAssertEqual(try decode(ComputerEntry.self, #"{"id":"\#(id)","answer":"later"}"#).answer, .unknown)
        XCTAssertEqual(try decode(ComputerTurnInfo.self, #"{"state":"later"}"#).state, .unknown)
    }

    func testMissingFieldsDefault() throws {
        let id = UUID()
        let message = try decode(ComputerMessage.self, #"{"id":"\#(id.uuidString)","chatID":"\#(id.uuidString)"}"#)
        XCTAssertEqual(message, ComputerMessage(id: id, chatID: id, text: "", sentAt: wireEpoch))

        let control = try decode(ComputerControl.self, #"{"chatID":"\#(id.uuidString)"}"#)
        XCTAssertEqual(control.action, .unknown)
        XCTAssertNil(control.approvalID)

        let appr = try decode(ComputerApproval.self, #"{"id":"\#(id.uuidString)"}"#)
        XCTAssertEqual(appr, ComputerApproval(id: id, appName: "", bundleID: "", reason: ""))

        let update = try decode(ComputerChatUpdate.self, #"{"chatID":"\#(id.uuidString)"}"#)
        XCTAssertEqual(update, ComputerChatUpdate(chatID: id, state: .unknown, updatedAt: wireEpoch))
        XCTAssertNil(update.endReason)

        let entry = try decode(ComputerEntry.self, #"{"id":"\#(id.uuidString)"}"#)
        XCTAssertEqual(entry, ComputerEntry(id: id, kind: .unknown, at: wireEpoch))
        XCTAssertNil(entry.turn); XCTAssertNil(entry.approval); XCTAssertNil(entry.screenshot)

        XCTAssertEqual(try decode(ComputerTurnInfo.self, "{}"),
                       ComputerTurnInfo(state: .unknown, step: 0, done: [], startedAt: wireEpoch))
    }

    func testStartOptionsWithoutComputerUse() throws {
        let options = try decode(StartOptions.self, #"{"folders":[],"kinds":["codex"]}"#)
        XCTAssertFalse(options.computerUse)
        XCTAssertNil(options.computerUnavailable)
    }

    func testIsFinished() {
        for state in ComputerTurnInfo.State.allCases {
            XCTAssertEqual(state.isFinished, [.done, .stopped, .failed].contains(state), "\(state)")
        }
        XCTAssertTrue(ComputerChatUpdate(chatID: UUID(), state: .ended, updatedAt: t0).isEnded)
        XCTAssertFalse(ComputerChatUpdate(chatID: UUID(), state: .idle, updatedAt: t0).isEnded)
    }

    func testMergedKeepsOlderScreenshotOnlyWhenNewHasNone() {
        let id = UUID()
        let old = ComputerEntry(id: id, kind: .approval, at: t0, text: "old", screenshot: Data([1]))
        let bare = ComputerEntry(id: id, kind: .approval, at: t0, text: "new", answer: .allowed)
        XCTAssertEqual(bare.merged(over: old).screenshot, Data([1]))
        XCTAssertEqual(bare.merged(over: old).text, "new")
        XCTAssertEqual(bare.merged(over: old).answer, .allowed)

        let fresh = ComputerEntry(id: id, kind: .approval, at: t0, screenshot: Data([2]))
        XCTAssertEqual(fresh.merged(over: old).screenshot, Data([2]))
    }

    func testMergedIgnoresNilAndOtherIds() {
        let entry = ComputerEntry(kind: .reply, at: t0, text: "hi")
        XCTAssertEqual(entry.merged(over: nil), entry)
        let other = ComputerEntry(kind: .reply, at: t0, screenshot: Data([9]))
        XCTAssertNil(entry.merged(over: other).screenshot)
    }
}
