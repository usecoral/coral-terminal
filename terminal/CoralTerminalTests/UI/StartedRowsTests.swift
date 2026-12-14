import XCTest
@testable import CoralTerminal

/// Agents start agents (docs/41 §4, lane P4): the sidebar's tree order, the row's line, the PR pill, the strip, the
/// hover lines and the stop sheet's words.
@MainActor
final class StartedRowsTests: XCTestCase {
    private func tab(_ id: String, kind: AgentKind = .claudeCode, group: String? = "g", by: String? = nil,
                     status: AgentStatus = .working, model: String? = "Opus", branch: String = "main",
                     name: String? = nil, title: String? = nil, task: String? = nil) -> TabItem {
        var item = TabItem(id: id, projectID: "p", groupID: group, title: title ?? "Tab \(id)", kind: kind,
                           agentName: name ?? "\(kind.displayName) \(id)", model: model, branch: branch, status: status,
                           detail: "", last: "", next: nil, lastSeen: "now")
        item.startedBy = by
        item.startedTask = task
        return item
    }

    private func line(_ tab: TabItem, _ members: [TabItem]?, _ all: [TabItem]? = nil) -> StartedRows.Line {
        StartedRows.line(for: tab, members: members, tabs: all ?? members ?? [tab], project: { _ in "p" })
    }

    // MARK: The person's own groups

    func testAPersonsGroupKeepsTodaysLine() {
        // No agent started anything here: the rows keep their branch line even though every member shares it.
        let members = [tab("a"), tab("b")]
        XCTAssertEqual(line(members[0], members), .plain)
    }

    // MARK: Tree

    func testLeadWithNoStartedTabsHasNoTree() {
        let tabs = [tab("a"), tab("b")]
        let placed = StartedRows.ordered(tabs)
        XCTAssertEqual(placed.map(\.id), ["a", "b"])
        XCTAssertTrue(placed.allSatisfy { $0.under == nil })
        XCTAssertTrue(StartedRows.trees(placed).isEmpty)
        XCTAssertTrue(StartedRows.chips(of: "a", in: tabs).isEmpty)
    }

    func testChildrenFollowTheirLeadAndOthersKeepTheirOrder() {
        let tabs = [tab("c1", by: "L"), tab("x"), tab("L"), tab("c2", by: "L"), tab("y")]
        let placed = StartedRows.ordered(tabs)
        XCTAssertEqual(placed.map(\.id), ["x", "L", "c1", "c2", "y"])
        XCTAssertEqual(placed.map(\.under), [nil, nil, "L", "L", nil])
        XCTAssertEqual(StartedRows.trees(placed).map(\.lead), ["L"])
        XCTAssertEqual(StartedRows.trees(placed).first?.children, ["c1", "c2"])
    }

    func testGrandchildrenSitUnderTheSameLeadOneLevel() {
        let tabs = [tab("L"), tab("c", by: "L"), tab("gc", by: "c")]
        let placed = StartedRows.ordered(tabs)
        XCTAssertEqual(placed.map(\.id), ["L", "c", "gc"])
        XCTAssertEqual(placed.map(\.under), [nil, "L", "L"])
        XCTAssertEqual(AgentTrees.tree(of: "L", in: tabs).map(\.id), ["c", "gc"])
    }

    func testChildMovedToAnotherGroupHasNoBranchButKeepsItsLink() {
        let all = [tab("L"), tab("c1", by: "L"), tab("c2", group: "other", by: "L")]
        let other = all.filter { $0.groupID == "other" }
        XCTAssertEqual(StartedRows.ordered(other).map(\.under), [nil])
        XCTAssertEqual(StartedRows.chips(of: "L", in: all).map(\.id), ["c1", "c2"])
    }

    func testTabWhoseLeadClosedIsDrawnPlain() {
        let tabs = [tab("c", by: "gone"), tab("x")]
        XCTAssertEqual(StartedRows.ordered(tabs).map(\.under), [nil, nil])
        XCTAssertNil(StartedRows.from(tabs[0], tabs: tabs))
    }

    func testTwoLeadsInOneGroupDrawTwoTrees() {
        let tabs = [tab("A"), tab("B"), tab("a1", by: "A"), tab("b1", by: "B")]
        let placed = StartedRows.ordered(tabs)
        XCTAssertEqual(placed.map(\.id), ["A", "a1", "B", "b1"])
        XCTAssertEqual(StartedRows.trees(placed).map(\.lead), ["A", "B"])
    }

    func testALoopInTheLinksEnds() {
        let tabs = [tab("a", by: "b"), tab("b", by: "a")]
        XCTAssertEqual(Set(StartedRows.ordered(tabs).map(\.id)), ["a", "b"])
        XCTAssertEqual(AgentTrees.tree(of: "a", in: tabs).map(\.id), ["b"])
    }

    // MARK: Row line

    func testTwoIdenticalTabsAreOneLine() {
        // An agent's group (b was started by a): rows drop what they share.
        let tabs = [tab("a", status: .done), tab("b", by: "a", status: .working)]
        XCTAssertEqual(line(tabs[0], tabs), .one)
        XCTAssertEqual(line(tabs[1], tabs), .one)
    }

    func testNeedsYouChildInAOneLineGroupKeepsTwoLines() {
        let tabs = [tab("a", status: .done), tab("b", by: "a", status: .needsYou, name: "Claude 9")]
        XCTAssertEqual(line(tabs[1], tabs), .words("Claude 9 · needs you"))
        XCTAssertEqual(line(tabs[0], tabs), .one)
    }

    func testOnlyWhatDiffersThenTheState() {
        let tabs = [tab("L", name: "Claude 4"), tab("c", kind: .codex, by: "L", status: .done, model: "gpt-5.5",
                                                     name: "Codex 2")]
        XCTAssertEqual(line(tabs[1], tabs), .words("Codex 2 · gpt-5.5 · done"))
        // The lead waits on nothing busy: its own state.
        XCTAssertEqual(line(tabs[0], tabs), .words("Claude 4 · Opus · working"))
    }

    func testLeadSaysWaitingOnItsBusyTree() {
        let tabs = [tab("L", name: "Claude 4"), tab("c1", by: "L"), tab("c2", by: "L", status: .needsYou),
                    tab("c3", by: "L", status: .done)]
        XCTAssertEqual(StartedRows.waiting(tabs[0], tabs: tabs), 2)
        // Nothing differs in the group, but the lead keeps its line.
        XCTAssertEqual(line(tabs[0], tabs), .words("Claude 4 · waiting on 2"))
        // A loose lead says it too.
        var loose = tabs[0]
        loose.groupID = nil
        XCTAssertEqual(line(loose, nil, tabs), .words("Claude 4 · waiting on 2"))
        // A lead at rest waits on nothing.
        var done = tabs[0]
        done.status = .done
        XCTAssertEqual(StartedRows.waiting(done, tabs: tabs), 0)
    }

    func testLooseTabsAndGroupsOfOneKeepTodaysLine() {
        let one = tab("a")
        XCTAssertEqual(line(one, nil), .plain)
        XCTAssertEqual(line(one, [one]), .plain)
    }

    func testAllListsSayFromTheLead() {
        let tabs = [tab("L", name: "Claude 4"), tab("c", by: "L")]
        XCTAssertEqual(StartedRows.from(tabs[1], tabs: tabs), "from Claude 4")
        XCTAssertNil(StartedRows.from(tabs[0], tabs: tabs))
        XCTAssertEqual(StartedRows.spokenStartedBy(tabs[1], tabs: tabs), "started by Claude 4")
    }

    // MARK: PR pill

    func testPRInTranscriptAndMarkShowsOnePill() {
        XCTAssertEqual(StartedRows.pill(found: 44437, markLabel: nil), 44437)
        XCTAssertNil(StartedRows.pill(found: 44437, markLabel: "PR #44437"))
        XCTAssertNil(StartedRows.pill(found: 44437, markLabel: "#44437"))
        XCTAssertEqual(StartedRows.pill(found: 44437, markLabel: "CI passing"), 44437)
        XCTAssertNil(StartedRows.pill(found: nil, markLabel: nil))
    }

    func testPRIsReadFromTheTranscriptTailOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("t.jsonl")
        let early = "https://github.com/acme/app/pull/11\n"
        let filler = String(repeating: "x", count: StartedPR.tailBytes)
        let late = "\nCreated https://github.com/acme/app/pull/42\n"
        try (early + filler + late).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(StartedPR.number(inTailOf: file.path), 42)
        try (early + filler).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(StartedPR.number(inTailOf: file.path))
    }

    // MARK: Strip

    func testStripShowsFiveThenMore() {
        let tabs = [tab("L")] + (1...7).map { tab("c\($0)", by: "L") }
        let chips = StartedRows.chips(of: "L", in: tabs)
        let shown = StartedRows.visible(chips)
        XCTAssertEqual(shown.shown.count, 5)
        XCTAssertEqual(shown.more, 2)
        XCTAssertEqual(StartedRows.visible(Array(chips.prefix(3))).more, 0)
    }

    func testChipWordsAndVoiceOver() {
        let tabs = [tab("L"), tab("c7", kind: .codex, by: "L", status: .done, name: "Codex 2"),
                    tab("c9", kind: .openCode, by: "L", status: .needsYou, name: "OpenCode 1")]
        let chips = StartedRows.chips(of: "L", in: tabs) { $0 == "c7" ? 44437 : nil }
        XCTAssertEqual(chips.map(\.text), ["Codex 2 · done · PR 44437", "OpenCode 1 · needs you"])
        XCTAssertEqual(StartedRows.spoken(chips),
                       "Started 2: Codex 2 done pull request 44437, OpenCode 1 needs you")
    }

    // MARK: Hover

    func testHoverSaysWhoStartedItWhenAndWhy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tabs = [tab("L", name: "Claude 4"), tab("c", by: "L", task: "Run the e2e suite")]
        let hover = StartedRows.hover(tabs[1], tabs: tabs, seen: now.addingTimeInterval(-240), remembered: nil, now: now)
        XCTAssertEqual(hover?.startedBy, "Started by Claude 4 · 4 min ago")
        XCTAssertEqual(hover?.task, "Task: \"Run the e2e suite\"")
        XCTAssertEqual(hover?.goesBack, "Its last reply goes back to Claude 4.")
        // No time seen: the time is left out.
        XCTAssertEqual(StartedRows.hover(tabs[1], tabs: tabs, seen: nil, remembered: nil, now: now)?.startedBy,
                       "Started by Claude 4")
        XCTAssertNil(StartedRows.hover(tabs[0], tabs: tabs, seen: nil, remembered: nil, now: now))
    }

    func testHoverForATabWhoseLeadClosed() {
        let child = tab("c", by: "gone")
        let now = Date()
        XCTAssertEqual(StartedRows.hover(child, tabs: [child], seen: nil, remembered: "Claude 4", now: now)?.startedBy,
                       "Started by Claude 4 (closed)")
        let unknown = StartedRows.hover(child, tabs: [child], seen: nil, remembered: nil, now: now)
        XCTAssertNil(unknown?.startedBy)
        XCTAssertNil(unknown?.goesBack)
    }

    // MARK: Stop sheet

    func testStopSheetWords() throws {
        let tabs = [tab("L", name: "Claude 4"),
                    tab("c7", by: "L", status: .done, title: "Review: security"),
                    tab("c8", by: "L", title: "Run e2e on Linux"),
                    tab("c9", by: "L", status: .needsYou, title: "Review: tests")]
        let ask = try XCTUnwrap(StartedRows.stopAsk(lead: tabs[0], tabs: tabs, closing: false))
        XCTAssertEqual(ask.title, "Stop Claude 4 and the 2 it started?")
        XCTAssertEqual(ask.message, "Run e2e on Linux and Review: tests are still working.")
        XCTAssertEqual(ask.only, "Only Claude 4")
        XCTAssertEqual(ask.all, "Stop all 3")
        XCTAssertEqual(ask.tree, ["c8", "c9"])
        XCTAssertFalse(ask.allIsDefault)
        // Nothing it started still works: no sheet.
        XCTAssertNil(StartedRows.stopAsk(lead: tabs[0], tabs: Array(tabs.prefix(2)), closing: false))
    }

    func testCloseSheetCoversTheWholeOpenTree() throws {
        let tabs = [tab("L", name: "Claude 4"),
                    tab("c7", by: "L", status: .done, title: "Review: security"),
                    tab("c8", by: "L", title: "Run e2e on Linux"),
                    tab("g1", by: "c7", status: .done, title: "Lint")]
        let busy = try XCTUnwrap(StartedRows.stopAsk(lead: tabs[0], tabs: tabs, closing: true))
        XCTAssertEqual(busy.title, "Close Claude 4 and the 3 it started?")
        XCTAssertEqual(busy.message, "Run e2e on Linux is still working. Closing stops it.")
        XCTAssertEqual(busy.all, "Close all 4")
        XCTAssertEqual(busy.tree, ["c7", "g1", "c8"])
        XCTAssertFalse(busy.allIsDefault)
        // All done: it still asks, and closing them all is the default.
        let done = try XCTUnwrap(StartedRows.stopAsk(lead: tabs[0], tabs: [tabs[0], tabs[1], tabs[3]], closing: true))
        XCTAssertEqual(done.message, "All 2 are done.")
        XCTAssertEqual(done.tree, ["c7", "g1"])
        XCTAssertTrue(done.allIsDefault)
        // Nothing it started is open: no sheet.
        XCTAssertNil(StartedRows.stopAsk(lead: tabs[0], tabs: [tabs[0]], closing: true))
    }

    // MARK: Live insert

    func testOnlyTabsStartedAfterTheFirstLookAreFresh() {
        let log = StartedLog()
        let now = Date()
        let old = tab("old", by: "L")
        XCTAssertFalse(log.isFresh("old", startedBy: "L", now: now))
        log.note([tab("L"), old], now: now)
        XCTAssertFalse(log.isFresh("old", startedBy: "L", now: now))
        XCTAssertNil(log.seen["old"])
        // Drawn before it is noted: fresh.
        XCTAssertTrue(log.isFresh("new", startedBy: "L", now: now))
        log.note([tab("L"), old, tab("new", by: "L")], now: now)
        XCTAssertTrue(log.isFresh("new", startedBy: "L", now: now.addingTimeInterval(1)))
        XCTAssertFalse(log.isFresh("new", startedBy: "L", now: now.addingTimeInterval(2)))
        XCTAssertEqual(log.leadNames["new"], "Claude Code L")
        XCTAssertFalse(log.isFresh("plain", startedBy: nil, now: now))
    }
}
