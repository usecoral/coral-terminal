import SwiftUI
import XCTest
@testable import CoralTerminal

@MainActor
final class TabMoveTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    private func ids(_ m: WorkspaceModel, _ group: String?, project: String = "data-pipeline") -> [String] {
        if let group { return m.tabs(inGroup: group).map(\.id) }
        return m.looseTabs(in: project).map(\.id)
    }

    private func groupIDs(_ m: WorkspaceModel, _ project: String = "core-api") -> [String] {
        m.groups(in: project).map(\.id)
    }

    func testMoveTabToAnotherGroupAtIndex() {
        let m = sample()
        XCTAssertTrue(m.moveTab("codex-1", toGroup: "release-2", at: 1))
        XCTAssertEqual(ids(m, "release-2"), ["claude-2", "codex-1", "codex-4"])
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "bench"])
        XCTAssertTrue(m.canUndoMove)
    }

    func testPinnedTabsLeadTheirList() {
        let m = sample()
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])
        m.togglePin("bench")
        XCTAssertEqual(ids(m, "search-speed"), ["bench", "claude-1", "codex-1"])
        m.togglePin("codex-1")
        XCTAssertEqual(ids(m, "search-speed"), ["bench", "codex-1", "claude-1"], "under the pinned one")
        m.togglePin("bench")
        XCTAssertEqual(ids(m, "search-speed"), ["codex-1", "bench", "claude-1"], "unpinned: right after the pinned")
        XCTAssertEqual(m.tabs(inGroup: "search-speed").map(\.pinned), [true, false, false])
    }

    func testReorderWithinAGroup() {
        var m = sample()
        XCTAssertTrue(m.moveTab("codex-1", toGroup: "search-speed", at: 0))
        XCTAssertEqual(ids(m, "search-speed"), ["codex-1", "claude-1", "bench"])
        m = sample()
        XCTAssertTrue(m.moveTab("bench", toGroup: "search-speed", at: 0))
        XCTAssertEqual(ids(m, "search-speed"), ["bench", "claude-1", "codex-1"])
        m = sample()
        XCTAssertTrue(m.moveTab("claude-1", toGroup: "search-speed", at: nil))
        XCTAssertEqual(ids(m, "search-speed"), ["codex-1", "bench", "claude-1"])
        m = sample()
        XCTAssertTrue(m.moveTab("claude-1", toGroup: "search-speed", at: 99))
        XCTAssertEqual(ids(m, "search-speed"), ["codex-1", "bench", "claude-1"])
    }

    func testMoveToWhereItAlreadyIsDoesNothing() {
        let m = sample()
        XCTAssertFalse(m.moveTab("codex-1", toGroup: "search-speed", at: 1, announce: .sidebar))
        XCTAssertFalse(m.canUndoMove)
        XCTAssertNil(m.toast)
    }

    func testMoveToAnotherProjectsGroupIsRefused() {
        let m = sample()
        XCTAssertFalse(m.moveTab("codex-1", toGroup: "staging"))
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])
        XCTAssertEqual(ids(m, "staging"), ["claude-3"])
        XCTAssertFalse(m.canUndoMove)
    }

    func testEmptyingAGroupRemovesItAndUndoBringsItBack() {
        let m = sample()
        XCTAssertTrue(m.moveTab("codex-2", toGroup: "release-2"))
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2"])
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2", "api-main"])
        XCTAssertEqual(ids(m, "api-main"), ["codex-2"])
        XCTAssertEqual(ids(m, "release-2"), ["claude-2", "codex-4"])
    }

    func testMovingIntoACollapsedGroupOpensIt() {
        let m = sample()
        m.toggleGroup("release-2")
        XCTAssertTrue(m.isCollapsed("release-2"))
        m.moveTab("codex-1", toGroup: "release-2")
        XCTAssertFalse(m.isCollapsed("release-2"))
    }

    func testOnlyAMoveToAnotherGroupIsAnnounced() {
        var m = sample()
        m.moveTab("codex-1", toGroup: "release-2", announce: .sidebar)
        XCTAssertEqual(m.toast?.text, "Moved to Release 2.0")
        XCTAssertEqual(m.toast?.action, "Undo")
        XCTAssertEqual(m.toast?.key, "⌘Z")
        XCTAssertEqual(m.toast?.place, .sidebar)
        XCTAssertEqual(m.toast?.undoesMove, true)

        m = sample()
        XCTAssertTrue(m.moveTab("codex-1", toGroup: "search-speed", at: 0, announce: .sidebar))
        XCTAssertNil(m.toast)

        m = sample()
        XCTAssertTrue(m.moveTab("claude-4", toGroup: nil, announce: .canvas))
        XCTAssertEqual(m.toast?.text, "Moved to data-pipeline")
        XCTAssertEqual(m.toast?.place, .canvas)
        XCTAssertTrue(m.groups(in: "data-pipeline").isEmpty)
        XCTAssertEqual(ids(m, nil), ["pipeline-shell", "claude-4"])
    }

    func testUndoKeepsOtherChanges() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        m.setStatus(.done, of: "codex-1")
        m.renameTab("codex-1", to: "X")
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])
        let tab = m.tabs.first { $0.id == "codex-1" }
        XCTAssertEqual(tab?.status, .done)
        XCTAssertEqual(tab?.title, "X")
    }

    func testUndoStepsBackInOrder() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        m.moveTab("bench", toGroup: "api-main")
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "bench"])
        XCTAssertTrue(ids(m, "release-2").contains("codex-1"))
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2", "api-main"])
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])
        XCTAssertEqual(ids(m, "release-2"), ["claude-2", "codex-4"])
        XCTAssertEqual(ids(m, "api-main"), ["codex-2"])
        XCTAssertFalse(m.undoMove())
    }

    func testUndoAfterTheMovedTabWasClosed() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        m.closeTab("codex-1")
        XCTAssertTrue(m.undoMove())
        XCTAssertFalse(m.tabs.contains { $0.id == "codex-1" })
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "bench"])
    }

    func testUndoDismissesOnlyAnUndoToast() {
        var m = sample()
        m.moveTab("codex-1", toGroup: "release-2", announce: .sidebar)
        XCTAssertNotNil(m.toast)
        m.undoMove()
        XCTAssertNil(m.toast)

        m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        m.showToast(Toast(text: "x"))
        m.undoMove()
        XCTAssertEqual(m.toast?.text, "x")
    }

    func testNewGroupHoldsTheTabAndStartsRenaming() throws {
        let m = sample()
        let id = try XCTUnwrap(m.newGroup(with: "codex-1"))
        XCTAssertEqual(groupIDs(m).last, id)
        let group = try XCTUnwrap(m.group(id))
        XCTAssertEqual(group.name, "New group")
        XCTAssertNotEqual(group.tint, .none)
        XCTAssertNotEqual(group.tint, .purple)
        XCTAssertNotEqual(group.tint, .green)
        XCTAssertEqual(ids(m, id), ["codex-1"])
        XCTAssertEqual(m.renamingGroupID, id)

        XCTAssertTrue(m.undoMove())
        XCTAssertNil(m.group(id))
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])
        XCTAssertNil(m.renamingGroupID)
        XCTAssertFalse(m.canUndoMove)
    }

    func testNewGroupWithTheOnlyTabOfAGroupUndoesInOneStep() throws {
        let m = sample()
        let id = try XCTUnwrap(m.newGroup(with: "codex-2"))
        XCTAssertNil(m.group("api-main"))
        XCTAssertTrue(m.undoMove())
        XCTAssertNotNil(m.group("api-main"))
        XCTAssertEqual(ids(m, "api-main"), ["codex-2"])
        XCTAssertNil(m.group(id))
    }

    func testMoveGroup() {
        var m = sample()
        XCTAssertTrue(m.moveGroup("api-main", to: 0))
        XCTAssertEqual(groupIDs(m), ["api-main", "search-speed", "release-2"])
        XCTAssertEqual(groupIDs(m, "web-app"), ["staging", "web-main"])

        m = sample()
        XCTAssertFalse(m.moveGroup("api-main", to: 99))
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2", "api-main"])

        m = sample()
        XCTAssertFalse(m.moveGroup("search-speed", to: 0))

        m = sample()
        XCTAssertTrue(m.moveGroup("search-speed", to: 2))
        XCTAssertEqual(groupIDs(m), ["release-2", "api-main", "search-speed"])
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2", "api-main"])
    }

    func testMoveSelectedTab() {
        var m = sample()
        m.selectTab("claude-1")
        XCTAssertFalse(m.moveSelectedTab(by: -1))
        XCTAssertTrue(m.moveSelectedTab(by: 1))
        XCTAssertEqual(ids(m, "search-speed"), ["codex-1", "claude-1", "bench"])

        m = sample()
        m.selectTab("bench")
        XCTAssertTrue(m.moveSelectedTab(by: 1, announce: .sidebar))
        XCTAssertEqual(ids(m, "release-2"), ["bench", "claude-2", "codex-4"])
        XCTAssertEqual(m.toast?.text, "Moved to Release 2.0")

        m = sample()
        m.selectTab("claude-2")
        XCTAssertTrue(m.moveSelectedTab(by: -1))
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench", "claude-2"])

        m = sample()
        m.selectTab("codex-2")
        XCTAssertFalse(m.moveSelectedTab(by: 1))

        m = sample()
        m.toggleGroup("release-2")
        m.selectTab("bench")
        XCTAssertTrue(m.moveSelectedTab(by: 1))
        XCTAssertFalse(m.isCollapsed("release-2"))

        // The loose tabs are the first section, above the groups.
        m = sample()
        m.selectTab("claude-4")
        XCTAssertFalse(m.moveSelectedTab(by: 1))
        XCTAssertTrue(m.moveSelectedTab(by: -1))
        XCTAssertEqual(ids(m, nil), ["pipeline-shell", "claude-4"])
        XCTAssertNil(m.group("nightly"))

        m = sample()
        m.selectTab("pipeline-shell")
        XCTAssertFalse(m.moveSelectedTab(by: -1))
        XCTAssertTrue(m.moveSelectedTab(by: 1))
        XCTAssertEqual(ids(m, "nightly"), ["pipeline-shell", "claude-4"])

        m = sample()
        m.setSidebarMode(.byState)
        m.selectTab("codex-1")
        XCTAssertFalse(m.moveSelectedTab(by: 1))
        XCTAssertEqual(ids(m, "search-speed"), ["claude-1", "codex-1", "bench"])

        m = sample()
        m.selectTab("codex-1")
        XCTAssertFalse(m.moveSelectedTab(by: 2))
    }

    func testGroupRename() {
        let m = sample()
        m.renameGroup("release-2", to: "  Hot  ")
        XCTAssertEqual(m.group("release-2")?.name, "Hot")
        XCTAssertNil(m.renamingGroupID)
        m.renameGroup("release-2", to: "   ")
        XCTAssertEqual(m.group("release-2")?.name, "Hot")
        m.beginGroupRename("release-2")
        XCTAssertEqual(m.renamingGroupID, "release-2")
        m.cancelGroupRename()
        XCTAssertNil(m.renamingGroupID)
        m.beginGroupRename("nope")
        XCTAssertNil(m.renamingGroupID)
    }

    func testReloadClearsUndo() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        XCTAssertTrue(m.canUndoMove)
        m.reload(from: SampleWorkspace())
        XCTAssertFalse(m.canUndoMove)
    }

    func testSetCollapsedIsIdempotent() {
        let m = sample()
        m.setCollapsed("release-2", true)
        m.setCollapsed("release-2", true)
        XCTAssertTrue(m.isCollapsed("release-2"))
        m.setCollapsed("release-2", false)
        XCTAssertFalse(m.isCollapsed("release-2"))
    }

    func testUndoIsCappedAtFiftySteps() {
        let m = sample()
        for i in 0..<60 {
            XCTAssertTrue(m.moveTab("codex-1", toGroup: "search-speed", at: i % 2 == 0 ? 0 : 1))
        }
        var undone = 0
        while m.undoMove() { undone += 1 }
        XCTAssertEqual(undone, 50)
    }

    func testUndoBelongsToTheProjectOfTheMove() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2")
        XCTAssertTrue(m.canUndoMove(in: "core-api"))
        XCTAssertFalse(m.canUndoMove(in: "web-app"))
        m.moveTab("web-dev", toGroup: "staging")
        XCTAssertTrue(m.canUndoMove(in: "web-app"))
        XCTAssertFalse(m.canUndoMove(in: "core-api"))
    }

    func testANewerMoveDismissesTheUndoToast() {
        let m = sample()
        m.moveTab("codex-1", toGroup: "release-2", announce: .sidebar)
        XCTAssertEqual(m.toast?.undoesMove, true)
        m.moveTab("claude-1", toGroup: "search-speed", at: 1)
        XCTAssertNil(m.toast)
        m.moveTab("bench", toGroup: "api-main", announce: .sidebar)
        XCTAssertEqual(m.toast?.text, "Moved to api · main")
    }

    /// The sidebar is too narrow for "Moved to Search speed" and the Undo pill on one line: the text wraps
    /// onto a second line rather than being cut ("Moved to…rch speed").
    func testSidebarToastWrapsInsteadOfCutting() throws {
        let toast = Toast(text: "Moved to Search speed", action: "Undo", key: "⌘Z", place: .sidebar, undoesMove: true)
        func height(wraps: Bool) throws -> CGFloat {
            let view = ToastView(toast: toast, wraps: wraps).frame(width: Sidebar.width - 8)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage)
            if wraps, let dir = ProcessInfo.processInfo.environment["CORAL_TOAST_SHOT"],
               let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("toast-search-speed.png"))
            }
            return image.size.height
        }
        XCTAssertGreaterThan(try height(wraps: true), try height(wraps: false) + 8)
    }

    func testUndoDoesNotBringBackAGroupWithNoTabs() {
        let m = sample()
        m.moveTab("codex-2", toGroup: "release-2")
        m.closeTab("codex-2")
        XCTAssertTrue(m.undoMove())
        XCTAssertEqual(groupIDs(m), ["search-speed", "release-2"])
    }
}
