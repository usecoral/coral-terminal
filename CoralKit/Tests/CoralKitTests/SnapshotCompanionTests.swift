@testable import CoralKit
import XCTest

final class SnapshotCompanionTests: XCTestCase {
    func testOlderMacSendsNoCompanion() throws {
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio"}"#).companion)
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio","companion":7}"#).companion)
    }

    func testCompanionRoundTrip() throws {
        try roundTrip(Snapshot(macName: "Studio", companion: "fox"))
        let data = try Wire.encoder().encode(Snapshot(macName: "Studio", companion: "fox"))
        XCTAssertEqual(try Wire.decoder().decode(Snapshot.self, from: data).companion, "fox")
        XCTAssertEqual(try decode(Snapshot.self, #"{"macName":"Studio","companion":"none"}"#).companion, "none")
    }
}

final class PlanUsageTests: XCTestCase {
    func testOlderMacSendsNoUsage() throws {
        XCTAssertNil(try decode(Snapshot.self, #"{"macName":"Studio"}"#).usage)
    }

    func testUsageRoundTrip() throws {
        let usage = [PlanUsage(kind: .claudeCode, plan: "Max", limits: [
            PlanLimit(id: "claude.session", label: "Session", percentLeft: 40, resetsAt: Date(timeIntervalSince1970: 1_700_000_000), isWeekly: false),
            PlanLimit(id: "claude.weekly", label: "Week", percentLeft: 90, isWeekly: true)])]
        try roundTrip(Snapshot(macName: "Studio", usage: usage))
        let data = try Wire.encoder().encode(Snapshot(macName: "Studio", usage: usage))
        XCTAssertEqual(try Wire.decoder().decode(Snapshot.self, from: data).usage, usage)
    }

    func testPercentLeftClamps() throws {
        XCTAssertEqual(try decode(PlanLimit.self, #"{"id":"a","label":"Session","percentLeft":140,"isWeekly":false}"#).percentLeft, 100)
        XCTAssertEqual(try decode(PlanLimit.self, #"{"id":"a","label":"Session","percentLeft":-5,"isWeekly":false}"#).percentLeft, 0)
    }

    func testMalformedUsageKeepsTheRestOfTheSnapshot() throws {
        let s = try decode(Snapshot.self, #"{"macName":"Studio","usage":"lots"}"#)
        XCTAssertEqual(s.macName, "Studio")
        XCTAssertNil(s.usage)
    }
}
