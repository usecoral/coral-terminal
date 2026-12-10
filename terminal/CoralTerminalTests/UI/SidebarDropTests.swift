import XCTest
@testable import CoralTerminal

final class SidebarDropTests: XCTestCase {
    private typealias Item = SidebarDropLayout.Item

    private func entry(_ item: Item, _ y: CGFloat, _ h: CGFloat) -> SidebarDropLayout.Entry {
        .init(item: item, frame: CGRect(x: 0, y: y, width: 244, height: h))
    }

    private func layoutL(zone: CGRect? = nil) -> SidebarDropLayout {
        SidebarDropLayout(entries: [
            entry(.header(group: "search-speed", collapsed: false), 0, 33),
            entry(.row(tab: "claude-1", group: "search-speed"), 35, 45),
            entry(.row(tab: "codex-1", group: "search-speed"), 82, 45),
            entry(.row(tab: "bench", group: "search-speed"), 129, 45),
            entry(.header(group: "release-2", collapsed: true), 176, 33),
            entry(.header(group: "api-main", collapsed: false), 211, 33),
            entry(.row(tab: "codex-2", group: "api-main"), 246, 45),
        ], newGroupZone: zone)
    }

    private func check(_ layout: SidebarDropLayout, _ y: CGFloat, dragging tab: String,
                       _ drop: TabDrop, _ lineY: CGFloat?, line: UInt = #line) {
        let r = SidebarDrop.tabDrop(at: y, dragging: tab, in: layout)
        XCTAssertEqual(r?.drop, drop, "y \(y)", line: line)
        XCTAssertEqual(r?.lineY, lineY, "y \(y)", line: line)
    }

    func testTabDropBetweenRowsAndGroups() {
        let l = layoutL()
        check(l, 40, dragging: "codex-1", .slot(group: "search-speed", index: 0), 35)
        check(l, 120, dragging: "codex-1", .slot(group: "search-speed", index: 1), 129)
        check(l, 165, dragging: "codex-1", .slot(group: "search-speed", index: 2), 174)
        check(l, 190, dragging: "codex-1", .header("release-2"), nil)
        check(l, 230, dragging: "codex-1", .slot(group: "api-main", index: 0), 246)
        check(l, 300, dragging: "codex-1", .slot(group: "api-main", index: 1), 291)
        // Above the first header (no loose rows): the loose zone at the top.
        check(l, -50, dragging: "codex-1", .slot(group: nil, index: 0), 4)
        check(l, 2, dragging: "codex-1", .slot(group: nil, index: 0), 4)
    }

    func testTabDropOnTheNewGroupZone() {
        let l = layoutL(zone: CGRect(x: 0, y: 300, width: 244, height: 38))
        check(l, 305, dragging: "codex-1", .newGroup, nil)
        check(l, 299, dragging: "codex-1", .slot(group: "api-main", index: 1), 291)
    }

    func testTabDropIgnoresTheDraggedRow() {
        check(layoutL(), 60, dragging: "claude-1", .slot(group: "search-speed", index: 0), 82)
    }

    func testTabDropIntoAnOpenGroupWithNoRows() {
        let l = SidebarDropLayout(entries: [entry(.header(group: "g", collapsed: false), 0, 33)], newGroupZone: nil)
        check(l, 20, dragging: "x", .slot(group: "g", index: 0), 33)
    }

    /// The loose tabs sit at the top, right under Overview, with a 6 pt gap before the first header.
    private func looseLayout(zone: CGRect? = nil) -> SidebarDropLayout {
        SidebarDropLayout(entries: [
            entry(.row(tab: "pipeline-shell", group: nil), 0, 45),
            entry(.row(tab: "notes", group: nil), 47, 45),
            entry(.header(group: "nightly", collapsed: false), 100, 33),
            entry(.row(tab: "claude-4", group: "nightly"), 135, 45),
        ], newGroupZone: zone)
    }

    func testTabDropIntoTheLooseZoneAtTheTop() {
        let l = looseLayout()
        // A grouped tab dropped among the loose rows turns loose, at that spot.
        check(l, 5, dragging: "claude-4", .slot(group: nil, index: 0), 0)
        check(l, 50, dragging: "claude-4", .slot(group: nil, index: 1), 47)
        check(l, 96, dragging: "claude-4", .slot(group: nil, index: 2), 92)
        // Past the gap, into the group.
        check(l, 120, dragging: "pipeline-shell", .slot(group: "nightly", index: 0), 135)
        check(l, 190, dragging: "pipeline-shell", .slot(group: "nightly", index: 1), 180)
    }

    func testTabDropReordersWithinTheLooseZone() {
        let l = looseLayout()
        check(l, 3, dragging: "notes", .slot(group: nil, index: 0), 0)
        check(l, 85, dragging: "pipeline-shell", .slot(group: nil, index: 1), 92)
    }

    func testTabDropBelowTheLastGroupStillMakesANewGroupWithLooseTabsOnTop() {
        let l = looseLayout(zone: CGRect(x: 0, y: 190, width: 244, height: 38))
        check(l, 200, dragging: "pipeline-shell", .newGroup, nil)
        check(l, 185, dragging: "pipeline-shell", .slot(group: "nightly", index: 1), 180)
    }

    func testTabDropAboveAClosedFirstHeaderIsTheLooseZone() {
        let l = SidebarDropLayout(entries: [
            entry(.header(group: "a", collapsed: true), 0, 33),
            entry(.header(group: "b", collapsed: false), 35, 33),
            entry(.row(tab: "b1", group: "b"), 70, 45),
        ], newGroupZone: nil)
        // The top of its spacing is the loose zone; the rest of it lights the header.
        check(l, 2, dragging: "x", .slot(group: nil, index: 0), 4)
        check(l, 10, dragging: "x", .header("a"), nil)
        check(l, 25, dragging: "x", .header("a"), nil)
        check(l, 40, dragging: "x", .slot(group: "b", index: 0), 70)
    }

    func testTabDropOfTheOnlyLooseTabStillOffersTheLooseZone() {
        let l = SidebarDropLayout(entries: [
            entry(.row(tab: "solo", group: nil), 0, 45),
            entry(.header(group: "g", collapsed: false), 53, 33),
            entry(.row(tab: "g1", group: "g"), 88, 45),
        ], newGroupZone: nil)
        check(l, 50, dragging: "solo", .slot(group: nil, index: 0), 57)
        check(l, 90, dragging: "solo", .slot(group: "g", index: 0), 88)
    }

    func testTabDropOnAnEmptyLayoutIsNil() {
        XCTAssertNil(SidebarDrop.tabDrop(at: 10, dragging: "x", in: SidebarDropLayout(entries: [], newGroupZone: nil)))
    }

    func testGroupDrop() {
        let l = layoutL()
        var r = SidebarDrop.groupDrop(at: 5, dragging: "api-main", in: l)
        XCTAssertEqual(r?.index, 0); XCTAssertEqual(r?.lineY, 0)
        r = SidebarDrop.groupDrop(at: 180, dragging: "api-main", in: l)
        XCTAssertEqual(r?.index, 1); XCTAssertEqual(r?.lineY, 176)
        r = SidebarDrop.groupDrop(at: 250, dragging: "api-main", in: l)
        XCTAssertEqual(r?.index, 2); XCTAssertEqual(r?.lineY, 209)
        r = SidebarDrop.groupDrop(at: 0, dragging: "search-speed", in: l)
        XCTAssertEqual(r?.index, 0); XCTAssertEqual(r?.lineY, 176)
        r = SidebarDrop.groupDrop(at: 280, dragging: "search-speed", in: l)
        XCTAssertEqual(r?.index, 2); XCTAssertEqual(r?.lineY, 291)
    }

    func testGroupDropLooseRowsOnTopAreNoBlock() {
        let m = SidebarDropLayout(entries: [
            entry(.row(tab: "s", group: nil), 0, 45),
            entry(.header(group: "a", collapsed: false), 53, 33),
            entry(.row(tab: "a1", group: "a"), 88, 45),
            entry(.header(group: "b", collapsed: false), 135, 33),
            entry(.row(tab: "b1", group: "b"), 170, 45),
        ], newGroupZone: nil)
        var r = SidebarDrop.groupDrop(at: 250, dragging: "a", in: m)
        XCTAssertEqual(r?.index, 1)
        XCTAssertEqual(r?.lineY, 215)
        // Over the loose rows: first among the groups, under the loose tabs.
        r = SidebarDrop.groupDrop(at: 5, dragging: "b", in: m)
        XCTAssertEqual(r?.index, 0)
        XCTAssertEqual(r?.lineY, 53)
    }

    func testGroupDropWithOnlyTheDraggedGroupIsNil() {
        let l = SidebarDropLayout(entries: [
            entry(.header(group: "a", collapsed: false), 0, 33),
            entry(.row(tab: "a1", group: "a"), 35, 45),
        ], newGroupZone: nil)
        XCTAssertNil(SidebarDrop.groupDrop(at: 10, dragging: "a", in: l))
    }
}
