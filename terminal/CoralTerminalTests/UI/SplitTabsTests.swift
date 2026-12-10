import XCTest
@testable import CoralTerminal

/// T1.2: split tabs, like Chrome's split view (Figma C1 to C3). Two whole tabs show side by side as one pair; each keeps
/// its own session, and the right one sits right under the left in the sidebar.
@MainActor
final class SplitTabsTests: XCTestCase {
    private var model: WorkspaceModel!
    private var actions: CoralActions!

    override func setUp() {
        model = WorkspaceModel(source: SampleWorkspace())
        actions = CoralActions(model: model)
    }

    /// The open project's tabs in sidebar order.
    private var order: [String] { model.sidebarOrder(model.selectedProjectID).map(\.id) }

    /// Two tabs of the open project that sit apart, so a pair has to move one.
    private func twoApart() -> (String, String) {
        let ids = order
        XCTAssertGreaterThanOrEqual(ids.count, 4)
        return (ids[0], ids[3])
    }

    func testPairMovesTheRightTabUnderTheLeftIntoItsGroup() throws {
        let (left, right) = twoApart()
        let group = model.tabs.first { $0.id == left }?.groupID
        XCTAssertTrue(actions.perform(.splitWith(left, right)))
        let ids = order
        let i = try XCTUnwrap(ids.firstIndex(of: left))
        XCTAssertEqual(ids[i + 1], right)
        XCTAssertEqual(model.tabs.first { $0.id == right }?.groupID, group)
        XCTAssertEqual(model.split(of: right), TabSplit(left: left, right: right))
        XCTAssertEqual(model.splits.count, 1)
    }

    func testUndoingAPairPutsTheTabBackAndPartsThem() throws {
        let (left, right) = twoApart()
        let before = order
        let group = model.tabs.first { $0.id == right }?.groupID
        actions.perform(.splitWith(left, right))
        XCTAssertTrue(model.canUndoMove(in: model.selectedProjectID))
        XCTAssertTrue(actions.perform(.moveUndo))
        XCTAssertEqual(order, before)
        XCTAssertEqual(model.tabs.first { $0.id == right }?.groupID, group)
        XCTAssertNil(model.split(of: left))
    }

    func testAPairNeedsTwoTabsOfOneProject() throws {
        let (left, _) = twoApart()
        XCTAssertFalse(actions.perform(.splitWith(left, left)))
        let elsewhere = try XCTUnwrap(model.tabs.first { $0.projectID != model.selectedProjectID })
        XCTAssertFalse(actions.perform(.splitWith(left, elsewhere.id)))
        XCTAssertFalse(actions.perform(.splitWith(left, "gone")))
        XCTAssertTrue(model.splits.isEmpty)
    }

    func testATabIsInOnePairAtMost() {
        let ids = order
        actions.perform(.splitWith(ids[0], ids[1]))
        actions.perform(.splitWith(ids[0], ids[2]))
        XCTAssertEqual(model.splits, [TabSplit(left: ids[0], right: ids[2])])
    }

    func testClosingOneSideLeavesTheOtherOpenOnItsOwn() {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        model.selectTab(right)
        model.closeTab(right)
        XCTAssertEqual(model.selectedTabID, left, "the other side stays open, as in Chrome")
        XCTAssertNil(model.split(of: left))
    }

    func testMovingOneSideAwayEndsThePair() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        let other = try XCTUnwrap(model.groups(in: model.selectedProjectID).first {
            $0.id != model.tabs.first { $0.id == left }?.groupID
        })
        XCTAssertTrue(actions.moveTab(right, toGroup: other.id))
        XCTAssertNil(model.split(of: left))
        XCTAssertTrue(actions.perform(.moveUndo))
        XCTAssertNil(model.split(of: left), "⌘Z puts the tab back but not the pair")
    }

    func testSeparateKeepsBothTabsOneUnderTheOther() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        XCTAssertTrue(actions.perform(.splitSeparate(right)))
        XCTAssertNil(model.split(of: left))
        let ids = order
        XCTAssertEqual(ids[try XCTUnwrap(ids.firstIndex(of: left)) + 1], right)
        XCTAssertFalse(actions.perform(.splitSeparate(right)))
    }

    func testSwapSidesSwapsTheRowsAndTheWidths() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        actions.setSplitShare(0.7, of: left)
        XCTAssertTrue(actions.perform(.splitSwap(left)))
        let pair = try XCTUnwrap(model.split(of: left))
        XCTAssertEqual(pair.left, right)
        XCTAssertEqual(pair.right, left)
        XCTAssertEqual(pair.share, 0.3, accuracy: 0.0001)
        let ids = order
        XCTAssertEqual(ids[try XCTUnwrap(ids.firstIndex(of: right)) + 1], left)
    }

    func testShareStaysInsideTheWindow() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        actions.setSplitShare(2, of: left)
        XCTAssertEqual(try XCTUnwrap(model.split(of: left)).share, 0.95, accuracy: 0.0001)
        XCTAssertEqual(MainPane.leftWidth(share: 0.95, total: 1000), 1000 - CGFloat(TabSplit.minSide))
        XCTAssertEqual(MainPane.leftWidth(share: 0.5, total: 400), 200, "a narrow canvas splits in half")
    }

    func testSidesByKeyAndShowOneSide() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        model.selectTab(right)
        XCTAssertFalse(actions.perform(.splitFocusRight), "already open")
        XCTAssertTrue(actions.perform(.splitFocusLeft))
        XCTAssertEqual(model.selectedTabID, left)
        XCTAssertTrue(actions.perform(.splitZoom(nil)))
        XCTAssertEqual(model.split(of: left)?.zoomed, true)
        XCTAssertTrue(actions.perform(.splitFocusRight))
        XCTAssertEqual(model.selectedTabID, right)
        XCTAssertEqual(model.split(of: left)?.zoomed, false, "the side you go to is on screen")
        XCTAssertTrue(actions.perform(.splitZoom(left)))
        XCTAssertEqual(model.selectedTabID, left, "the side asked for is the one that shows")
    }

    func testOutsideAPairTheSplitKeysDoNothing() {
        model.selectTab(order[0])
        XCTAssertFalse(actions.perform(.splitFocusLeft))
        XCTAssertFalse(actions.perform(.splitFocusRight))
        XCTAssertFalse(actions.perform(.splitZoom(nil)))
    }

    func testANewTabAfterTheLeftSideLandsAfterThePair() throws {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        let group = model.tabs.first { $0.id == left }?.groupID
        let new = try XCTUnwrap(actions.openLaunchedTab(title: "Terminal", kind: .shell, modelName: nil, branch: "main",
                                                         in: model.selectedProjectID, group: group, after: left))
        let ids = order
        let i = try XCTUnwrap(ids.firstIndex(of: left))
        XCTAssertEqual(ids[i + 1], right)
        XCTAssertEqual(ids[i + 2], new)
        XCTAssertNotNil(model.split(of: left), "never between the two sides")
    }

    func testResetEndsEveryPair() {
        let (left, right) = twoApart()
        actions.perform(.splitWith(left, right))
        model.reload(from: SampleWorkspace())
        XCTAssertTrue(model.splits.isEmpty)
    }

    func testSplitKeysAreOnTheShortcutsPage() {
        XCTAssertEqual(ShortcutCommand.splitBeside.defaultCombo, .cmd("d"))
        XCTAssertEqual(ShortcutCommand.showOneSide.defaultCombo, .cmd("return", shift: true))
        XCTAssertEqual(ShortcutCommand.leftSide.defaultCombo, .cmd("["))
        XCTAssertEqual(ShortcutCommand.rightSide.defaultCombo, .cmd("]"))
        XCTAssertEqual(ShortcutCommand.splitBeside.action, .splitNew)
        XCTAssertEqual(ShortcutKeys.keyCode("["), 33)
        XCTAssertEqual(ShortcutKeys.keyCode("]"), 30)
    }

    func testSplitActionsParseByName() throws {
        XCTAssertEqual(try CoralAction(name: "split.new"), .splitNew(nil))
        XCTAssertEqual(try CoralAction(name: "split.new", arguments: ["t1"]), .splitNew("t1"))
        XCTAssertEqual(try CoralAction(name: "split.with", arguments: ["a", "b"]), .splitWith("a", "b"))
        XCTAssertThrowsError(try CoralAction(name: "split.with", arguments: ["a"]))
    }
}
