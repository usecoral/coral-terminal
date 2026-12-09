import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The changes view on a window (U.6): how a tab shows its changes (pane, full width, window), the sidebar
/// folding for the pane and coming back, the keys, undo and redo with their toast and note, comments, and the
/// diff's rows. Built on hand-made change sets, so it never depends on the sample data.
@MainActor
final class ChangesIntegrationTests: XCTestCase {
    /// The defaults of the last `window()`.
    private var defaults = UserDefaults.standard
    /// This test's own defaults, so the panel choices never touch the app's; removed when the test ends.
    private func makeDefaults() throws -> UserDefaults {
        let suite = "ChangesIntegrationTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    // MARK: Hand-made changes

    private static func line(_ kind: DiffLine.Kind, _ old: Int?, _ new: Int?, _ text: String,
                             changed: [Range<Int>] = []) -> DiffLine {
        DiffLine(kind: kind, old: old, new: new, text: text, changed: changed)
    }

    static let first = Hunk(header: "Line 40 · export async function search()", lines: [
        line(.context, 40, 40, "export async function search(q: string) {"),
        line(.removed, 41, nil, "  const rows = await db.all(sql)"),
        line(.added, nil, 41, "  const rows = await cache.get(q) ?? await db.all(sql)", changed: [21..<43]),
        line(.added, nil, 42, "  stats.hits += rows.length"),
        line(.context, 42, 43, "  return rows"),
    ])

    static let second = Hunk(header: "Line 113 · function limit()", lines: [
        line(.context, 112, 113, "function limit(n: number) {"),
        line(.removed, 113, nil, "\treturn Math.min(n, 200)", changed: [20..<23]),
        line(.added, nil, 114, "\treturn Math.min(n, 500)", changed: [20..<23]),
        line(.context, 114, 115, "}"),
    ], author: ChangeAuthor(kind: .codex, name: "Codex 3", when: "turn 2 · 4 min ago"))

    static let gap = (44...111).map { line(.context, $0, $0 + 1, "  // unchanged \($0)") }

    static let query = ChangedFile(path: "src/search/query.ts", status: .modified,
                                   segments: [.hunk(first), .gap(gap), .hunk(second)])
    static let test = ChangedFile(path: "src/search/query.test.ts", status: .added, segments: [
        .hunk(Hunk(header: "Line 1 · new file", lines: [
            line(.added, nil, 1, "import { search } from './query'"),
            line(.added, nil, 2, "it('caps at 500', () => expect(limit(900)).toBe(500))"),
        ])),
    ])
    static let lock = ChangedFile(path: "package-lock.json", status: .modified, segments: [
        .hunk(Hunk(header: "Line 1", lines: [line(.added, nil, 1, "\"lockfileVersion\": 3")])),
    ], fold: .lockfile)
    static let logo = ChangedFile(path: "assets/logo.png", status: .modified, segments: [], fold: .binary("48 KB → 51 KB"))

    static func sets() -> [ChangeScope: ChangeSet] {
        [
            .thisTurn: ChangeSet(scope: .thisTurn, files: [query, test], tests: "41 passed after these changes"),
            .sinceLastLooked: ChangeSet(scope: .sinceLastLooked, files: []),
            .uncommitted: ChangeSet(scope: .uncommitted, files: [
                ChangedFile(path: query.path, status: .modified, segments: query.segments,
                            authors: [ChangeAuthor(kind: .codex, name: "Codex 3", when: nil), .you]),
                test, lock, logo,
            ]),
        ]
    }

    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    /// A window's UI with the panels' choices kept in this test's own defaults, the tab given hand-made changes.
    private func window(_ tabID: String = "codex-1", sidebarHidden: Bool = false) throws
        -> (WorkspaceUI, WorkspaceModel, TabItem, ChangesState) {
        let defaults = try makeDefaults()
        defaults.set(sidebarHidden, forKey: "CoralTerminalSidebarHidden")
        self.defaults = defaults
        let model = sample()
        let ui = WorkspaceUI(defaults: defaults)
        let tab = try XCTUnwrap(model.tabs.first { $0.id == tabID })
        let state = ChangesState(sets: Self.sets(), agentName: tab.agentName)
        ui.setChangesState(state, for: tab.id)
        return (ui, model, tab, state)
    }

    // MARK: Presentations and the sidebar

    func testTogglingOpensThePaneAndFoldsAWideSidebarWithoutRememberingIt() throws {
        let (ui, _, tab, _) = try window()
        XCTAssertFalse(ui.sidebarHidden)
        XCTAssertTrue(ui.sidebarWide)
        ui.toggleChanges(for: tab)
        XCTAssertEqual(ui.changesShown[tab.id], .pane)
        XCTAssertTrue(ui.sidebarHidden)
        XCTAssertFalse(ui.sidebarWide)
        XCTAssertFalse(defaults.bool(forKey: "CoralTerminalSidebarHidden"), "the fold is not the user's choice")
    }

    func testClosingThePaneBringsTheSidebarBack() throws {
        let (ui, _, tab, _) = try window()
        ui.toggleChanges(for: tab)
        ui.toggleChanges(for: tab)
        XCTAssertNil(ui.changesShown[tab.id])
        XCTAssertFalse(ui.sidebarHidden)
        XCTAssertTrue(ui.sidebarWide)
    }

    func testThePaneHidesTheInspectorUntilItCloses() throws {
        let (ui, _, tab, _) = try window()
        XCTAssertTrue(ui.inspectorShown)
        ui.toggleChanges(for: tab)
        XCTAssertFalse(ui.inspectorShown)
        XCTAssertFalse(defaults.bool(forKey: "CoralTerminalInspectorHidden"), "stepping aside is not the user's choice")
        ui.setChanges(.full, for: tab)
        XCTAssertFalse(ui.inspectorShown, "still aside at full width")
        ui.closeChanges(for: tab)
        XCTAssertTrue(ui.inspectorShown)
    }

    func testShowingTheInspectorBesideThePaneKeepsIt() throws {
        let (ui, _, tab, _) = try window()
        ui.toggleChanges(for: tab)
        ui.toggleInspector() // ⌥⌘0: the user wants it beside the changes
        XCTAssertTrue(ui.inspectorShown)
        ui.closeChanges(for: tab)
        XCTAssertTrue(ui.inspectorShown)
        ui.toggleChanges(for: tab) // opening again steps it aside again
        XCTAssertFalse(ui.inspectorShown)
    }

    func testChangesToastsKnowTheirTab() throws {
        let (ui, _, tab, state) = try window()
        var shown: Toast?
        ui.toastSink = { shown = $0 }
        state.toast(Toast(text: "Undid 1 change in query.ts", action: "Redo", key: "⌘Z"), nil)
        XCTAssertEqual(shown?.changesTab, tab.id, "it shows at the bottom of this tab's changes")
    }

    func testAWindowLeavesTheInspectorAlone() throws {
        let (ui, _, tab, _) = try window()
        ui.popOutChanges(for: tab)
        XCTAssertTrue(ui.inspectorShown)
        ui.changesWindowClosed(tab.id)
        XCTAssertTrue(ui.inspectorShown)
    }

    func testClosingAfterTheUserChangedTheSidebarLeavesIt() throws {
        let (ui, _, tab, _) = try window()
        ui.toggleChanges(for: tab)
        ui.toggleSidebar() // the user shows it again
        XCTAssertFalse(ui.sidebarHidden)
        ui.closeChanges(for: tab)
        XCTAssertFalse(ui.sidebarHidden, "closing doesn't fold it again")

        ui.toggleChanges(for: tab) // folds again: it was wide
        XCTAssertTrue(ui.sidebarHidden)
        ui.toggleSidebar()
        ui.toggleSidebar() // shown, then hidden by the user: their choice now
        ui.closeChanges(for: tab)
        XCTAssertTrue(ui.sidebarHidden, "a sidebar the user hid stays hidden")
    }

    func testAFoldedSidebarStaysFolded() throws {
        let (ui, _, tab, _) = try window(sidebarHidden: true)
        XCTAssertTrue(ui.sidebarHidden)
        ui.toggleChanges(for: tab)
        ui.closeChanges(for: tab)
        XCTAssertTrue(ui.sidebarHidden)
    }

    func testPoppingOutOpensTheWindowAndClosingItEndsThePresentation() throws {
        let (ui, _, tab, _) = try window()
        var calls: [(String, Bool)] = []
        ui.changesWindow = { calls.append(($0, $1)) }
        ui.toggleChanges(for: tab)
        ui.popOutChanges(for: tab)
        XCTAssertEqual(ui.changesShown[tab.id], .window)
        XCTAssertEqual(calls.map(\.0), [tab.id])
        XCTAssertEqual(calls.map(\.1), [true])
        XCTAssertFalse(ui.sidebarHidden, "the pane left the canvas: the sidebar comes back")

        ui.popOutChanges(for: tab) // asking again brings the same window forward
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.1, true)

        ui.changesWindowClosed(tab.id) // its red button
        XCTAssertNil(ui.changesShown[tab.id])
        XCTAssertEqual(calls.count, 2, "a window that closed itself isn't closed again")
    }

    func testTogglingWhileInAWindowClosesTheWindow() throws {
        let (ui, _, tab, _) = try window()
        var calls: [(String, Bool)] = []
        ui.changesWindow = { calls.append(($0, $1)) }
        ui.popOutChanges(for: tab)
        ui.toggleChanges(for: tab)
        XCTAssertNil(ui.changesShown[tab.id])
        XCTAssertEqual(calls.last?.1, false)
    }

    func testCollapsingMakesChangesFullWidthAndKeepsTheRememberedWidth() throws {
        let (ui, _, tab, _) = try window()
        ui.toggleChanges(for: tab)
        ui.setPaneWidth(520)
        let canvas: CGFloat = 1000
        let start = ChangesSplitMath.chatWidth(canvas: canvas, paneWidth: ui.paneWidth)
        let drag = ChangesSplitMath.drag(startChat: start, dx: -(start - ChangesSplitMath.chatMin) - 90, canvas: canvas)
        XCTAssertTrue(drag.collapsing)
        ui.setChanges(.full, for: tab) // what letting go does past the breakpoint
        XCTAssertEqual(ui.changesShown[tab.id], .full)
        XCTAssertEqual(ui.paneWidth, 520)
    }

    func testEscFromFullWidthGoesBackToThePane() throws {
        let (ui, _, tab, state) = try window()
        ui.setChanges(.full, for: tab)
        // The window's Esc: a comment box closes first, then B goes back beside the chat.
        state.startComment()
        let escape = { () -> Bool in
            if ui.changesShown[tab.id] == .full { ui.setChanges(.pane, for: tab) }
            return true
        }
        XCTAssertTrue(ChangesKeys.perform(.escape, state: state, escape: escape, send: {}))
        XCTAssertNil(state.draft)
        XCTAssertEqual(ui.changesShown[tab.id], .full)
        XCTAssertTrue(ChangesKeys.perform(.escape, state: state, escape: escape, send: {}))
        XCTAssertEqual(ui.changesShown[tab.id], .pane)
    }

    func testANarrowCanvasShowsFullWidthWithoutChangingTheStoredChoice() {
        XCTAssertEqual(ChangesPresentation.inTab(.pane, canvas: 1000), .pane)
        XCTAssertEqual(ChangesPresentation.inTab(.pane, canvas: 700), .full)
        XCTAssertEqual(ChangesPresentation.inTab(.full, canvas: 1200), .full)
        XCTAssertNil(ChangesPresentation.inTab(.window, canvas: 1200))
        XCTAssertNil(ChangesPresentation.inTab(nil, canvas: 1200))
    }

    func testTabsWithoutChangesTakeNoToggle() throws {
        let (ui, model, _, _) = try window()
        let shell = try XCTUnwrap(model.tabs.first { !$0.isAgent })
        XCTAssertNil(ui.changes(for: shell))
        ui.toggleChanges(for: shell)
        ui.popOutChanges(for: shell)
        XCTAssertNil(ui.changesShown[shell.id])

        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.id != "codex-1" })
        ui.setChangesState(nil, for: agent.id)
        XCTAssertNil(ui.changes(for: agent))
        ui.toggleChanges(for: agent)
        XCTAssertNil(ui.changesShown[agent.id])
        XCTAssertFalse(ui.sidebarHidden)
    }

    func testEachTabKeepsItsOwnPresentation() throws {
        let (ui, model, tab, _) = try window()
        let other = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.id != tab.id })
        ui.setChangesState(ChangesState(sets: Self.sets(), agentName: other.agentName), for: other.id)
        ui.toggleChanges(for: tab)
        ui.setChanges(.full, for: other)
        XCTAssertEqual(ui.changesShown[tab.id], .pane)
        XCTAssertEqual(ui.changesShown[other.id], .full)
        ui.closeChanges(for: tab)
        XCTAssertTrue(ui.sidebarHidden, "another tab still shows its changes on the canvas")
        ui.closeChanges(for: other)
        XCTAssertFalse(ui.sidebarHidden)
    }

    func testTheChipShowsThisTurnsCounts() throws {
        let (ui, _, tab, _) = try window()
        let counts = try XCTUnwrap(ui.changes(for: tab)?.session.sets[.thisTurn]?.counts)
        XCTAssertEqual(counts, "+5 \u{2212}2", "both files of the turn, not the first file's")
        XCTAssertEqual(counts, Self.sets()[.thisTurn]?.counts)
    }

    func testThePaneWidthIsRememberedAndForgotten() throws {
        let (ui, _, _, _) = try window()
        XCTAssertNil(ui.paneWidth)
        ui.setPaneWidth(ChangesSplitMath.paneWidth(canvas: 1000, chat: 400))
        XCTAssertEqual(ui.paneWidth, 599)
        XCTAssertEqual(ChangesSplitMath.chatWidth(canvas: 1000, paneWidth: ui.paneWidth), 400)
        ui.forgetPaneWidth()
        XCTAssertNil(ui.paneWidth)
    }

    // MARK: Keys

    func testTheKeyMap() {
        func command(_ code: UInt16, _ key: String, _ mods: NSEvent.ModifierFlags = []) -> ChangesKeys.Command? {
            ChangesKeys.command(keyCode: code, key: key, mods: mods)
        }
        XCTAssertEqual(command(38, "j"), .nextFile)
        XCTAssertEqual(command(40, "k"), .previousFile)
        XCTAssertEqual(command(45, "n"), .nextChange)
        XCTAssertEqual(command(35, "p"), .previousChange)
        XCTAssertEqual(command(8, "c"), .comment)
        XCTAssertEqual(command(32, "u"), .undo)
        XCTAssertEqual(command(9, "v"), .viewed)
        XCTAssertEqual(command(6, "z", .command), .redo)
        XCTAssertEqual(command(36, "\r", .command), .send)
        XCTAssertEqual(command(53, "\u{1b}"), .escape)
        XCTAssertNil(command(38, "j", .shift))
        XCTAssertNil(command(38, "j", .command))
        XCTAssertNil(command(2, "d", .option), "⌥D is the window's, not the pane's")
        XCTAssertNil(command(0, "a"))
    }

    func testFilesAndChangesMoveByKey() throws {
        let (_, _, _, state) = try window()
        XCTAssertEqual(state.session.selectedPath, Self.query.path)
        XCTAssertEqual(state.session.focused, ChangeRef(path: Self.query.path, hunk: 0))
        let before = state.scrollRequest
        _ = ChangesKeys.perform(.nextChange, state: state, escape: { false }, send: {})
        XCTAssertEqual(state.session.focused, ChangeRef(path: Self.query.path, hunk: 1))
        XCTAssertGreaterThan(state.scrollRequest, before)
        _ = ChangesKeys.perform(.nextChange, state: state, escape: { false }, send: {})
        XCTAssertEqual(state.session.focused?.path, Self.test.path, "N crosses into the next file")
        _ = ChangesKeys.perform(.previousFile, state: state, escape: { false }, send: {})
        XCTAssertEqual(state.session.selectedPath, Self.query.path)
        _ = ChangesKeys.perform(.viewed, state: state, escape: { false }, send: {})
        XCTAssertTrue(state.session.viewed.contains(Self.query.path))
        var sent = false
        _ = ChangesKeys.perform(.send, state: state, escape: { false }, send: { sent = true })
        XCTAssertTrue(sent)
    }

    func testFoldedFilesReachedByKeyShowTheirNote() throws {
        let (_, _, _, state) = try window()
        state.setScope(.uncommitted)
        state.moveFile(2)
        let lock = try XCTUnwrap(state.session.selectedFile)
        XCTAssertEqual(lock.path, Self.lock.path)
        XCTAssertFalse(state.isOpen(lock))
        state.openFolded(lock.path)
        XCTAssertTrue(state.isOpen(lock))
        state.moveFile(1)
        let logo = try XCTUnwrap(state.session.selectedFile)
        XCTAssertFalse(state.isOpen(logo), "a binary file never shows a diff")
        XCTAssertNil(state.session.focused)
        XCTAssertFalse(state.undoFocused())
        state.startComment()
        XCTAssertNil(state.draft)
    }

    // MARK: Undo, redo, notes

    func testUndoShowsARedoToastAndANoteAndRedoTakesBoth() throws {
        let (ui, model, tab, state) = try window()
        ui.toastSink = { model.showToast($0) }
        _ = tab
        state.moveChange(1) // the second hunk
        XCTAssertTrue(ChangesKeys.perform(.undo, state: state, escape: { false }, send: {}))
        XCTAssertEqual(model.toast?.text, "Undid 1 change in query.ts")
        XCTAssertEqual(model.toast?.action, "Redo")
        XCTAssertEqual(model.toast?.key, "⌘Z")
        XCTAssertEqual(state.notes.map(\.text), ["I undid query.ts lines 113 to 114."])
        XCTAssertEqual(state.session.selectedFile?.hunks.count, 1)
        XCTAssertEqual(state.session.current.counts, "+4 \u{2212}1")

        let redo = try XCTUnwrap(ui.toastAction(for: try XCTUnwrap(model.toast?.id)))
        redo()
        XCTAssertEqual(state.session.selectedFile?.hunks.count, 2)
        XCTAssertTrue(state.notes.isEmpty)
        XCTAssertFalse(ChangesKeys.perform(.redo, state: state, escape: { false }, send: {}), "nothing left to redo")
    }

    func testUndoWithNothingFocusedDoesNothing() throws {
        let (ui, model, _, state) = try window()
        ui.toastSink = { model.showToast($0) }
        state.setScope(.sinceLastLooked)
        XCTAssertNil(state.session.focused)
        XCTAssertTrue(ChangesKeys.perform(.undo, state: state, escape: { false }, send: {}))
        XCTAssertNil(model.toast)
        XCTAssertTrue(state.notes.isEmpty)
        state.moveChange(1)
        state.moveChange(-1)
        XCTAssertNil(state.session.focused)
    }

    func testUndoingEveryHunkLeavesTheFileWithZero() throws {
        let (_, _, _, state) = try window()
        XCTAssertTrue(state.undoFocused())
        XCTAssertTrue(state.undoFocused())
        let file = try XCTUnwrap(state.session.selectedFile)
        XCTAssertTrue(file.hunks.isEmpty)
        XCTAssertEqual(file.counts, "0")
        XCTAssertEqual(state.session.current.files.count, 2, "the row stays")
        XCTAssertFalse(state.undoFocused())
    }

    func testRedoAfterSwitchingScopeGoesBackToItsOwnScope() throws {
        let (_, _, _, state) = try window()
        XCTAssertTrue(state.undoFocused())
        state.setScope(.uncommitted)
        XCTAssertTrue(state.redo())
        XCTAssertEqual(state.session.scope, .uncommitted)
        XCTAssertEqual(state.session.sets[.thisTurn]?.files.first?.hunks.count, 2)
        // The rows still build for whatever file is open.
        let file = try XCTUnwrap(state.session.selectedFile)
        XCTAssertFalse(DiffRow.rows(for: file, layout: .unified, session: state.session, draft: nil).isEmpty)
    }

    func testRemovingANoteKeepsTheUndo() throws {
        let (_, _, _, state) = try window()
        state.undoFocused()
        let note = try XCTUnwrap(state.notes.first)
        state.removeNote(note.id)
        XCTAssertTrue(state.notes.isEmpty)
        XCTAssertEqual(state.session.undone.count, 1)
    }

    // MARK: Comments

    func testCommentingOnTheFocusedChangesFirstChangedLine() throws {
        let (_, _, _, state) = try window()
        XCTAssertTrue(ChangesKeys.perform(.comment, state: state, escape: { false }, send: {}))
        let draft = try XCTUnwrap(state.draft)
        XCTAssertEqual(draft.line.old, 41)
        XCTAssertEqual(draft.line.kind, .removed)
        state.draftText = "  Cap it at 500  "
        state.addComment()
        XCTAssertNil(state.draft)
        let comment = try XCTUnwrap(state.session.comments.first)
        XCTAssertEqual(comment.chip, "query.ts:41 · Cap it at 500")
        XCTAssertTrue(state.hasComment(path: Self.query.path, line: draft.line))
        XCTAssertFalse(state.hasComment(path: Self.query.path, line: Self.first.lines[2]),
                       "the added line 41 shares the number, not the comment")
        state.removeComment(comment.id)
        XCTAssertTrue(state.session.comments.isEmpty)
    }

    func testAnEmptyCommentAddsNothingAndEscCloses() throws {
        let (_, _, _, state) = try window()
        state.startComment(path: Self.query.path, line: Self.first.lines[2])
        state.addComment()
        XCTAssertTrue(state.session.comments.isEmpty)
        state.startComment()
        XCTAssertTrue(ChangesKeys.perform(.escape, state: state, escape: { XCTFail("the box closes first"); return false },
                                          send: {}))
        XCTAssertNil(state.draft)
    }

    // MARK: Rows

    func testUnifiedRowsFlattenHunksAndFoldGaps() throws {
        let (_, _, _, state) = try window()
        let rows = DiffRow.rows(for: Self.query, layout: .unified, session: state.session, draft: nil)
        // header + 5 lines, a folded gap, header + 4 lines
        XCTAssertEqual(rows.count, 12)
        guard case .gap(let count, let segment) = rows[6].kind else { return XCTFail("no gap") }
        XCTAssertEqual(count, 68)
        XCTAssertEqual(segment, 1)
        state.openGap(Self.query.path, segment: 1)
        let open = DiffRow.rows(for: Self.query, layout: .unified, session: state.session, draft: nil)
        XCTAssertEqual(open.count, 11 + 68)
        XCTAssertEqual(Set(open.map(\.id)).count, open.count, "ids are unique")
    }

    func testSplitRowsPairBeforeAndAfter() throws {
        let (_, _, _, state) = try window()
        let rows = DiffRow.rows(for: Self.query, layout: .split, session: state.session, draft: nil)
        // first hunk: context, (removed | added), (nothing | added), context
        let firstPairs = rows.prefix(5).compactMap { if case .pair(let p) = $0.kind { p } else { nil } }
        XCTAssertEqual(firstPairs.count, 4)
        XCTAssertEqual(firstPairs[1].left?.old, 41)
        XCTAssertEqual(firstPairs[1].right?.new, 41)
        XCTAssertNil(firstPairs[2].left)
    }

    func testTheCommentBoxSitsUnderItsLine() throws {
        let (_, _, _, state) = try window()
        let line = Self.second.lines[2]
        state.startComment(path: Self.query.path, line: line)
        let rows = DiffRow.rows(for: Self.query, layout: .unified, session: state.session, draft: state.draft)
        let i = try XCTUnwrap(rows.firstIndex { if case .comment = $0.kind { true } else { false } })
        guard case .line(let above) = rows[i - 1].kind else { return XCTFail("no line above the box") }
        XCTAssertEqual(above, line)
        let split = DiffRow.rows(for: Self.query, layout: .split, session: state.session, draft: state.draft)
        XCTAssertEqual(split.count { if case .comment = $0.kind { true } else { false } }, 1)
        let other = DiffRow.rows(for: Self.test, layout: .unified, session: state.session, draft: state.draft)
        XCTAssertFalse(other.contains { if case .comment = $0.kind { true } else { false } }, "only in its own file")
    }

    func testRowsKeepTheirIdsWhenAHunkAboveIsUndone() throws {
        let (_, _, _, state) = try window()
        let before = DiffRow.rows(for: Self.query, layout: .unified, session: state.session, draft: nil)
        let secondHeader = try XCTUnwrap(before.first { $0.hunk?.index == 1 }?.id)
        state.undoFocused()
        let file = try XCTUnwrap(state.session.selectedFile)
        let after = DiffRow.rows(for: file, layout: .unified, session: state.session, draft: nil)
        XCTAssertEqual(after.first?.id, secondHeader, "the hunk that stays keeps its rows")
        XCTAssertEqual(after.first?.hunk?.index, 0)
    }

    func testWordHighlightsSurviveTabs() {
        let line = Self.second.lines[1] // "\treturn Math.min(n, 200)", "200" changed
        let text = DiffCode.attributed(line)
        XCTAssertEqual(String(text.characters), "    return Math.min(n, 200)")
        let lit = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        XCTAssertEqual(lit, ["200"])
        XCTAssertEqual(DiffCode.displayCount("\tab"), 6)
    }

    func testAgentEditsFlashForASecond() async throws {
        let (_, _, _, state) = try window()
        let hunk = Hunk(header: "Line 190 · function warm()", lines: [
            DiffLine(kind: .added, old: nil, new: 190, text: "warm()"),
        ])
        state.agentEdited(Self.query.path, adding: hunk, in: .thisTurn)
        XCTAssertTrue(state.flashing.contains(ChangesState.key(hunk)))
        XCTAssertEqual(state.session.newHunks[Self.query.path], 1)
        let cleared = try await eventually(timeout: .seconds(3)) { state.flashing.isEmpty }
        XCTAssertTrue(cleared)
    }

    func testTheWindowBarSaysWhatGoesWithTheMessage() throws {
        let (_, _, _, state) = try window()
        state.startComment()
        state.draftText = "one"
        state.addComment()
        state.moveChange(1)
        state.startComment()
        state.draftText = "two"
        state.addComment()
        XCTAssertEqual(state.session.comments.count, 2)
        XCTAssertEqual(ChangesWindowBar.summary(state.session.comments), "2 comments on query.ts")
        XCTAssertEqual(ChangesWindowBar.summary([]), "")
        state.markAllViewed()
        XCTAssertEqual(state.session.viewed, [Self.query.path, Self.test.path])
    }

    // MARK: Pictures

    /// Where the picture tests write PNGs: `CORAL_TEST_SHOTS` (set `TEST_RUNNER_CORAL_TEST_SHOTS` for xcodebuild),
    /// whose parent must exist. Unset, they only check that each picture draws.
    static let shotsFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CORAL_TEST_SHOTS"] ?? "/nonexistent/shots")
    static var canWriteShots: Bool { FileManager.default.fileExists(atPath: shotsFolder.deletingLastPathComponent().path) }

    /// Renders the pane (light and dark, unified and split, with a comment box) for a look. Writes PNGs to
    /// the session's scratchpad when it exists; asserts only that each one draws.
    func testRenderThePane() throws {
        let model = sample()
        let tab = try XCTUnwrap(model.tabs.first { $0.id == "codex-1" })
        let shots = Self.shotsFolder
        let canWrite = Self.canWriteShots
        if canWrite { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }

        for dark in [false, true] {
            for layout in [ChangesLayout.unified, .split] {
                for comment in [false, true] where !(comment && layout == .split) {
                    let state = ChangesState(sets: Self.sets(), agentName: tab.agentName)
                    state.setLayout(layout)
                    if comment {
                        state.undoFocused() // a note waits; the first hunk is gone
                        state.startComment()
                        state.draftText = "Cap it at 500, not 200"
                        state.addComment()
                        state.startComment(path: Self.query.path, line: Self.second.lines[2])
                        state.draftText = "Keep the brace"
                    }
                    var working = tab
                    working.status = comment ? .working : .done
                    let view = ChangesPane(state: state, tab: working, onClose: {})
                        .frame(width: 900, height: 620)
                        .environment(\.changesStaticRender, true)
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let name = "changes-\(dark ? "dark" : "light")-\(layout.rawValue)\(comment ? "-comment" : "").png"
                    try render(view, dark: dark, to: canWrite ? shots.appending(path: name) : nil)
                }
            }
        }
    }

    /// The tab's canvas below the header in A (pane beside a stand-in chat) and B (full width with the strip),
    /// and the composer's chips.
    func testRenderTheSplitAndTheChips() throws {
        let (ui, _, tab, state) = try window()
        let shots = Self.shotsFolder
        let canWrite = Self.canWriteShots
        if canWrite { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        state.undoFocused()
        state.startComment()
        state.draftText = "Cap it at 500, not 200"
        state.addComment()
        for presentation in [ChangesPresentation.pane, .full] {
            ui.setChanges(presentation, for: tab)
            for dark in [false, true] {
                let view = ChangesSplit(tab: tab, ui: ui) {
                    VStack {
                        Spacer()
                        Text("Chat").font(.title).foregroundStyle(Theme.textTertiary)
                        Spacer()
                        ComposerChips(state: state).padding(16).floatingCard().padding(24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas)
                }
                .frame(width: 1040, height: 640)
                .background(Theme.canvas)
                .environment(\.changesStaticRender, true)
                .environment(\.colorScheme, dark ? .dark : .light)
                let name = "changes-\(presentation == .pane ? "A" : "B")-\(dark ? "dark" : "light").png"
                try render(view, dark: dark, to: canWrite ? shots.appending(path: name) : nil)
            }
        }
    }

    private func render(_ view: some View, dark: Bool, to url: URL?) throws {
        var image: NSImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            image = renderer.nsImage
        }
        let drawn = try XCTUnwrap(image)
        guard let url, let tiff = drawn.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try png.write(to: url)
    }
}
