import XCTest
@testable import CoralTerminal

@MainActor
final class ChangesModelTests: XCTestCase {
    // MARK: Builders

    private func ctx(_ n: Int, _ text: String = "c") -> DiffLine { DiffLine(kind: .context, old: n, new: n, text: text) }
    private func add(_ n: Int, _ text: String = "a") -> DiffLine { DiffLine(kind: .added, old: nil, new: n, text: text) }
    private func del(_ n: Int, _ text: String = "r") -> DiffLine { DiffLine(kind: .removed, old: n, new: nil, text: text) }

    private func hunk(_ header: String, _ lines: [DiffLine]) -> Hunk { Hunk(header: header, lines: lines, author: nil) }

    private func file(_ path: String, _ segments: [FileSegment]) -> ChangedFile {
        ChangedFile(path: path, status: .modified, segments: segments)
    }

    /// File A with two hunks, file B with one.
    private func twoFileSet() -> [ChangeScope: ChangeSet] {
        let a = file("A", [.hunk(hunk("a0", [ctx(1), add(2)])), .gap([ctx(3), ctx(4)]), .hunk(hunk("a1", [add(5), ctx(6)]))])
        let b = file("B", [.hunk(hunk("b0", [del(1), add(1)]))])
        return [.thisTurn: ChangeSet(scope: .thisTurn, files: [a, b], tests: nil),
                .uncommitted: ChangeSet(scope: .uncommitted, files: [], tests: nil)]
    }

    // MARK: 1. Counts

    func testCounts() {
        XCTAssertEqual(ChangeSet.counts(added: 0, removed: 0), "0")
        XCTAssertEqual(ChangeSet.counts(added: 9, removed: 0), "+9")
        XCTAssertEqual(ChangeSet.counts(added: 0, removed: 58), "\u{2212}58")
        XCTAssertEqual(ChangeSet.counts(added: 38, removed: 12), "+38 \u{2212}12")
    }

    // MARK: 2. Split rows

    private func pairs(_ lines: [DiffLine]) -> [[String?]] {
        hunk("h", lines).splitRows.map { [$0.left?.text, $0.right?.text] }
    }

    func testSplitRows() {
        XCTAssertEqual(pairs([ctx(1, "a"), del(2, "b"), del(3, "c"), add(2, "d"), ctx(4, "e")]),
                       [["a", "a"], ["b", "d"], ["c", nil], ["e", "e"]])
        XCTAssertEqual(pairs([add(1, "x"), add(2, "y")]), [[nil, "x"], [nil, "y"]])
        XCTAssertEqual(pairs([del(1, "a"), add(1, "b"), add(2, "c"), del(2, "d")]),
                       [["a", "b"], [nil, "c"], ["d", nil]])
    }

    // MARK: 3. Tidy

    func testTidyDropsEdgeGapsAndMergesNeighbours() {
        let h = hunk("h", [add(1)])
        let tidied = ChangesSession.tidy([.gap([ctx(1)]), .hunk(h), .gap([ctx(2)]), .gap([ctx(3), ctx(4)]), .hunk(h), .gap([ctx(9)])])
        XCTAssertEqual(tidied, [.hunk(h), .gap([ctx(2), ctx(3), ctx(4)]), .hunk(h)])
    }

    // MARK: 4. Navigation

    func testNavigation() {
        var s = ChangesSession(sets: twoFileSet())
        XCTAssertEqual(s.selectedPath, "A")
        XCTAssertEqual(s.focused, ChangeRef(path: "A", hunk: 0))
        s.moveFile(1)
        XCTAssertEqual(s.selectedPath, "B")
        s.moveFile(1)
        XCTAssertEqual(s.selectedPath, "B")
        s.moveFile(-5)
        XCTAssertEqual(s.selectedPath, "A")

        s.moveChange(1)
        XCTAssertEqual(s.focused, ChangeRef(path: "A", hunk: 1))
        s.moveChange(1)
        XCTAssertEqual(s.focused, ChangeRef(path: "B", hunk: 0))
        XCTAssertEqual(s.selectedPath, "B")
        s.moveChange(1)
        XCTAssertEqual(s.focused, ChangeRef(path: "B", hunk: 0))
        s.moveChange(-1)
        XCTAssertEqual(s.focused, ChangeRef(path: "A", hunk: 1))
        XCTAssertEqual(s.selectedPath, "A")

        s.setScope(.uncommitted)
        XCTAssertNil(s.selectedPath)
        XCTAssertNil(s.focused)
    }

    // MARK: 5. Viewed

    func testViewedAndAgentEdit() {
        var s = ChangesSession(sets: twoFileSet())
        s.toggleViewed("A")
        XCTAssertTrue(s.viewed.contains("A"))
        s.toggleViewed("A")
        XCTAssertFalse(s.viewed.contains("A"))

        s.toggleViewed("A")
        s.agentEdited("A", adding: hunk("new", [add(20)]), in: .thisTurn)
        XCTAssertFalse(s.viewed.contains("A"))
        XCTAssertTrue(s.changedSinceViewed.contains("A"))
        XCTAssertEqual(s.newHunks["A"], 1)

        s.toggleViewed("A")
        XCTAssertTrue(s.viewed.contains("A"))
        XCTAssertFalse(s.changedSinceViewed.contains("A"))
        XCTAssertNil(s.newHunks["A"])
    }

    // MARK: 6. Undo and redo

    func testUndoRedo() throws {
        let h0 = hunk("h0", [ctx(1), add(2)])
        let h1 = hunk("h1", [add(9), ctx(10)])
        let original = file("A", [.hunk(h0), .gap([ctx(3), ctx(4)]), .hunk(h1)])
        var s = ChangesSession(sets: [.thisTurn: ChangeSet(scope: .thisTurn, files: [original], tests: nil)])

        let done = try XCTUnwrap(s.undo(ChangeRef(path: "A", hunk: 1)))
        XCTAssertEqual(done.hunk, h1)
        XCTAssertEqual(s.current.files[0].segments, [.hunk(h0)])
        XCTAssertEqual(s.focused, ChangeRef(path: "A", hunk: 0))
        XCTAssertEqual(s.undone.count, 1)

        let redone = try XCTUnwrap(s.redo())
        XCTAssertEqual(redone.hunk, h1)
        XCTAssertEqual(s.current.files[0].segments.last, .hunk(h1))
        XCTAssertEqual(s.current.files[0].hunks, [h0, h1])
        XCTAssertEqual(s.focused, ChangeRef(path: "A", hunk: 1))
        XCTAssertTrue(s.undone.isEmpty)
        XCTAssertNil(s.redo())
    }

    // MARK: 7. Undo note

    func testUndoNote() {
        let path = "src/search/query.ts"
        let range = ChangesSession.Undone(scope: .thisTurn, path: path, segment: 0, hunk: hunk("h", [
            ctx(112), del(113), DiffLine(kind: .added, old: nil, new: 114, text: "x"), ctx(115)]))
        XCTAssertEqual(ChangesSession.undoNote(range), "I undid query.ts lines 113 to 114.")
        let single = ChangesSession.Undone(scope: .thisTurn, path: path, segment: 0, hunk: hunk("h", [ctx(6), add(7)]))
        XCTAssertEqual(ChangesSession.undoNote(single), "I undid query.ts line 7.")
    }

    // MARK: 8. Comments

    func testComments() throws {
        var s = ChangesSession(sets: twoFileSet())
        s.addComment(path: "src/search/query.ts", line: 45, text: "  Cap it at 500 \n")
        s.addComment(path: "A", line: 1, text: "")
        s.addComment(path: "A", line: 1, text: "  \n\t ")
        XCTAssertEqual(s.comments.count, 1)
        let comment = try XCTUnwrap(s.comments.first)
        XCTAssertEqual(comment.text, "Cap it at 500")
        XCTAssertEqual(comment.chip, "query.ts:45 \u{00B7} Cap it at 500")
        s.removeComment(comment.id)
        XCTAssertTrue(s.comments.isEmpty)
    }

    // MARK: 9. Split math

    func testSplitMath() {
        XCTAssertEqual(ChangesSplitMath.chatWidth(canvas: 1242, paneWidth: nil), 470)
        XCTAssertEqual(ChangesSplitMath.chatWidth(canvas: 700, paneWidth: nil), 360)
        XCTAssertEqual(ChangesSplitMath.chatWidth(canvas: 1242, paneWidth: 1000), 360)
        XCTAssertEqual(ChangesSplitMath.chatWidth(canvas: 1242, paneWidth: 300), 1242 - 420 - 1)
        XCTAssertFalse(ChangesSplitMath.fits(canvas: 780))
        XCTAssertTrue(ChangesSplitMath.fits(canvas: 781))

        XCTAssertEqual(ChangesSplitMath.drag(startChat: 470, dx: -100, canvas: 1242), .init(chat: 370, collapsing: false))
        XCTAssertEqual(ChangesSplitMath.drag(startChat: 470, dx: -190, canvas: 1242), .init(chat: 360, collapsing: true))
        XCTAssertEqual(ChangesSplitMath.drag(startChat: 470, dx: -189, canvas: 1242), .init(chat: 360, collapsing: false))
        XCTAssertEqual(ChangesSplitMath.drag(startChat: 470, dx: 900, canvas: 1242), .init(chat: 1242 - 420 - 1, collapsing: false))
    }

    // MARK: 10. Sample consistency

    private let tabs = ["claude-1", "codex-1", "codex-2"]

    /// Walks a file's segments in order and checks every line's numbers.
    private func assertNumbering(_ file: ChangedFile, extra: [Hunk] = [], line: UInt = #line) {
        var lastOld = 0
        var lastNew = 0
        var segments = file.segments
        segments += extra.map { .hunk($0) }
        for segment in segments {
            let lines: [DiffLine]
            switch segment {
            case .hunk(let h): lines = h.lines
            case .gap(let l): lines = l
            }
            for l in lines {
                switch l.kind {
                case .context: XCTAssertTrue(l.old != nil && l.new != nil, "\(file.path) context", line: line)
                case .added: XCTAssertTrue(l.old == nil && l.new != nil, "\(file.path) added", line: line)
                case .removed: XCTAssertTrue(l.old != nil && l.new == nil, "\(file.path) removed", line: line)
                }
                if let o = l.old {
                    XCTAssertGreaterThan(o, lastOld, "\(file.path) old \(o)", line: line)
                    lastOld = o
                }
                if let n = l.new {
                    XCTAssertGreaterThan(n, lastNew, "\(file.path) new \(n)", line: line)
                    lastNew = n
                }
                for r in l.changed {
                    XCTAssertTrue(r.lowerBound >= 0 && r.upperBound <= l.text.count, "\(file.path) highlight", line: line)
                }
            }
        }
    }

    func testSampleScopesPresentAndKeyed() throws {
        for tab in tabs {
            let sets = try XCTUnwrap(SampleChanges.sets(for: tab), tab)
            XCTAssertEqual(Set(sets.keys), Set(ChangeScope.allCases), tab)
            for (scope, set) in sets { XCTAssertEqual(set.scope, scope, tab) }
        }
        XCTAssertNil(SampleChanges.sets(for: "bench"))
        XCTAssertNil(SampleChanges.nextEdit(for: "bench"))
    }

    func testSampleThisTurnMatchesInspector() throws {
        let inspectors = SampleWorkspace().snapshot().inspectors
        for tab in tabs {
            let turn = try XCTUnwrap(SampleChanges.sets(for: tab)?[.thisTurn], tab)
            let rows = try XCTUnwrap(inspectors[tab], tab).changes
            XCTAssertEqual(turn.files.map(\.name), rows.map(\.label), tab)
            XCTAssertEqual(turn.files.map(\.counts), rows.map(\.value), tab)
            XCTAssertNotNil(turn.tests, tab)
        }
    }

    func testSampleLineNumbering() throws {
        for tab in tabs {
            let sets = try XCTUnwrap(SampleChanges.sets(for: tab), tab)
            for set in sets.values { for file in set.files { assertNumbering(file) } }
        }
    }

    func testSampleAuthorsOnlyWhereWritersMatter() throws {
        for tab in tabs {
            let sets = try XCTUnwrap(SampleChanges.sets(for: tab), tab)
            for scope in [ChangeScope.thisTurn, .sinceLastLooked] {
                for file in sets[scope]!.files {
                    XCTAssertTrue(file.authors.isEmpty, "\(tab) \(scope) \(file.path)")
                    XCTAssertTrue(file.hunks.allSatisfy { $0.author == nil }, "\(tab) \(scope) \(file.path)")
                }
            }
        }
    }

    func testSampleClaudeUncommittedVariety() throws {
        let files = try XCTUnwrap(SampleChanges.sets(for: "claude-1")?[.uncommitted]).files
        let large = try XCTUnwrap(files.first { $0.fold == .large })
        XCTAssertGreaterThan(large.added + large.removed, ChangedFile.largeLines)
        XCTAssertTrue(files.contains { $0.fold == .lockfile })
        let binary = try XCTUnwrap(files.first { if case .binary = $0.fold { true } else { false } })
        XCTAssertTrue(binary.segments.isEmpty)
        XCTAssertTrue(files.contains { Set($0.hunks.compactMap(\.author)).count == 2 })
        let branch = try XCTUnwrap(SampleChanges.sets(for: "claude-1")?[.branch]).files
        XCTAssertEqual(branch.count, files.count + 1)
        XCTAssertEqual(branch.last?.path, "docs/search.md")
    }

    func testSampleNextEdit() throws {
        for tab in tabs {
            let edit = try XCTUnwrap(SampleChanges.nextEdit(for: tab), tab)
            let turn = try XCTUnwrap(SampleChanges.sets(for: tab)?[.thisTurn], tab)
            let target = try XCTUnwrap(turn.files.first { $0.path == edit.path }, tab)
            assertNumbering(target, extra: [edit.hunk])
            XCTAssertGreaterThan(edit.hunk.added, 0, tab)
        }
    }
}
