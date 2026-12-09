import XCTest
@testable import CoralTerminal

/// R.5: a row's time moves, counts from the right moment, and says "ago" once the agent is done.
@MainActor
final class TabTimeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_794_000_000)

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// A sample window on a clock the test moves.
    private func model(at seconds: TimeInterval = 0) -> (WorkspaceModel, (TimeInterval) -> Void) {
        let model = WorkspaceModel(source: SampleWorkspace())
        var now = after(seconds)
        model.clock = { now }
        return (model, { now = self.after($0) })
    }

    private func tab(_ model: WorkspaceModel, _ id: String = "codex-1") throws -> TabItem {
        try XCTUnwrap(model.tabs.first { $0.id == id })
    }

    // MARK: Words

    func testWordsByStateAndLength() {
        func text(_ status: AgentStatus, _ seconds: TimeInterval) -> String {
            TabTime.text(status, since: start, now: after(seconds))
        }
        XCTAssertEqual([0, 59, 60, 599, 3599, 3600, 86_399, 86_400, 200_000].map { text(.working, $0) },
                       ["now", "now", "1m", "9m", "59m", "1h", "23h", "1d", "2d"])
        XCTAssertEqual(text(.needsYou, 240), "4m")
        XCTAssertEqual([20, 2100, 7200, 172_800].map { text(.done, $0) }, ["now", "35m ago", "2h ago", "2d ago"])
        // A moment ahead of the clock, or one that isn't a number, counts as now and never traps.
        XCTAssertEqual(text(.working, -500), "now")
        XCTAssertEqual(TabTime.short(.nan), "now")
        XCTAssertEqual(TabTime.short(.infinity), "now")
        XCTAssertEqual(TabTime.short(1e300), "100000d")
    }

    func testSpokenWords() {
        func spoken(_ status: AgentStatus, _ seconds: TimeInterval) -> String {
            TabTime.spoken(status, since: start, now: after(seconds))
        }
        XCTAssertEqual(spoken(.working, 20), "for under a minute")
        XCTAssertEqual(spoken(.working, 60), "for 1 minute")
        XCTAssertEqual(spoken(.needsYou, 240), "for 4 minutes")
        XCTAssertEqual(spoken(.working, 7300), "for 2 hours")
        XCTAssertEqual(spoken(.done, 20), "just now")
        XCTAssertEqual(spoken(.done, 2100), "35 minutes ago")
        XCTAssertEqual(spoken(.done, 90_000), "1 day ago")
    }

    func testNextChangeIsTheNextWholeStep() {
        func next(_ seconds: TimeInterval) -> TimeInterval {
            TabTime.nextChange(since: start, now: after(seconds)).timeIntervalSince(start)
        }
        XCTAssertEqual([0, 59.5, 60, 3599, 3600, 86_399, 86_400].map(next),
                       [60, 60, 120, 3600, 7200, 86_400, 172_800])
        XCTAssertEqual(next(-30), 60, "a moment ahead of the clock waits for its first minute")
    }

    // MARK: The link

    func testASinceGoesOnlyToTheStateItWasSentFor() {
        let tab = UUID(), other = UUID()
        var sinces = AgentSinces()
        // An older host says nothing.
        XCTAssertNil(sinces.take(seq: 4, session: tab))
        sinces.keep(seq: 5, session: tab, since: after(-900))
        XCTAssertNil(sinces.take(seq: 5, session: other), "another tab's state")
        XCTAssertEqual(sinces.take(seq: 5, session: tab), after(-900))
        XCTAssertNil(sinces.take(seq: 5, session: tab), "taken once")
        // One sent for a state that never came doesn't date the next one.
        sinces.keep(seq: 6, session: tab, since: after(-60))
        XCTAssertNil(sinces.take(seq: 7, session: tab))
        XCTAssertNil(sinces.take(seq: 6, session: tab), "and is gone")
        // States that never come don't pile up.
        for i in 0..<(AgentSinces.limit + 1) { sinces.keep(seq: UInt64(i), session: UUID(), since: start) }
        sinces.keep(seq: 9, session: tab, since: start)
        XCTAssertEqual(sinces.take(seq: 9, session: tab), start)
    }

    // MARK: The model

    func testAStateTheHostDatesCountsFromThatMoment() throws {
        let (model, _) = model(at: 3000)
        // Told at 50 minutes: the agent finished at 15, while the app was closed.
        model.setHostState(.done, of: "codex-1", since: after(900))
        XCTAssertEqual(try tab(model).time, "35m ago")
        XCTAssertEqual(try tab(model).spokenTime, "35 minutes ago")
        // A moment ahead of the clock is cut to now.
        model.setHostState(.working, of: "codex-1", since: after(9000))
        XCTAssertEqual(try tab(model).time, "now")
        XCTAssertEqual(try tab(model).since, after(3000))
    }

    func testWithoutADateAStateCountsFromWhenItWasHeard() throws {
        let (model, move) = model()
        model.setHostState(.done, of: "codex-1")
        XCTAssertEqual(try tab(model).time, "now")
        move(600)
        // The same state again keeps its moment.
        model.setHostState(.done, of: "codex-1")
        model.refreshTimes()
        XCTAssertEqual(try tab(model).time, "10m ago")
        model.setHostState(.idle, of: "codex-1")
        XCTAssertNil(try tab(model).time)
        XCTAssertNil(try tab(model).since)
    }

    func testAnAskInTheMiddleDoesntStartTheTurnAgain() throws {
        let (model, move) = model()
        model.setStatus(.idle, of: "codex-1")
        model.setStatus(.working, of: "codex-1")
        move(540)
        model.setStatus(.needsYou, of: "codex-1")
        XCTAssertEqual(try tab(model).time, "now", "how long it has waited")
        move(600)
        model.setStatus(.working, of: "codex-1")
        XCTAssertEqual(try tab(model).time, "10m", "from the turn's start")
        move(660)
        model.setStatus(.done, of: "codex-1")
        move(700)
        // A new turn starts its own count.
        model.setStatus(.working, of: "codex-1")
        XCTAssertEqual(try tab(model).since, after(700))
    }

    func testTheTimeMovesOnlyWhenItsWordsChange() throws {
        let (model, move) = model()
        model.setStatus(.idle, of: "codex-1")
        model.setStatus(.working, of: "codex-1")
        let first = try tab(model)
        move(59)
        model.refreshTimes()
        XCTAssertEqual(try tab(model), first, "still \"now\": the row isn't touched")
        move(61)
        model.refreshTimes()
        XCTAssertEqual(try tab(model).time, "1m")
        // A sample row has no moment: its own words stay.
        XCTAssertEqual(try tab(model, "claude-2").time, "40m ago")
        XCTAssertNil(try tab(model, "claude-2").since)
    }

    func testACardHoldsNeedsYouAndTheHostsDateComesBackAfterIt() throws {
        let (model, move) = model(at: 100)
        model.releaseHeldAsk = { _ in }
        let ask = UUID()
        let payload = try HeldAskCardTests.envelope("A1-claude-PermissionRequest.json")
        model.setHostState(.needsYou, of: "codex-1", since: after(40))
        model.putHeldAsk(id: ask, payload: payload, on: "codex-1")
        XCTAssertEqual(try tab(model).since, after(40), "the card keeps the host's moment")
        move(400)
        model.setHostState(.done, of: "codex-1", since: after(300))
        XCTAssertEqual(try tab(model).status, .needsYou)
        model.resolveHeldAsk(id: ask, state: .withdrawn)
        XCTAssertEqual(try tab(model).status, .done)
        XCTAssertEqual(try tab(model).since, after(300))
    }

    /// After a relaunch the host sends an open ask before the state it belongs to.
    func testACardThatCameFirstTakesTheHostsMoment() throws {
        let (model, _) = model(at: 4000)
        model.releaseHeldAsk = { _ in }
        model.putHeldAsk(id: UUID(), payload: try HeldAskCardTests.envelope("A1-claude-PermissionRequest.json"),
                         on: "codex-1")
        XCTAssertEqual(try tab(model).time, "now")
        model.setHostState(.needsYou, of: "codex-1", since: after(400))
        XCTAssertEqual(try tab(model).status, .needsYou)
        XCTAssertEqual(try tab(model).time, "1h", "it has waited since before the relaunch")
    }

    /// A host from before version 9 doesn't say when: a state heard behind a card counts from when it was heard, a
    /// state said again keeps its moment, and working after an ask still goes back to the turn's start.
    func testAnOlderHostsStatesCountFromWhenTheyWereHeard() throws {
        let (model, move) = model()
        model.releaseHeldAsk = { _ in }
        model.setHostState(.idle, of: "codex-1")
        model.setHostState(.working, of: "codex-1")
        move(300)
        model.setHostState(.needsYou, of: "codex-1")
        let ask = UUID()
        model.putHeldAsk(id: ask, payload: try HeldAskCardTests.envelope("A1-claude-PermissionRequest.json"),
                         on: "codex-1")
        move(360)
        model.setHostState(.working, of: "codex-1")
        XCTAssertEqual(try tab(model).status, .needsYou, "the card still shows")
        move(600)
        model.resolveHeldAsk(id: ask, state: .withdrawn)
        XCTAssertEqual(try tab(model).status, .working)
        XCTAssertEqual(try tab(model).since, after(0), "the turn's start")
        move(900)
        model.setHostState(.done, of: "codex-1")
        move(1200)
        // The host says it again after a reconnect.
        model.setHostState(.done, of: "codex-1")
        XCTAssertEqual(try tab(model).since, after(900))
    }

    /// A tab that started with its moment set (a new agent, a dated sample row) keeps its turn through an ask.
    func testAnAskDoesntStartANewAgentsTurnAgain() throws {
        let (model, move) = model(at: 50)
        let agent = try XCTUnwrap(model.startAgent(task: "ship it", kind: .codex, model: "GPT-5", newWorktree: false))
        move(50 + 540)
        model.setStatus(.needsYou, of: agent)
        move(50 + 600)
        model.setStatus(.working, of: agent)
        XCTAssertEqual(try tab(model, agent).since, after(50))
        XCTAssertEqual(try tab(model, agent).time, "10m")
    }

    func testCyclingStatesCountsDatedRowsFromTheChange() throws {
        let (model, move) = model()
        model.setHostState(.done, of: "codex-1", since: after(-2100))
        XCTAssertEqual(try tab(model).time, "35m ago")
        move(30)
        model.cycleAllStates()
        let cycled = try tab(model)
        XCTAssertEqual(cycled.time, cycled.status == .idle ? nil : "now")
        // A sample row keeps its own words whatever its state.
        XCTAssertNil(try tab(model, "claude-2").since)
    }

    func testANewAgentCountsFromItsStartAndAShellHasNoTime() throws {
        let (model, move) = model(at: 50)
        let agent = try XCTUnwrap(model.startAgent(task: "ship it", kind: .codex, model: "GPT-5", newWorktree: false))
        XCTAssertEqual(try tab(model, agent).since, after(50))
        XCTAssertEqual(try tab(model, agent).time, "now")
        move(50 + 125)
        model.refreshTimes()
        XCTAssertEqual(try tab(model, agent).time, "2m")
        // The agent leaves: the tab is a Terminal again.
        model.updateTab(agent) {
            $0.kind = .shell
            $0.status = .idle
        }
        XCTAssertNil(try tab(model, agent).time)
        XCTAssertNil(try tab(model, agent).since)
    }

    func testSampleRowsCanCountFromRealMoments() throws {
        let dated = SampleWorkspace.dated(SampleWorkspace(busy: false, many: false).snapshot().tabs, now: start)
        let codex = try XCTUnwrap(dated.first { $0.id == "codex-1" })
        XCTAssertEqual(codex.time, "9m")
        XCTAssertEqual(codex.since, after(-590))
        XCTAssertEqual(try XCTUnwrap(dated.first { $0.id == "claude-2" }).time, "40m ago")
        // A Terminal and an idle agent have no time to count.
        XCTAssertNil(try XCTUnwrap(dated.first { $0.id == "bench" }).since)
        XCTAssertEqual(TabTime.text(.working, since: after(-590), now: after(10)), "10m")
    }

    func testPickUpPutsTheMostRecentFirst() throws {
        let (model, _) = model(at: 10_000)
        // Done 2 minutes ago, against the sample's "12m ago", "40m ago" and "52m ago".
        model.setHostState(.done, of: "claude-2", since: after(10_000 - 120))
        XCTAssertEqual(model.pickUp(in: "core-api").map(\.id), ["claude-1", "codex-1", "claude-2"])
        XCTAssertEqual(WorkspaceModel.minutes("35m ago"), 35)
    }
}
