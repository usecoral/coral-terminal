import Foundation
import XCTest
@testable import CoralKit

final class AgentMarkdownTests: XCTestCase {
    func text(_ s: String) -> String { String(AgentMarkdown.attributed(s).characters) }

    func testBoldRendersWithoutMarkers() {
        let a = AgentMarkdown.attributed("You use **Codex Desktop** daily.")
        XCTAssertEqual(String(a.characters), "You use Codex Desktop daily.")
        let bold = a.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        XCTAssertEqual(bold.map { String(a[$0.range].characters) }, "Codex Desktop")
    }

    func testCodeAndItalic() {
        let a = AgentMarkdown.attributed("Run `make` *now*.")
        XCTAssertEqual(String(a.characters), "Run make now.")
        XCTAssertTrue(a.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        XCTAssertTrue(a.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
    }

    func testListsAndHeadingsKeepLines() {
        XCTAssertEqual(text("## Done\nFrom this session:\n- One\n  * Two\n```swift\nx\n```"),
                       "Done\nFrom this session:\n• One\n• Two\nx")
    }

    func testUnpairedMarkerFromACutIsDropped() {
        XCTAssertEqual(text("Uses **Codex Desk…"), "Uses Codex Desk…")
        XCTAssertEqual(text("Run `make…"), "Run make…")
    }

    func testPlainIsOneLine() {
        XCTAssertEqual(AgentMarkdown.plain("Context:\n- **One**\n- Two"), "Context: • One • Two")
    }

    func link(_ s: String) -> URL? {
        AgentMarkdown.attributed(s).runs.compactMap(\.link).first
    }

    func testWebLinksKeepTheirLink() {
        XCTAssertEqual(link("[a](https://x.example)")?.absoluteString, "https://x.example")
        XCTAssertEqual(link("[a](http://x.example)")?.absoluteString, "http://x.example")
    }

    func testOtherSchemesLoseTheirLinkButKeepTheText() {
        XCTAssertNil(link("[a](coral://activate?checkout_id=1)"))
        XCTAssertEqual(text("[a](coral://activate?checkout_id=1)"), "a")
        XCTAssertNil(link("[a](shortcuts://run)"))
        XCTAssertNil(link("[a](file:///etc/passwd)"))
        XCTAssertNil(link("[a](javascript:alert(1))"))
    }

    func testPlainTextUnchanged() {
        XCTAssertEqual(text("All 48 tests pass."), "All 48 tests pass.")
    }
}
