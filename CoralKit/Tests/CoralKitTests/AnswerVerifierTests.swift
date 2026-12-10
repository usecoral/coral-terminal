import Foundation
import XCTest
@testable import CoralKit

final class AnswerVerifierTests: XCTestCase {
    func check(_ choice: Answer.Choice, against content: QueueItem.Content) throws -> (Answer, QueueItem) {
        let item = Samples.item(content)
        let env = Envelope(deviceID: "phone", sentAt: t0, message: .answer(Answer(itemID: item.id, choice: choice)))
        return try AnswerVerifier.verify(env) { $0 == item.id ? item : nil }
    }

    func fits(_ choice: Answer.Choice, _ content: QueueItem.Content, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNoThrow(try check(choice, against: content), file: file, line: line)
    }

    func doesNotFit(_ choice: Answer.Choice, _ content: QueueItem.Content, file: StaticString = #filePath, line: UInt = #line) {
        assertThrows(.choiceDoesNotFit, file: file, line: line) { try check(choice, against: content) }
    }

    let withAlways = QueueItem.Content.permission(.init(title: "Run", alwaysLabel: "Always"))
    let withoutAlways = QueueItem.Content.permission(.init(title: "Run"))
    let questions = QueueItem.Content.questions([.init(text: "Which DB?"), .init(text: "Port?")])

    func testReturnsAnswerAndItem() throws {
        let (answer, item) = try check(.allow, against: withAlways)
        XCTAssertEqual(answer.itemID, item.id)
        XCTAssertEqual(answer.choice, .allow)
    }

    func testPermissionRules() {
        fits(.allow, withoutAlways)
        fits(.deny(message: "no"), withoutAlways)
        fits(.allowAlways, withAlways)
        doesNotFit(.allowAlways, withoutAlways)
        doesNotFit(.answers(["Run": "yes"]), withAlways)
    }

    func testQuestionRules() {
        fits(.answers(["Which DB?": "Postgres"]), questions)
        fits(.answers(["Which DB?": "Postgres", "Port?": "5432"]), questions)
        fits(.deny(message: "skip"), questions)
        doesNotFit(.answers([:]), questions)
        doesNotFit(.answers(["Which ORM?": "none"]), questions)
        doesNotFit(.answers(["Which DB?": "Postgres", "Extra?": "x"]), questions)
        doesNotFit(.answers(["Which DB?": ""]), questions)
        doesNotFit(.allow, questions)
        doesNotFit(.allowAlways, questions)
    }

    func testAPhotoAloneAnswers() {
        XCTAssertTrue(AnswerVerifier.fits(.answers(["Which DB?": ""]), questions, photos: true))
        XCTAssertFalse(AnswerVerifier.fits(.answers([:]), questions, photos: true))
        XCTAssertFalse(AnswerVerifier.fits(.answers(["Extra?": ""]), questions, photos: true))
    }

    func testStuckAndUnsupportedAcceptNothing() {
        let stuck = QueueItem.Content.stuck(StuckAlert(kind: .noProgress, since: t0))
        let unsupported = QueueItem.Content.unsupported(kind: "future")
        for content in [stuck, unsupported] {
            for choice: Answer.Choice in [.allow, .allowAlways, .deny(message: ""), .answers(["a": "b"])] {
                doesNotFit(choice, content)
            }
        }
    }

    func testItemNotPending() {
        let env = Envelope(deviceID: "phone", sentAt: t0, message: .answer(Answer(itemID: UUID(), choice: .allow)))
        assertThrows(.itemNotPending) { try AnswerVerifier.verify(env) { _ in nil } }
    }

    func testNotAnAnswer() {
        let item = Samples.item(withAlways)
        let env = Envelope(deviceID: "phone", sentAt: t0, message: .ask(Ask(id: item.id, text: "?", askedAt: t0)))
        assertThrows(.notAnAnswer) { try AnswerVerifier.verify(env) { _ in item } }
    }
}
