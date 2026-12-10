import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// I3 stage 3: the mark Coral draws on a tab from a mod's `marks(data)`. Its look is Coral's per state, never the
/// mod's; failing is the error colour, never "needs you" amber; a click goes to the one opener.
@MainActor
final class TabMarkTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testFailingIsTheErrorColourNeverNeedsYouAmber() {
        let failing = TabMarkStyle(.failing)
        XCTAssertEqual(failing.text, Theme.failure)
        XCTAssertEqual(failing.dot, Theme.failure)
        for state in ModMarks.State.allCases {
            let style = TabMarkStyle(state)
            for color in [style.text, style.dot, style.hairline, style.fill] {
                XCTAssertNotEqual(color, Theme.needs, "\(state)")
                XCTAssertNotEqual(color, Theme.needsText, "\(state)")
            }
        }
        XCTAssertEqual(TabMarkStyle(.passed).dot, Theme.doneText)
    }

    func testEachStateDrawsAndAClickGoesToTheOpener() throws {
        let marks = TabMarks()
        var opened: [String] = []
        marks.opener = { opened.append($0.mod) }
        for state in ModMarks.State.allCases {
            marks.set(["t1": .init(state: state, label: "#42", tip: "PR #42 · \(state.rawValue)", url: "https://github.com/o/r/pull/42")],
                      mod: "github", project: "p1")
            let renderer = ImageRenderer(content: TabMarkView(tab: "t1", marks: marks).padding(4))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage, "\(state)")
            XCTAssertGreaterThan(image.size.width, 20, "\(state) draws a pill with its label")
        }
        marks.open("t1")
        XCTAssertEqual(opened, ["github"])
        marks.open("t9")
        XCTAssertEqual(opened, ["github"], "a tab with no mark opens nothing")
    }

    func testATabWithNoMarkDrawsNothing() throws {
        let renderer = ImageRenderer(content: TabMarkView(tab: "none", marks: TabMarks()))
        XCTAssertLessThanOrEqual(renderer.nsImage?.size.width ?? 0, 1)
    }
}
