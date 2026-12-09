import XCTest
@testable import CoralKit

/// A step's full path (T5.4) is for the Mac only: it never goes into what is encoded for the phone or saved.
final class StepPathTests: XCTestCase {
    func testPathIsNeverEncoded() throws {
        let step = ConversationEntry.Step(kind: .edit, text: "docs/B.md", added: 3, path: "/Users/me/code/docs/B.md")
        let data = try JSONEncoder().encode(step)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("/Users/me"), json)
        let back = try JSONDecoder().decode(ConversationEntry.Step.self, from: data)
        XCTAssertNil(back.path)
        XCTAssertEqual(back.text, "docs/B.md")
        XCTAssertEqual(back.added, 3)
    }
}
