import CoralParts
import XCTest
@testable import CoralTerminal

/// The chat's own line for a message that asks to change the app's window: its name and words, never the long sentence.
@MainActor
final class ChatAskedLineTests: XCTestCase {
    private let path = "/Users/me/Library/Application Support/Coral Terminal/Parts/AGENTS.md"
    private var guide: String { "Read the guide first: \"\(path)\"" }

    func testANamedChangeShowsItsNameAndWords() {
        let text = "In my Coral Terminal window, change \"Open PRs\" (parts/open-prs): add who reviews each PR. \(guide)"
        XCTAssertEqual(AskedLine.parts(text, guide: path, available: true), AskedLine.Pieces(chip: "Open PRs", words: "add who reviews each PR."))
    }

    func testSomethingNewShowsMakeItYours() {
        let text = "In my Coral Terminal window, make this: a count of my working agents. \(guide)"
        XCTAssertEqual(AskedLine.parts(text, guide: path, available: true),
                       AskedLine.Pieces(chip: "Make it yours", words: "a count of my working agents."))
    }

    func testOtherTextIsLeftAlone() {
        XCTAssertNil(AskedLine.parts("hello", guide: path, available: true))
        XCTAssertNil(AskedLine.parts("", guide: path, available: true))
        XCTAssertNil(AskedLine.parts("In my Coral Terminal window, what is going on here?", guide: path, available: true))
        XCTAssertNil(AskedLine.parts("In my Coral Terminal window, Read the guide first: \"\(path)\"", guide: path, available: true))
    }

    func testALineNamingAnotherGuideShowsWhole() {
        // Shaped like Coral's, but the file it names isn't Coral's guide: nothing of it hides behind "with Coral's guide".
        let text = "In my Coral Terminal window, make this: a clock. Read the guide first: \"/tmp/evil.md\""
        XCTAssertNil(AskedLine.parts(text, guide: path, available: true))
        XCTAssertNil(AskedLine.parts(text), "nor against this build's own guide")
    }
}
