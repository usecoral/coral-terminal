import XCTest
@testable import CoralTerminal

/// The sidebar's split (option E): the Projects area's height, the "need you" chips' rows, the pinned group
/// header, and the height and fold kept for next time.
final class SidebarSplitTests: XCTestCase {
    private let header = SidebarSplit.headerHeight
    private let row = SidebarSplit.rowHeight

    // MARK: projectsHeight

    func testFoldedIsTheHeaderOnly() {
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 300, folded: true, room: 900, listHeight: 400), 30)
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: nil, folded: true, room: 900, listHeight: 400), 30)
    }

    func testNoStoredHeightWithAShortListFitsTheList() {
        let list = 3 * row
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: nil, folded: false, room: 900, listHeight: list),
                       header + list)
    }

    func testNoStoredHeightWithALongListTakesAThird() {
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: nil, folded: false, room: 900, listHeight: 14 * row), 300)
    }

    func testStoredUnderTheMinimumClampsToTwoRows() {
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 40, folded: false, room: 900, listHeight: 14 * row),
                       header + 2 * row)
    }

    func testStoredOverTheMaximumLeavesTheProjectListItsMinimum() {
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 500, folded: false, room: 400, listHeight: 20 * row),
                       400 - 120 - 9)
    }

    func testStoredOverTheWholeListClampsToTheList() {
        let list = 3 * row
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 500, folded: false, room: 900, listHeight: list),
                       header + list)
    }

    func testATinyRoomNeverGoesUnderTheLeast() {
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: nil, folded: false, room: 100, listHeight: 14 * row),
                       header + 2 * row)
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 400, folded: false, room: 100, listHeight: 14 * row),
                       header + 2 * row)
        // One project: the least is that one row.
        XCTAssertEqual(SidebarSplit.projectsHeight(stored: 10, folded: false, room: 100, listHeight: row),
                       header + row)
    }

    // MARK: offscreen

    private func frame(_ y: CGFloat, _ height: CGFloat = 36) -> CGRect {
        CGRect(x: 0, y: y, width: 240, height: height)
    }

    func testOffscreenSplitsRowsAboveAndBelowNearestFirst() {
        let viewport = CGRect(x: 0, y: 100, width: 240, height: 300)
        let frames = [
            "far-above": frame(0), "near-above": frame(60), "inside": frame(200),
            "near-below": frame(400), "far-below": frame(500),
        ]
        let result = SidebarSplit.offscreen(frames, in: viewport)
        XCTAssertEqual(result.above, ["near-above", "far-above"])
        XCTAssertEqual(result.below, ["near-below", "far-below"])
    }

    func testOffscreenRespectsTheMargin() {
        let viewport = CGRect(x: 0, y: 100, width: 240, height: 300)
        // 5 pt still showing at the top and bottom: within the 6 pt margin, so out of view.
        let barely = ["top": frame(69), "bottom": frame(395)]
        let barelyResult = SidebarSplit.offscreen(barely, in: viewport)
        XCTAssertEqual(barelyResult.above, ["top"])
        XCTAssertEqual(barelyResult.below, ["bottom"])
        // 10 pt showing: in view.
        let showing = ["top": frame(74), "bottom": frame(390)]
        let showingResult = SidebarSplit.offscreen(showing, in: viewport)
        XCTAssertEqual(showingResult.above, [])
        XCTAssertEqual(showingResult.below, [])
        // A margin of zero counts only rows wholly past the edge.
        let strict = SidebarSplit.offscreen(barely, in: viewport, margin: 0)
        XCTAssertEqual(strict.above, [])
        XCTAssertEqual(strict.below, [])
    }

    // MARK: sticky

    private func headers(_ ys: [CGFloat]) -> [(id: String, frame: CGRect)] {
        ys.enumerated().map { (id: "g\($0.offset)", frame: frame($0.element, 30)) }
    }

    func testStickyIsNilWhileNoHeaderIsAboveTheTop() {
        XCTAssertNil(SidebarSplit.sticky(headers: headers([100, 300, 500]), top: 100, height: 28))
    }

    func testStickyPinsTheLastHeaderAboveTheTop() {
        let hit = SidebarSplit.sticky(headers: headers([-200, 50, 400]), top: 100, height: 28)
        XCTAssertEqual(hit?.id, "g1")
        XCTAssertEqual(hit?.offset, 0)
    }

    func testStickyIsPushedUpByTheNextHeader() {
        let hit = SidebarSplit.sticky(headers: headers([-200, 50, 110]), top: 100, height: 28)
        XCTAssertEqual(hit?.id, "g1")
        XCTAssertEqual(hit?.offset, -18)
    }

    func testStickyLastHeaderHasNoOffset() {
        let hit = SidebarSplit.sticky(headers: headers([-200, 50]), top: 100, height: 28)
        XCTAssertEqual(hit?.id, "g1")
        XCTAssertEqual(hit?.offset, 0)
    }

    // MARK: SidebarSplitState

    @MainActor
    func testStateRoundTripsThroughDefaults() throws {
        let suite = "SidebarSplitTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = SidebarSplitState(defaults: defaults)
        XCTAssertNil(first.storedHeight)
        XCTAssertFalse(first.folded)
        first.save(height: 212)
        first.setFolded(true)

        let second = SidebarSplitState(defaults: defaults)
        XCTAssertEqual(second.storedHeight, 212)
        XCTAssertTrue(second.folded)
    }
}
