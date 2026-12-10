import Foundation
import XCTest
@testable import CoralKit

final class BillingTests: XCTestCase {
    func testUnknownRawDecodesAsUnknown() throws {
        XCTAssertEqual(try decode(Billing.self, #""something_new""#), .unknown)
    }

    func testRoundTripEachCase() throws {
        for b in [Billing.plan, .extraUsage, .apiKey, .unknown] { try roundTrip(b) }
        XCTAssertEqual(try decode(Billing.self, #""extraUsage""#), .extraUsage)
    }

    func testIsRealMoney() {
        XCTAssertTrue(Billing.isRealMoney(nil))
        XCTAssertFalse(Billing.isRealMoney(.plan))
        XCTAssertTrue(Billing.isRealMoney(.apiKey))
        XCTAssertTrue(Billing.isRealMoney(.extraUsage))
        XCTAssertTrue(Billing.isRealMoney(.unknown))
    }

    func testTurnStat() {
        XCTAssertEqual(TurnStat.of(costUSD: nil, tokens: 410_000, billing: .plan), .tokens(410_000))
        XCTAssertNil(TurnStat.of(costUSD: 1.2, tokens: nil, billing: .plan))
        XCTAssertEqual(TurnStat.of(costUSD: 1.2, tokens: 5, billing: .apiKey), .cost(1.2))
        XCTAssertEqual(TurnStat.of(costUSD: 1.2, tokens: 5, billing: nil), .cost(1.2))
        XCTAssertEqual(TurnStat.of(costUSD: nil, tokens: 5, billing: nil), .tokens(5))
        XCTAssertNil(TurnStat.of(costUSD: nil, tokens: nil, billing: nil))
    }

    func testTokenFormat() {
        let cases: [(Int, String)] = [
            (0, "0"), (640, "640"), (999, "999"), (1_000, "1k"), (1_499, "1k"), (1_500, "2k"),
            (410_200, "410k"), (999_499, "999k"), (999_500, "1.0M"), (1_240_000, "1.2M"),
            (9_940_000, "9.9M"), (9_950_000, "10M"), (12_400_000, "12M"), (-5, "0"),
        ]
        for (n, text) in cases { XCTAssertEqual(TokenFormat.short(n), text, "\(n)") }
    }

    func testAwayUsage() throws {
        let u = AwayUsage(kind: .claudeCode, percentLeft: 54, usedPercent: 18, resetsAt: t0)
        try roundTrip(u)
        XCTAssertEqual(u.id, AgentKind.claudeCode.rawValue)
        let back = try decode(AwayUsage.self, #"{"kind":"claudeCode","percentLeft":150,"usedPercent":-3}"#)
        XCTAssertEqual(back.percentLeft, 100)
        XCTAssertEqual(back.usedPercent, 0)
    }
}
