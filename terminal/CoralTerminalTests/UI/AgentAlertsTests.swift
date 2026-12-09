import XCTest
@testable import CoralTerminal

/// T3.1 alerts: the decision, once-only receipts, the content, the Dock badge text and the journal. Nothing here posts
/// a real notification: the poster is a closure that records.
@MainActor
final class AgentAlertsTests: XCTestCase {
    private var posted: [AgentAlertContent] = []

    private func make() throws -> (AgentAlerts, TerminalDatabase, WorkspaceModel) {
        let db = try TerminalDatabase.inMemory()
        let alerts = AgentAlerts()
        alerts.settings = TerminalSettings(database: try TerminalDatabase.inMemory())
        alerts.databaseOverride = db
        alerts.isAppActive = { false }
        alerts.poster = { [unowned self] in posted.append($0) }
        alerts.quiet = { false }
        posted = []
        let model = WorkspaceModel(source: SampleWorkspace())
        model.sendHeldAnswer = { _, _ in UUID() }
        return (alerts, db, model)
    }

    func testDecisionForEveryCombination() {
        for needs in [false, true] { for fin in [false, true] { for away in [false, true] { for active in [false, true] {
            let s = (needsYou: needs, finished: fin, onlyWhenAway: away)
            let blocked = away && active
            XCTAssertEqual(AgentAlerts.alert(kind: .needsYou, settings: s, appActive: active), needs && !blocked)
            XCTAssertEqual(AgentAlerts.alert(kind: .finished, settings: s, appActive: active), fin && !blocked)
        } } } }
    }

    func testSameKeyPostsOnce() throws {
        let (alerts, _, model) = try make()
        alerts.consider(.finished, key: "done:x·1", tab: "codex-1", model: model)
        alerts.consider(.finished, key: "done:x·1", tab: "codex-1", model: model)
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(posted.first?.playsSound, false)
        XCTAssertFalse(posted[0].title.contains("\u{2014}") || posted[0].title.contains("\u{2013}"))
    }

    func testSettingsOffOrActiveAppPostsNothing() throws {
        let (alerts, _, model) = try make()
        alerts.settings.notifyFinished = false
        alerts.consider(.finished, key: "a", tab: "codex-1", model: model)
        alerts.isAppActive = { true }
        alerts.consider(.needsYou, key: "b", tab: "codex-1", model: model)
        XCTAssertTrue(posted.isEmpty)
    }

    /// A quiet Debug run (`-CoralTerminalQuiet 1`, or `-CoralTerminalBackground 1`): nothing is posted, no sound
    /// plays and no receipt is used, so the same event still alerts once the run is not quiet.
    func testAQuietRunPostsNothing() throws {
        let (alerts, _, model) = try make()
        var sounds: [String] = []
        alerts.playSound = { sounds.append($0) }
        alerts.quiet = { true }
        alerts.consider(.needsYou, key: "q", tab: "claude-1", model: model)
        alerts.consider(.finished, key: "r", tab: "codex-1", model: model)
        XCTAssertTrue(posted.isEmpty)
        XCTAssertTrue(sounds.isEmpty)
        alerts.quiet = { false }
        alerts.consider(.finished, key: "r", tab: "codex-1", model: model)
        XCTAssertEqual(posted.count, 1)
        // Either switch makes a run quiet; a dev build started for captures passes the background one.
        XCTAssertTrue(QuietRun.says { $0 == "CoralTerminalQuiet" ? 1 : nil })
        XCTAssertTrue(QuietRun.says { $0 == "CoralTerminalBackground" ? 1 : nil })
        XCTAssertFalse(QuietRun.says { $0 == "CoralTerminalQuiet" ? 0 : nil })
        XCTAssertFalse(QuietRun.says { _ in nil })
    }

    /// The host sends needs you just before the ask it holds: one alert, after the card is up, naming what it asks.
    func testNeedsYouThenItsAskPostsOnceWithTheCardsLine() async throws {
        let (alerts, _, model) = try make()
        alerts.agentState(AgentAlerts.event(seq: 5, session: UUID(), state: 2, agent: 1)!, tab: "codex-1", model: model)
        model.putHeldAsk(id: UUID(), payload: try HeldAskCardTests.envelope("A1-claude-PermissionRequest.json"), on: "codex-1")
        let got = try await eventually { !self.posted.isEmpty }
        XCTAssertTrue(got)
        // lint: allow sleep-then-assert: proves no second alert follows, which only waiting can show
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(posted[0].body, model.asks["codex-1"]?.content.summary)
        XCTAssertTrue(posted[0].playsSound)
    }

    func testNeedsYouStateWithoutCardUsesTabTitle() async throws {
        let (alerts, _, model) = try make()
        alerts.agentState(AgentAlerts.event(seq: 5, session: UUID(), state: 2, agent: 2)!,
                          tab: "codex-1", model: model)
        let got = try await eventually { !self.posted.isEmpty }
        XCTAssertTrue(got)
        // lint: allow sleep-then-assert: proves no second alert follows, which only waiting can show
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(posted[0].body, model.tabs.first { $0.id == "codex-1" }?.title)
        XCTAssertEqual(posted[0].tab, "codex-1")
    }

    /// An agent asking again and again alerts once per tab every 10 s; another tab still alerts.
    func testNeedsYouAlertsAreSpacedPerTab() throws {
        let (alerts, _, model) = try make()
        var clock = ContinuousClock.now
        alerts.now = { clock }
        alerts.consider(.needsYou, key: "n1", tab: "codex-1", model: model)
        clock += .seconds(3)
        alerts.consider(.needsYou, key: "n2", tab: "codex-1", model: model)
        let other = try XCTUnwrap(model.tabs.first { $0.id != "codex-1" && $0.isAgent }?.id)
        alerts.consider(.needsYou, key: "n3", tab: other, model: model)
        XCTAssertEqual(posted.map(\.tab), ["codex-1", other])
        clock += AgentAlerts.needsYouGap
        alerts.consider(.needsYou, key: "n4", tab: "codex-1", model: model)
        XCTAssertEqual(posted.count, 3)
        alerts.consider(.finished, key: "d1", tab: "codex-1", model: model)
        XCTAssertEqual(posted.count, 4, "finished isn't spaced")
    }

    func testBadgeText() {
        XCTAssertNil(AgentAlerts.badgeText(count: 0, enabled: true))
        XCTAssertEqual(AgentAlerts.badgeText(count: 3, enabled: true), "3")
        XCTAssertNil(AgentAlerts.badgeText(count: 3, enabled: false))
    }

    func testJournalWritesADuplicateOnce() throws {
        let (alerts, db, _) = try make()
        let session = UUID()
        let event = AgentAlerts.event(seq: 9, session: session, state: 1, agent: 1)!
        alerts.journal(event, tab: "codex-1")
        alerts.journal(event, tab: "codex-1")
        let rows = try db.events(session: session.uuidString)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].agent, "claudeCode")
        XCTAssertTrue(rows[0].pendingWork)
        XCTAssertEqual(rows[0].detail, "working")
        XCTAssertEqual(rows[0].tabID, "codex-1")
    }
}
