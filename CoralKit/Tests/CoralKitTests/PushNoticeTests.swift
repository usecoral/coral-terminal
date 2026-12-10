import Foundation
import XCTest
@testable import CoralKit

final class PushNoticeTests: XCTestCase {
    func size(_ notice: PushNotice) throws -> Int { try Wire.encoder().encode(notice).count }

    func notice(_ content: QueueItem.Content) -> PushNotice {
        PushNotice(item: QueueItem(sessionID: "s1", askedAt: Date(timeIntervalSince1970: 0), toolName: "Bash",
                                   content: content, policy: .faceID),
                   title: "Stripe checkout", subtitle: "Claude Code · shop/web")
    }

    func testSmallNoticeIsUnchanged() throws {
        let n = notice(.permission(QueueItem.Permission(title: "Allow this command?", detail: "ls")))
        XCTAssertEqual(n.trimmed(toFit: 1500), n)
    }

    func testLongCommandIsCutToFit() throws {
        let n = notice(.permission(QueueItem.Permission(title: "Allow this command?",
                                                        detail: String(repeating: "x", count: 10_000))))
        let cut = try XCTUnwrap(n.trimmed(toFit: 1500))
        XCTAssertLessThanOrEqual(try size(cut), 1500)
        guard case .permission(let p) = cut.item.content else { return XCTFail() }
        XCTAssertTrue(p.detail?.hasSuffix("…") ?? false)
        XCTAssertEqual(cut.item.id, n.item.id)
    }

    func testQuestionKeepsTextAndDropsDescriptionsThenOptions() throws {
        let options = (1...8).map { QueueItem.Option(label: "Option \($0)", description: String(repeating: "d", count: 300)) }
        let q = QueueItem.Question(text: "Which one?", header: "Pick", options: options)
        let cut = try XCTUnwrap(notice(.questions([q])).trimmed(toFit: 600))
        XCTAssertLessThanOrEqual(try size(cut), 600)
        guard case .questions(let qs) = cut.item.content else { return XCTFail() }
        XCTAssertEqual(qs.first?.text, "Which one?")
        XCTAssertLessThanOrEqual(qs.first?.options.count ?? 0, 4)
    }

    func testUntrimmableIsNil() {
        let q = QueueItem.Question(text: String(repeating: "q", count: 3000), options: [QueueItem.Option(label: "A")])
        XCTAssertNil(notice(.questions([q])).trimmed(toFit: 1500))
    }

    // MARK: complete

    func testCompleteDefaultsToFalseWhenMissing() throws {
        let json = try Wire.encoder().encode(notice(.permission(QueueItem.Permission(title: "Allow this command?"))))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(object["complete"] as? Bool, true)
        object["complete"] = nil
        let stripped = try JSONSerialization.data(withJSONObject: object)
        XCTAssertFalse(try Wire.decoder().decode(PushNotice.self, from: stripped).complete)
    }

    func testCompleteRoundTrips() throws {
        for complete in [true, false] {
            var n = notice(.permission(QueueItem.Permission(title: "Allow this command?", detail: "ls")))
            n.complete = complete
            let decoded = try Wire.decoder().decode(PushNotice.self, from: Wire.encoder().encode(n))
            XCTAssertEqual(decoded, n)
            XCTAssertEqual(decoded.complete, complete)
        }
    }

    func testCutDetailIsIncomplete() throws {
        let n = notice(.permission(QueueItem.Permission(title: "Allow this command?",
                                                        detail: String(repeating: "x", count: 10_000))))
        XCTAssertTrue(n.complete)
        XCTAssertFalse(try XCTUnwrap(n.trimmed(toFit: 1500)).complete)
    }

    func testCutTitleIsIncomplete() throws {
        let n = notice(.permission(QueueItem.Permission(title: String(repeating: "t", count: 3000))))
        XCTAssertFalse(try XCTUnwrap(n.trimmed(toFit: 1500)).complete)
    }

    func testCutElsewhereKeepsComplete() throws {
        // Only the long reason is cut; what Allow approves is whole.
        var p = QueueItem.Permission(title: "Allow this command?", detail: "ls")
        p.reason = String(repeating: "r", count: 3000)
        let n = notice(.permission(p))
        let cut = try XCTUnwrap(n.trimmed(toFit: 1500))
        XCTAssertNotEqual(cut, n)
        XCTAssertTrue(cut.complete)
    }

    func testDetailAtTheCutLimitStaysComplete() throws {
        var p = QueueItem.Permission(title: "Allow this command?", detail: String(repeating: "x", count: 400))
        p.reason = String(repeating: "r", count: 3000)
        let cut = try XCTUnwrap(notice(.permission(p)).trimmed(toFit: 1500))
        guard case .permission(let shown) = cut.item.content else { return XCTFail() }
        XCTAssertEqual(shown.detail?.count, 400)
        XCTAssertTrue(cut.complete)
    }

    func testUncutNoticeKeepsItsValue() {
        var n = notice(.permission(QueueItem.Permission(title: "Allow this command?", detail: "ls")))
        n.complete = false
        XCTAssertEqual(n.trimmed(toFit: 1500)?.complete, false)
    }

    func testQuestionCutKeepsComplete() throws {
        let options = (1...8).map { QueueItem.Option(label: "Option \($0)", description: String(repeating: "d", count: 300)) }
        let q = QueueItem.Question(text: "Which one?", header: "Pick", options: options)
        for complete in [true, false] {
            var n = notice(.questions([q]))
            n.complete = complete
            XCTAssertEqual(try XCTUnwrap(n.trimmed(toFit: 600)).complete, complete)
        }
    }
}
