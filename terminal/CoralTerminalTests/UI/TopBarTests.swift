import XCTest
@testable import CoralTerminal

/// The top bar's layout math: the search field's width, where a dropdown sits, and the title row's line.
@MainActor
final class TopBarTests: XCTestCase {
    func testSearchWidthIsAThirdOfTheWindowBetween240And420() {
        XCTAssertEqual(TopBar.searchWidth(windowWidth: 1000), 320)
        XCTAssertEqual(TopBar.searchWidth(windowWidth: 600), 240)
        XCTAssertEqual(TopBar.searchWidth(windowWidth: 2000), 420)
    }

    func testMenuXClampsNearTheRightEdge() {
        let anchor = CGRect(x: 1180, y: 8, width: 28, height: 28)
        XCTAssertEqual(TopBar.menuX(anchor: anchor, width: 320, windowWidth: 1200), 1200 - 320 - 8)
    }

    /// A button in the window's left half (the strip's project chip, T2.8) opens its menu from its left edge.
    func testMenuXClampsNearTheLeftEdge() {
        let anchor = CGRect(x: 20, y: 8, width: 28, height: 28)
        XCTAssertEqual(TopBar.menuX(anchor: anchor, width: 320, windowWidth: 1200), 20)
        XCTAssertEqual(TopBar.menuX(anchor: CGRect(x: 2, y: 8, width: 28, height: 28), width: 320, windowWidth: 1200), 8)
    }

    func testMenuXAlignsRightEdgesInTheMiddle() {
        let anchor = CGRect(x: 600, y: 8, width: 28, height: 28)
        XCTAssertEqual(TopBar.menuX(anchor: anchor, width: 320, windowWidth: 1200), anchor.maxX - 320)
    }

    func testTitleRowIsTheBarsCenterLine() {
        XCTAssertEqual(TitleRow.centerY, TopBar.height / 2)
    }
}
