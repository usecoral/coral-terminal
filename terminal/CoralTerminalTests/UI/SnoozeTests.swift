import CoralParts
import CoralUsage
import GRDB
import XCTest
@testable import CoralTerminal

/// Snooze and auto put away (AS9, Figma SZ1 to SZ6, AP1, AP2): a tab put away until a time, which comes back by itself
/// or early when it needs you, and tabs that put themselves away when idle or when their PR merged. The sample's
/// core-api: claude-1 needs you (open), codex-1 working, bench, claude-2, codex-4, codex-2.
@MainActor
final class SnoozeTests: XCTestCase {
    /// Saturday 19 December 2026, 10:00 UTC.
    private let t0 = Date(timeIntervalSince1970: 1_797_674_400)
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func sample(now: Date? = nil) -> WorkspaceModel {
        let m = WorkspaceModel(source: SampleWorkspace())
        let now = now ?? t0
        m.clock = { now }
        m.selectProject("core-api")
        m.selectTab("claude-1")
        return m
    }

    // MARK: Snooze and wake

    func testSnoozeIsPutAwayWithATimeAndOneUndo() {
        let m = sample()
        XCTAssertTrue(m.snooze("codex-1", until: t0.addingTimeInterval(3600), announce: .canvas))
        XCTAssertTrue(m.isPutAway("codex-1"))
        XCTAssertTrue(m.isSnoozed("codex-1"))
        XCTAssertEqual(m.snoozeTime("codex-1"), t0.addingTimeInterval(3600))
        XCTAssertEqual(m.putAway(in: "core-api").map(\.id), ["codex-1"])
        XCTAssertEqual(m.toast?.text.hasPrefix("Latency badge in README snoozed until "), true)
        XCTAssertEqual(m.toast?.action, "Undo")
        XCTAssertTrue(m.toast?.undoesMove == true)
        XCTAssertTrue(m.undoMove(), "one step")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertFalse(m.isSnoozed("codex-1"))
        XCTAssertFalse(m.undoMove(), "nothing else was pushed")
    }

    func testATimeThatPassedOrATabThatNeedsYouIsRefused() {
        let m = sample()
        XCTAssertFalse(m.snooze("codex-1", until: t0))
        XCTAssertFalse(m.snooze("nope", until: .distantFuture))
        m.selectTab("codex-1")
        XCTAssertFalse(m.snooze("claude-1", until: .distantFuture, announce: .canvas))
        XCTAssertFalse(m.isPutAway("claude-1"))
        XCTAssertEqual(m.toast?.text, "Search p95 under 200 ms needs you. Answer it first.")
    }

    /// A tab put away already only gets the time; its toast has no Undo of its own.
    func testSnoozingAPutAwayTabKeepsItAway() {
        let m = sample()
        m.putAway("codex-1")
        XCTAssertTrue(m.snooze("codex-1", until: .distantFuture, announce: .canvas))
        XCTAssertEqual(m.toast?.text, "Latency badge in README snoozed until you wake it")
        XCTAssertNil(m.toast?.action)
        XCTAssertTrue(m.isSnoozed("codex-1"))
    }

    func testWakeBringBackAndOpeningAllClearTheSnooze() {
        let m = sample()
        m.snooze("codex-1", until: .distantFuture)
        XCTAssertTrue(m.wake("codex-1"))
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertNil(m.wokeReason("codex-1"), "woken by the person: no clock")
        XCTAssertFalse(m.wake("codex-1"))
        m.snooze("codex-1", until: .distantFuture)
        XCTAssertTrue(m.bringBack("codex-1"))
        XCTAssertFalse(m.isSnoozed("codex-1"))
        m.snooze("codex-1", until: .distantFuture)
        m.selectTab("codex-1")
        XCTAssertFalse(m.isSnoozed("codex-1"))
        m.selectTab("claude-1")
        m.putAway("bench")
        XCTAssertFalse(m.wake("bench"), "put away, not snoozed")
    }

    func testAPairSnoozesWhole() {
        let m = sample()
        XCTAssertTrue(m.pair("codex-1", with: "bench"))
        m.selectTab("claude-1")
        XCTAssertTrue(m.snooze("bench", until: .distantFuture, announce: .canvas))
        XCTAssertTrue(m.isSnoozed("codex-1"))
        XCTAssertEqual(m.toast?.text, "2 tabs snoozed until you wake it")
        XCTAssertTrue(m.wake("codex-1"))
        XCTAssertFalse(m.isSnoozed("bench"))
    }

    /// One alarm for the earliest time; what comes back by itself is marked woke until it is opened.
    func testTheEarliestTimeWakesAndIsMarkedWoke() {
        var now = t0
        let m = sample()
        m.clock = { now }
        m.snooze("codex-1", until: t0.addingTimeInterval(3600))
        m.snooze("bench", until: t0.addingTimeInterval(7200))
        m.snooze("codex-2", until: .distantFuture)
        XCTAssertEqual(m.nextSnoozeWake, t0.addingTimeInterval(3600))
        XCTAssertEqual(m.wakeDueSnoozes(), [])
        now = t0.addingTimeInterval(3600)
        XCTAssertEqual(m.wakeDueSnoozes(), ["codex-1"])
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertEqual(m.wokeReason("codex-1"), .time)
        XCTAssertEqual(m.nextSnoozeWake, t0.addingTimeInterval(7200))
        now = t0.addingTimeInterval(90 * 86_400)
        XCTAssertEqual(m.wakeDueSnoozes(), ["bench"], "until I wake it never comes back by itself")
        XCTAssertNil(m.nextSnoozeWake)
        XCTAssertTrue(m.isSnoozed("codex-2"))
        m.selectTab("codex-1")
        XCTAssertNil(m.wokeReason("codex-1"), "opened: the clock goes")
    }

    /// Needs you wakes it early, with the toast's Open; a finish doesn't. A message wakes it too.
    func testItWakesEarlyWhenItNeedsYouOrAMessageComes() {
        let m = sample()
        m.snooze("codex-1", until: .distantFuture)
        m.setStatus(.done, of: "codex-1")
        XCTAssertTrue(m.isSnoozed("codex-1"))
        m.setStatus(.needsYou, of: "codex-1")
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertEqual(m.wokeReason("codex-1"), .needsYou)
        XCTAssertEqual(m.toast?.text, "Latency badge in README woke early: it needs you")
        XCTAssertEqual(m.toast?.action, "Open")
        XCTAssertEqual(m.toast?.tabID, "codex-1")
        XCTAssertTrue(m.toast?.opensTab == true)
        XCTAssertEqual(m.selectedTabID, "claude-1", "back in the list, not opened")

        let actions = CoralActions(model: m)
        m.snooze("codex-2", until: .distantFuture)
        actions.wakeEarly("codex-2", because: .message)
        XCTAssertFalse(m.isSnoozed("codex-2"))
        XCTAssertEqual(m.wokeReason("codex-2"), .message)
        XCTAssertEqual(m.toast?.text, "Fix flaky auth test woke early: a message came")
        m.wakeEarly("bench", because: .message)
        XCTAssertFalse(m.isPutAway("bench"), "not snoozed: nothing to wake")
    }

    /// Put away only (no snooze), Needs you keeps PA4's words.
    func testAPutAwayTabStillComesBackAsBefore() {
        let m = sample()
        m.putAway("codex-1")
        m.setStatus(.needsYou, of: "codex-1")
        XCTAssertEqual(m.toast?.text, "Latency badge in README needs you, back in the list")
        XCTAssertNil(m.wokeReason("codex-1"))
    }

    /// A time that passed while Coral was closed comes back at launch, marked woke.
    func testRestoreWakesWhatPassedAndKeepsTheRest() {
        let m = sample()
        m.restorePutAway(["codex-1": t0, "bench": t0, "codex-2": t0])
        m.restoreSnoozed(["codex-1": t0.addingTimeInterval(-60), "bench": t0.addingTimeInterval(600),
                          "gone": t0.addingTimeInterval(600), "claude-2": t0.addingTimeInterval(600)])
        XCTAssertFalse(m.isPutAway("codex-1"))
        XCTAssertEqual(m.wokeReason("codex-1"), .time)
        XCTAssertEqual(m.snoozeTime("bench"), t0.addingTimeInterval(600))
        XCTAssertFalse(m.isSnoozed("claude-2"), "not put away when saved: no snooze")
        XCTAssertTrue(m.isPutAway("codex-2"))
        XCTAssertFalse(m.isSnoozed("codex-2"))
    }

    func testWakeAllAndTheActions() throws {
        let m = sample()
        let actions = CoralActions(model: m)
        XCTAssertTrue(actions.perform(.tabSnooze("codex-1", until: .distantFuture)))
        XCTAssertTrue(actions.perform(.tabSnooze("bench", until: t0.addingTimeInterval(60))))
        m.putAway("codex-2")
        XCTAssertEqual(Set(m.snoozedShown().map(\.id)), ["codex-1", "bench"])
        XCTAssertTrue(actions.perform(.tabWake(nil)))
        XCTAssertTrue(m.snoozedShown().isEmpty)
        XCTAssertTrue(m.isPutAway("codex-2"), "put away, not snoozed: stays")
        XCTAssertFalse(actions.perform(.tabWake(nil)))
        XCTAssertFalse(actions.perform(.tabSnooze(nil, until: .distantFuture)), "the open one needs you")
        m.selectTab("codex-1")
        XCTAssertTrue(actions.perform(.tabSnooze(nil, until: .distantFuture)))
        XCTAssertTrue(m.isSnoozed("codex-1"))
        XCTAssertTrue(actions.perform(.tabWake("codex-1")))
        m.selectTab("codex-1")
        XCTAssertTrue(actions.perform(.tabSnooze(nil, until: nil)), "the shortcut's: tomorrow")
        XCTAssertEqual(m.snoozeTime("codex-1"), SnoozePreset.tomorrow.date(now: t0))

        XCTAssertEqual(try CoralAction(name: "tab.snooze"), .tabSnooze(nil, until: nil))
        XCTAssertEqual(try CoralAction(name: "tab.snooze", arguments: ["codex-1", "indefinitely"]),
                       .tabSnooze("codex-1", until: .distantFuture))
        XCTAssertEqual(try CoralAction(name: "tab.snooze", arguments: ["", "2027-01-04T09:00:00Z"]),
                       .tabSnooze(nil, until: Date(timeIntervalSince1970: 1_799_053_200)))
        XCTAssertThrowsError(try CoralAction(name: "tab.snooze", arguments: ["codex-1", "soon"]))
        XCTAssertEqual(try CoralAction(name: "tab.wake", arguments: ["codex-1"]), .tabWake("codex-1"))
        XCTAssertThrowsError(try CoralAction(name: "tab.wake"), "a view names the tab it wakes")
    }

    // MARK: Presets and words

    func testPresetsResolveInLocalTime() {
        let c = utc
        let day: TimeInterval = 86_400
        XCTAssertEqual(SnoozePreset.hour.date(now: t0, calendar: c), t0.addingTimeInterval(3600))
        XCTAssertEqual(SnoozePreset.tonight.date(now: t0, calendar: c), t0.addingTimeInterval(8 * 3600))
        XCTAssertEqual(SnoozePreset.tomorrow.date(now: t0, calendar: c), t0.addingTimeInterval(day - 3600))
        XCTAssertEqual(SnoozePreset.nextWeek.date(now: t0, calendar: c), t0.addingTimeInterval(2 * day - 3600), "Monday 9:00")
        let monday = t0.addingTimeInterval(2 * day)
        XCTAssertEqual(SnoozePreset.nextWeek.date(now: monday, calendar: c), monday.addingTimeInterval(7 * day - 3600),
                       "on a Monday, the one a week on")
        XCTAssertEqual(SnoozePreset.indefinitely.date(now: t0, calendar: c), .distantFuture)
        XCTAssertNil(SnoozePreset.custom.date(now: t0, calendar: c))
        XCTAssertNil(SnoozePreset.usageReset.date(now: t0, calendar: c))
        XCTAssertNil(SnoozePreset.usageReset.date(now: t0, calendar: c, usageReset: t0.addingTimeInterval(-1)))
        XCTAssertEqual(SnoozePreset.usageReset.date(now: t0, calendar: c, usageReset: t0.addingTimeInterval(600)),
                       t0.addingTimeInterval(600))
        XCTAssertEqual(SnoozePreset.offered(now: t0, calendar: c).map(\.preset),
                       [.hour, .tonight, .tomorrow, .nextWeek, .indefinitely, .custom])
        // Tonight goes at 5 PM.
        let five = t0.addingTimeInterval(7 * 3600)
        XCTAssertNil(SnoozePreset.tonight.date(now: five, calendar: c))
        XCTAssertNotNil(SnoozePreset.tonight.date(now: five.addingTimeInterval(-60), calendar: c))
        XCTAssertEqual(SnoozePreset.offered(now: five, calendar: c, usageReset: five.addingTimeInterval(600)).map(\.preset),
                       [.hour, .tomorrow, .nextWeek, .usageReset, .indefinitely, .custom])
    }

    func testTheCountdownRoundsUp() {
        func left(_ seconds: TimeInterval) -> String { SnoozeText.left(until: t0.addingTimeInterval(seconds), now: t0) }
        XCTAssertEqual(left(45 * 60), "45m")
        XCTAssertEqual(left(20), "1m")
        XCTAssertEqual(left(0), "1m")
        XCTAssertEqual(left(59 * 60 + 30), "60m")
        XCTAssertEqual(left(3600), "1h")
        XCTAssertEqual(left(13 * 3600 + 60), "14h")
        XCTAssertEqual(left(86_400), "1d")
        XCTAssertEqual(left(86_400 + 3600), "2d")
        XCTAssertEqual(SnoozeText.left(until: .distantFuture, now: t0), "∞")
        XCTAssertEqual(SnoozeText.spokenLeft(until: t0.addingTimeInterval(13 * 3600 + 60), now: t0), "14 hours")
        XCTAssertEqual(SnoozeText.spokenLeft(until: t0.addingTimeInterval(60), now: t0), "1 minute")
        XCTAssertEqual(SnoozeText.spoken(until: .distantFuture, now: t0), "Snoozed until you wake it")
        XCTAssertTrue(SnoozeText.spoken(until: t0.addingTimeInterval(3600), now: t0, calendar: utc).hasSuffix(", 1 hour left"))
        XCTAssertEqual(AutoAwayReason.idle(days: 7).text, "idle 7 days")
        XCTAssertEqual(AutoAwayReason.idle(days: 1).text, "idle 1 day")
        XCTAssertEqual(AutoAwayReason.prMerged.text, "PR merged")
    }

    // MARK: Auto put away

    private let api = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE),
                              folder: "/work/api")

    private func tab(_ id: String, _ status: AgentStatus = .done, pinned: Bool = false) -> TabItem {
        TabItem(id: id, projectID: api.id, groupID: nil, title: "Tab \(id)", kind: .claudeCode, agentName: "Claude \(id)",
                model: nil, branch: "main", status: status, detail: "", pinned: pinned, last: "", next: nil, lastSeen: "now")
    }

    private func rulesModel() -> WorkspaceModel {
        let tabs = [tab("open"), tab("idle"), tab("busy", .working), tab("asks", .needsYou), tab("pinned", pinned: true),
                    tab("kept"), tab("recent"), tab("pr"), tab("new"), tab("merged")]
        let m = WorkspaceModel(source: WorkspaceStore.Snapshot(
            WorkspaceSnapshot(projects: [api], groups: [], tabs: tabs, asks: [:], inspectors: [:])))
        m.clock = { self.t0 }
        m.selectProject(api.id)
        m.selectTab("open")
        var active: [String: Date] = [:]
        for id in ["open", "idle", "busy", "asks", "pinned", "kept", "pr", "merged"] { active[id] = t0.addingTimeInterval(-8 * 86_400) }
        active["recent"] = t0.addingTimeInterval(-2 * 86_400)
        m.restoreKept(["kept", "gone"], active: active)
        return m
    }

    private let sevenDays = AutoAwayRules(idleDays: 7, whenPRMerges: true, keepOpenPR: true)

    func testIdleTabsPutThemselvesAwayAndEveryExclusionHolds() {
        let m = rulesModel()
        XCTAssertTrue(m.isKeptInList("kept"))
        XCTAssertFalse(m.isKeptInList("gone"))
        let pr: (String) -> PRMark? = { $0 == "pr" ? .open : nil }
        XCTAssertEqual(m.autoPutAway(rules: sevenDays, pr: pr), ["idle", "merged"], "merged has no mark here: idle")
        XCTAssertEqual(m.awayReason("idle"), .idle(days: 8))
        XCTAssertEqual(m.toast?.text, "2 tabs put themselves away")
        XCTAssertTrue(m.toast?.undoesMove == true)
        for id in ["open", "busy", "asks", "pinned", "kept", "recent", "pr", "new"] { XCTAssertFalse(m.isPutAway(id), id) }
        XCTAssertTrue(m.undoMove(), "one step")
        XCTAssertFalse(m.isPutAway("idle"))
        XCTAssertFalse(m.isPutAway("merged"))
        XCTAssertNil(m.awayReason("idle"))
        // An open PR keeps its tab only while that setting is on.
        var rules = sevenDays
        rules.keepOpenPR = false
        // ⌘Z brought idle and merged back just now, so only pr is idle.
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: pr), ["pr"])
        XCTAssertEqual(m.toast?.text, "Tab pr put itself away")
        // Never: nothing; "new" had no time and counts from the first look.
        let fresh = rulesModel()
        XCTAssertEqual(fresh.autoPutAway(rules: .init(idleDays: nil, whenPRMerges: false, keepOpenPR: true)), [])
        XCTAssertTrue(CoralActions(model: fresh).perform(.tabKeep("kept")))
        XCTAssertFalse(fresh.isKeptInList("kept"))
        XCTAssertTrue(fresh.autoPutAway(rules: sevenDays).contains("kept"))
    }

    /// Only a change from open to merged seen live puts a tab away, once (third review A).
    func testAMergedPRPutsItsTabAwayOnTheChangeOnly() {
        let m = rulesModel()
        let rules = AutoAwayRules(idleDays: nil, whenPRMerges: true, keepOpenPR: true)
        var marks: [String: PRMark] = ["recent": .open, "pinned": .open, "kept": .merged]
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), [], "first sighting: nothing, merged or not")
        marks["recent"] = .merged
        marks["pinned"] = .merged
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), ["recent"], "open to merged; pinned may not go")
        XCTAssertEqual(m.awayReason("recent"), .prMerged)
        XCTAssertEqual(m.toast?.text, "Tab recent put itself away")
        XCTAssertTrue(m.bringBack("recent"))
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), [], "brought back: still merged, no change")
        m.togglePin("pinned")
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), [], "not allowed at the change: never later")
        let off = AutoAwayRules(idleDays: nil, whenPRMerges: false, keepOpenPR: true)
        marks["idle"] = .open
        _ = m.autoPutAway(rules: off, pr: { marks[$0] })
        marks["idle"] = .merged
        XCTAssertEqual(m.autoPutAway(rules: off, pr: { marks[$0] }), [], "the rule off")
        // A mark gone a while (the mod not loaded) keeps what was seen: back merged, it is the change (fourth review 1).
        marks["busy"] = .open
        _ = m.autoPutAway(rules: rules, pr: { marks[$0] })
        marks["busy"] = nil
        _ = m.autoPutAway(rules: rules, pr: { marks[$0] })
        m.setStatus(.done, of: "busy")
        marks["busy"] = .merged
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), ["busy"])
    }

    // MARK: The review round

    /// Back in the list is activity: a tab brought back, woken or undone isn't put away again on the next run (1).
    func testATabThatCameBackIsNotIdleAgain() {
        let m = rulesModel()
        XCTAssertTrue(m.autoPutAway(rules: sevenDays).contains("idle"))
        XCTAssertTrue(m.bringBack("idle"))
        XCTAssertFalse(m.autoPutAway(rules: sevenDays).contains("idle"), "brought back now: not idle")
        XCTAssertTrue(m.snooze("idle", until: t0.addingTimeInterval(60)))
        m.clock = { self.t0.addingTimeInterval(60) }
        XCTAssertEqual(m.wakeDueSnoozes(), ["idle"])
        XCTAssertFalse(m.autoPutAway(rules: sevenDays).contains("idle"), "woke now: not idle")
        let undone = rulesModel()
        XCTAssertTrue(undone.autoPutAway(rules: sevenDays).contains("idle"))
        XCTAssertTrue(undone.undoMove())
        XCTAssertEqual(undone.autoPutAway(rules: sevenDays), [], "undone now: nothing is idle")
    }

    /// A missing mark keeps the last entry (fourth review 1); only the same PR (label) going open to merged is a change
    /// (fifth review 1); the PR and idle rules both run (3). Nothing is noted before the launch delay: the window's
    /// `runAutoAway` returns before it (fifth review 2).
    func testTheMergedRuleKeepsWhatItSaw() {
        let m = rulesModel()
        let rules = AutoAwayRules(idleDays: nil, whenPRMerges: true, keepOpenPR: false)
        var marks: [String: PRMark] = ["recent": .open]
        _ = m.autoPutAway(rules: rules, pr: { marks[$0] })
        marks["recent"] = nil
        _ = m.autoPutAway(rules: rules, pr: { marks[$0] })
        marks["recent"] = .merged
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { marks[$0] }), ["recent"], "the gap kept open: open to merged")

        // Only the same PR going open to merged is a change: #42 open, gone, #57 merged is a new PR; #42 merged acts.
        let other = rulesModel()
        var pr: [String: PRMark] = ["recent": PRMark(label: "#42", state: .open)]
        _ = other.autoPutAway(rules: rules, pr: { pr[$0] })
        pr["recent"] = nil
        _ = other.autoPutAway(rules: rules, pr: { pr[$0] })
        pr["recent"] = PRMark(label: "#57", state: .merged)
        XCTAssertEqual(other.autoPutAway(rules: rules, pr: { pr[$0] }), [], "another PR: a first sighting")
        let same = rulesModel()
        pr["recent"] = PRMark(label: "#42", state: .open)
        _ = same.autoPutAway(rules: rules, pr: { pr[$0] })
        pr["recent"] = nil
        _ = same.autoPutAway(rules: rules, pr: { pr[$0] })
        pr["recent"] = PRMark(label: "#42", state: .merged)
        XCTAssertEqual(same.autoPutAway(rules: rules, pr: { pr[$0] }), ["recent"], "the same PR merged")
        XCTAssertTrue(same.bringBack("recent"))
        XCTAssertEqual(same.autoPutAway(rules: rules, pr: { pr[$0] }), [], "once")

        let idle = rulesModel()
        _ = idle.autoPutAway(rules: AutoAwayRules(idleDays: nil, whenPRMerges: true, keepOpenPR: false),
                             pr: { $0 == "idle" ? .open : nil })
        XCTAssertEqual(idle.autoPutAway(rules: AutoAwayRules(idleDays: 7, whenPRMerges: true, keepOpenPR: false),
                                        pr: { $0 == "idle" ? .merged : nil }).sorted(), ["idle", "merged", "pr"])
        XCTAssertEqual(idle.awayReason("idle"), .prMerged, "its change was taken this run")
        // The PR rule off: a tab whose PR merged is still looked at by the idle rule.
        let off = rulesModel()
        _ = off.autoPutAway(rules: AutoAwayRules(idleDays: nil, whenPRMerges: false, keepOpenPR: false),
                            pr: { $0 == "idle" ? .open : nil })
        XCTAssertTrue(off.autoPutAway(rules: AutoAwayRules(idleDays: 7, whenPRMerges: false, keepOpenPR: false),
                                      pr: { $0 == "idle" ? .merged : nil }).contains("idle"))
        XCTAssertEqual(off.awayReason("idle"), .idle(days: 8))
    }

    /// A time stamped during setup isn't replaced by an older saved one (fourth review 5).
    func testRestoreKeptKeepsTheNewerTime() {
        let m = rulesModel()
        m.restoreKept([], active: ["idle": t0.addingTimeInterval(-30 * 86_400)])
        XCTAssertTrue(m.autoPutAway(rules: sevenDays).contains("idle"))
        XCTAssertEqual(m.awayReason("idle"), .idle(days: 8), "the newer time (8 days ago) kept over the saved 30")
        let fresh = rulesModel()
        fresh.sampleSetActive("idle", at: t0)
        fresh.restoreKept([], active: ["idle": t0.addingTimeInterval(-30 * 86_400)])
        XCTAssertFalse(fresh.autoPutAway(rules: sevenDays).contains("idle"))
    }

    /// The card, the row and the Until usage resets preset read the same reset, with the tab's model: a model's own
    /// week counts only for a tab on that model.
    func testAModelsOwnWeekCountsOnlyForItsTabs() {
        let reset = Date().addingTimeInterval(7200)
        let saved = (SnoozeMenu.tools, SnoozeMenu.generation)
        defer { (SnoozeMenu.tools, SnoozeMenu.generation) = saved }
        SnoozeMenu.generation = { 77 }
        let setting = TerminalSettings.shared.atLimit
        defer { TerminalSettings.shared.atLimit = setting }
        TerminalSettings.shared.atLimit = .ask
        SnoozeMenu.tools = {
            [ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [
                UsageLimit(id: "claude.session", label: "Session", percentLeft: 40, resetsAt: reset, isWeekly: false),
                UsageLimit(id: "claude.weekly.fable", label: "Fable", percentLeft: 0, resetsAt: reset, isWeekly: true),
            ], fetchedAt: Date())]
        }
        var fable = tab("f")
        fable.model = "Fable 5.1"
        var opus = tab("o")
        opus.model = "Opus 5.5"
        XCTAssertEqual(SnoozeMenu.usageReset(for: fable), reset)
        XCTAssertNil(SnoozeMenu.usageReset(for: opus))
        XCTAssertEqual(LimitCardRule.shown(for: fable, asking: false, notNow: [:]), reset)
        XCTAssertNil(LimitCardRule.shown(for: opus, asking: false, notNow: [:]))
        XCTAssertTrue(SnoozeMenu.choices(for: fable, now: Date()).contains { $0.preset == .usageReset && $0.date == reset })
        XCTAssertFalse(SnoozeMenu.choices(for: opus, now: Date()).contains { $0.preset == .usageReset })
    }

    /// A snooze that came back at launch counts as active: WorkspaceStore's restore order keeps it (2nd review 1).
    func testAWokenAtLaunchSnoozeIsNotIdle() throws {
        let rows = WorkspaceStore.rows(live([tab("open"), tab("a")], putAway: ["a": t0], snoozed: ["a": t0.addingTimeInterval(60)],
                                            active: ["a": t0.addingTimeInterval(-30 * 86_400)]),
                                       previous: .init(), now: t0)
        let restored = WorkspaceStore.restore(rows, alive: [], now: t0)
        let m = WorkspaceModel(source: WorkspaceStore.Snapshot(restored.snapshot))
        m.clock = { self.t0.addingTimeInterval(3600) }
        m.selectProject(api.id)
        m.selectTab("open")
        WorkspaceStore.apply(restored, to: m)
        XCTAssertFalse(m.isPutAway("a"), "its time passed while closed")
        XCTAssertEqual(m.wokeReason("a"), .time)
        XCTAssertEqual(m.autoPutAway(rules: sevenDays), [], "came back just now: not idle")
    }

    /// Why a tab put itself away is saved, so its fold row still says it after a relaunch.
    func testTheReasonSurvivesARelaunch() throws {
        let rows = WorkspaceStore.rows(live([tab("open"), tab("a"), tab("b")], putAway: ["a": t0, "b": t0], snoozed: [:]),
                                       previous: .init(), now: t0)
        let live2 = WorkspaceStore.Live(projects: [api], groups: [], tabs: [tab("open"), tab("a"), tab("b")], launches: [:],
                                        folders: [:], sessions: [:], putAway: ["a": t0, "b": t0],
                                        reasons: ["a": .prMerged, "b": .idle(days: 7)])
        let withReasons = WorkspaceStore.rows(live2, previous: rows, now: t0)
        XCTAssertEqual(withReasons.tabs.first { $0.id == "a" }?.putAwayReason, "pr")
        XCTAssertEqual(withReasons.tabs.first { $0.id == "b" }?.putAwayReason, "idle:7")
        let db = try TerminalDatabase.inMemory()
        try db.apply(WorkspaceStore.change(from: .init(), to: withReasons), at: t0)
        let restored = WorkspaceStore.restore(try db.workspaceRows(), alive: [], now: t0)
        XCTAssertEqual(restored.reasons["a"], .prMerged)
        let m = WorkspaceModel(source: WorkspaceStore.Snapshot(restored.snapshot))
        m.clock = { self.t0 }
        m.selectProject(api.id)
        m.selectTab("open")
        WorkspaceStore.apply(restored, to: m)
        XCTAssertEqual(m.awayReason("b"), .idle(days: 7))
        XCTAssertEqual(m.awayReason("a"), .prMerged)
        XCTAssertTrue(m.bringBack("a"))
        let rules = AutoAwayRules(idleDays: nil, whenPRMerges: true, keepOpenPR: true)
        XCTAssertEqual(m.autoPutAway(rules: rules, pr: { $0 == "a" ? .merged : nil }), [], "merged at first sighting: stays")
        XCTAssertEqual(AutoAwayReason(saved: "idle:0"), nil)
        XCTAssertEqual(AutoAwayReason(saved: "nope"), nil)
    }

    /// The end of a row adds a time line only when it has a woke clock or a time (2nd review 6).
    func testATimeLineOnlyWhenThereIsSomething() {
        XCTAssertFalse(TabRow.hasTimeLine(woke: nil, time: nil))
        XCTAssertTrue(TabRow.hasTimeLine(woke: .time, time: nil))
        XCTAssertTrue(TabRow.hasTimeLine(woke: nil, time: "4m"))
    }

    /// The card and its keys read one rule, which an ask stops (2nd review 7).
    func testTheCardAndItsKeysAgree() {
        let reset = Date().addingTimeInterval(3600)
        let saved = (SnoozeMenu.tools, SnoozeMenu.generation)
        defer { (SnoozeMenu.tools, SnoozeMenu.generation) = saved }
        var read = 1
        SnoozeMenu.generation = { read }
        SnoozeMenu.tools = {
            [ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false,
                       limits: [UsageLimit(id: "claude.session", label: "Session", percentLeft: 0, resetsAt: reset, isWeekly: false)],
                       fetchedAt: Date())]
        }
        let a = tab("a")
        XCTAssertEqual(SnoozeMenu.usageReset(for: a), reset)
        let setting = TerminalSettings.shared.atLimit
        defer { TerminalSettings.shared.atLimit = setting }
        TerminalSettings.shared.atLimit = .ask
        XCTAssertEqual(LimitCardRule.shown(for: a, asking: false, notNow: [:]), reset)
        XCTAssertNil(LimitCardRule.shown(for: a, asking: true, notNow: [:]), "an ask up: no card, no keys")
        // A new read with room left is seen at once (2nd review 4), by its generation.
        read += 1
        SnoozeMenu.tools = {
            [ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false,
                       limits: [UsageLimit(id: "claude.session", label: "Session", percentLeft: 30, resetsAt: reset, isWeekly: false)],
                       fetchedAt: Date())]
        }
        XCTAssertNil(SnoozeMenu.usageReset(for: a))
    }

    /// A mark's change runs the merged rule only; idle waits for its own times (3).
    func testTheMergedRuleRunsWithoutTheIdleOne() {
        let m = rulesModel()
        _ = m.autoPutAway(rules: sevenDays, pr: { $0 == "recent" ? .open : nil }, idle: false)
        XCTAssertEqual(m.autoPutAway(rules: sevenDays, pr: { $0 == "recent" ? .merged : nil }, idle: false), ["recent"])
        XCTAssertFalse(m.isPutAway("idle"))
    }

    /// Snoozing again or waking by hand drops the woke clock (8).
    func testSnoozeAndWakeClearTheWokeClock() {
        var now = t0
        let m = sample()
        m.clock = { now }
        m.snooze("codex-1", until: t0.addingTimeInterval(60))
        now = t0.addingTimeInterval(60)
        m.wakeDueSnoozes()
        XCTAssertEqual(m.wokeReason("codex-1"), .time)
        XCTAssertTrue(m.snooze("codex-1", until: .distantFuture))
        XCTAssertNil(m.wokeReason("codex-1"), "snoozed again")
        XCTAssertTrue(m.wake("codex-1"))
        XCTAssertNil(m.wokeReason("codex-1"))
    }

    /// `until` takes JavaScript's toISOString too; a time with no zone is refused (6).
    func testISOTimesWithAndWithoutFractions() throws {
        let at = Date(timeIntervalSince1970: 1_799_053_200)
        XCTAssertEqual(SnoozeText.isoDate("2027-01-04T09:00:00Z"), at)
        XCTAssertEqual(SnoozeText.isoDate("2027-01-04T09:00:00.000Z"), at)
        XCTAssertEqual(SnoozeText.isoDate("2027-01-04T09:00:00.123Z")?.timeIntervalSince(at) ?? 0, 0.123, accuracy: 0.001)
        XCTAssertEqual(SnoozeText.isoDate("2027-01-04T11:00:00.500+02:00"), at.addingTimeInterval(0.5))
        XCTAssertNil(SnoozeText.isoDate("2027-01-04T09:00:00"))
        XCTAssertEqual(try CoralAction(name: "tab.snooze", arguments: ["", "2027-01-04T09:00:00.000Z"]), .tabSnooze(nil, until: at))
    }

    /// Only the GitHub mod's PR mark is a PR (7).
    func testOnlyTheGitHubModsMarkIsAPR() {
        XCTAssertEqual(PRState.of(mod: "github", bundled: true, state: .merged, label: "#42"), .merged)
        XCTAssertEqual(PRState.of(mod: "github", bundled: true, state: .failing, label: "#42"), .open)
        XCTAssertNil(PRState.of(mod: "tests", bundled: false, state: .running, label: "#42"))
        XCTAssertNil(PRState.of(mod: "github", bundled: false, state: .passed, label: "#42"), "a person's own mod by that name")
        XCTAssertNil(PRState.of(mod: "github", bundled: true, state: .passed, label: "deploy"))
    }

    func testSidesOfAPair() {
        let m = sample()
        XCTAssertEqual(m.sides(of: "codex-1"), ["codex-1"])
        m.pair("codex-1", with: "bench")
        XCTAssertEqual(m.sides(of: "bench"), ["codex-1", "bench"])
    }

    // MARK: Saved

    private func live(_ tabs: [TabItem], putAway: [String: Date] = [:], snoozed: [String: Date] = [:],
                      kept: Set<String> = [], active: [String: Date] = [:]) -> WorkspaceStore.Live {
        WorkspaceStore.Live(projects: [api], groups: [], tabs: tabs, launches: [:], folders: [:], sessions: [:],
                            putAway: putAway, snoozed: snoozed, kept: kept, active: active)
    }

    func testSnoozeKeepAndActivitySurviveSaveAndRestore() throws {
        let db = try TerminalDatabase.inMemory()
        let until = t0.addingTimeInterval(3600)
        let rows = WorkspaceStore.rows(live([tab("a"), tab("b"), tab("c")], putAway: ["a": t0, "c": t0],
                                            snoozed: ["a": until, "b": until, "c": .distantFuture], kept: ["b"],
                                            active: ["a": t0]),
                                       previous: .init(), now: t0)
        XCTAssertNil(rows.tabs[1].snoozedUntil, "not put away: no snooze")
        try db.apply(WorkspaceStore.change(from: .init(), to: rows), at: t0)
        let back = try db.workspaceRows()
        XCTAssertEqual(back, rows)
        let restored = WorkspaceStore.restore(back, alive: [], now: t0)
        XCTAssertEqual(restored.snoozed, ["a": until, "c": .distantFuture])
        XCTAssertEqual(restored.kept, ["b"])
        XCTAssertEqual(restored.active, ["a": t0])
        // Snoozing, keeping and activity aren't the tab being seen.
        let later = WorkspaceStore.rows(live([tab("a"), tab("b"), tab("c")], kept: ["a"], active: ["a": t0.addingTimeInterval(99)]),
                                        previous: rows, now: t0.addingTimeInterval(900))
        XCTAssertEqual(later.tabs.map(\.lastSeen), rows.tabs.map(\.lastSeen))
    }

    func testTheModelsSnoozeComesBackFromTheSaver() throws {
        let db = try TerminalDatabase.inMemory()
        let m = WorkspaceModel(source: WorkspaceStore.Snapshot(
            WorkspaceSnapshot(projects: [api], groups: [], tabs: [tab("a"), tab("b")], asks: [:], inspectors: [:])))
        m.clock = { self.t0 }
        let surfaces = SurfaceStore()
        let saver = WorkspaceSaver(database: db, model: m, surfaces: surfaces, saved: WorkspaceRows(), sessions: [:])
        saver.start()
        XCTAssertTrue(m.snooze("b", until: t0.addingTimeInterval(600)))
        m.toggleKeepInList("a")
        saver.saveNow()
        let saved = try db.workspaceRows()
        XCTAssertEqual(saved.tabs.first { $0.id == "b" }?.snoozedUntil, t0.addingTimeInterval(600))
        XCTAssertEqual(saved.tabs.first { $0.id == "a" }?.keepInList, true)
        let fresh = WorkspaceModel(source: WorkspaceStore.Snapshot(
            WorkspaceSnapshot(projects: [api], groups: [], tabs: [tab("a"), tab("b")], asks: [:], inspectors: [:])))
        fresh.clock = { self.t0.addingTimeInterval(601) }
        let restored = WorkspaceStore.restore(saved, alive: [], now: t0)
        fresh.restorePutAway(restored.putAway)
        fresh.restoreSnoozed(restored.snoozed)
        fresh.restoreKept(restored.kept, active: restored.active)
        XCTAssertFalse(fresh.isPutAway("b"), "its time passed while closed")
        XCTAssertEqual(fresh.wokeReason("b"), .time)
        XCTAssertTrue(fresh.isKeptInList("a"))
        m.wake("b")
        saver.saveNow()
        XCTAssertNil(try db.workspaceRows().tabs.first { $0.id == "b" }?.snoozedUntil)
        withExtendedLifetime((saver, surfaces)) {}
    }

    func testAnOldDatabaseGetsTheNewColumns() throws {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "mission_taste")
        try queue.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try db.execute(sql: """
                INSERT INTO tab (id, project_id, position, title, kind, cwd, pinned, created, last_seen, put_away_at)
                VALUES ('T1', 'P', 0, 'Old tab', 'shell', '/work/P', 0, ?, ?, ?)
                """, arguments: [t0.timeIntervalSince1970, t0.timeIntervalSince1970, t0.timeIntervalSince1970])
        }
        let db = try TerminalDatabase(writer: queue)
        let old = try XCTUnwrap(db.tabs(project: "P").first)
        XCTAssertEqual(old.putAwayAt, t0)
        XCTAssertNil(old.snoozedUntil)
        XCTAssertFalse(old.keepInList)
        XCTAssertNil(old.lastActive)
        XCTAssertTrue(WorkspaceStore.restore(try db.workspaceRows(), alive: [], now: t0).active.isEmpty,
                      "an old row counts from this launch")
    }

    // MARK: The limit card, keys, ⌘K and Settings

    func testTheLimitCardShowsOnlyForAnAgentAtRestThatIsOut() {
        let reset = t0.addingTimeInterval(3600)
        let done = tab("a")
        XCTAssertEqual(LimitCardRule.reset(for: done, reset: reset, setting: .ask, notNow: [:]), reset)
        XCTAssertNil(LimitCardRule.reset(for: done, reset: nil, setting: .ask, notNow: [:]), "room left")
                XCTAssertNil(LimitCardRule.reset(for: done, reset: reset, setting: .nothing, notNow: [:]))
        XCTAssertNil(LimitCardRule.reset(for: done, reset: reset, setting: .ask, notNow: ["a": reset]), "Not now")
        XCTAssertEqual(LimitCardRule.reset(for: done, reset: reset, setting: .ask, notNow: ["a": t0]), reset, "a new reset asks again")
        XCTAssertNil(LimitCardRule.reset(for: tab("w", .working), reset: reset, setting: .ask, notNow: [:]))
        var shell = tab("s")
        shell.kind = .shell
        XCTAssertNil(LimitCardRule.reset(for: shell, reset: reset, setting: .ask, notNow: [:]))
        XCTAssertTrue(LimitCardRule.title(done, reset: reset, now: t0).hasPrefix("Claude a is out until "))
    }

    func testTheKeyCommandsAndSettings() throws {
        XCTAssertEqual(ShortcutCommand.snoozeTab.defaultCombo, .cmd(".", option: true))
        XCTAssertEqual(ShortcutCommand.snoozeTab.action, .tabSnooze)
        XCTAssertNil(ShortcutMap.reserved[.cmd(".", option: true)])
        for name in [CoralAction.Name.tabSnooze, .tabWake] {
            XCTAssertEqual(name.fromViews, .free, name.rawValue)
            XCTAssertNotNil(CommandList.entry(for: name), name.rawValue)
        }
        XCTAssertTrue(CoralAction.Name.tabSnooze.opensOrMoves)
        XCTAssertFalse(CoralAction.Name.tabWake.opensOrMoves)
        let m = sample()
        m.selectTab("codex-1")
        let snooze = try XCTUnwrap(CommandList.entry(for: .tabSnooze))
        XCTAssertTrue(CommandList.available(snooze, in: m))
        let rows = CommandList.choices(.snoozeTime, in: m)
        XCTAssertEqual(rows.first?.title, "1 hour")
        XCTAssertEqual(rows.last?.id, "custom")
        XCTAssertEqual(CommandList.action(snooze, choice: "indefinitely", in: m), .tabSnooze("codex-1", until: .distantFuture))
        XCTAssertEqual(CommandList.action(snooze, choice: "custom", in: m), .tabSnoozeCustom("codex-1"))
        let wake = try XCTUnwrap(CommandList.entry(for: .tabWake))
        XCTAssertFalse(CommandList.available(wake, in: m))
        m.snooze("bench", until: .distantFuture)
        XCTAssertTrue(CommandList.available(wake, in: m))
        XCTAssertEqual(CommandList.choices(.snoozedTab, in: m).map(\.id), ["", "bench"])
        XCTAssertEqual(CommandList.action(wake, choice: "", in: m), .tabWake(nil))
        m.selectTab("claude-1")
        XCTAssertFalse(CommandList.available(snooze, in: m), "needs you: never snoozed")

        let rowIDs = Set(SettingsIndex.rows.map(\.id))
        typealias K = TerminalSettings.Key
        for key in [K.putAwayIdle, K.putAwayMerged, K.keepOpenPR, K.atLimit] {
            XCTAssertTrue(rowIDs.contains(key), key)
            XCTAssertTrue(TerminalSettings.allKeys.contains(key), key)
        }
        XCTAssertEqual(SettingsIndex.row(K.putAwayIdle)?.detail, "Quiet ones only. A tab that needs you stays.")
        XCTAssertEqual(TerminalSettings.IdleAway.after7.days, 7)
        XCTAssertNil(TerminalSettings.IdleAway.never.days)
        XCTAssertEqual(TerminalSettings.IdleAway.after14.title, "After 14 days")
    }

    /// A view reads `snoozedUntil` on each tab.
    func testAViewReadsSnoozedUntil() throws {
        let m = sample()
        m.snooze("codex-1", until: .distantFuture)
        m.snooze("bench", until: t0.addingTimeInterval(60))
        let data = ModWorkspaceData()
        data.windows = { [.init(id: "w", model: m)] }
        data.sleep = { _ in }
        var manifest = try PartManifest.read(Data(#"{ "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        manifest.powers.reads = ["workspace"]
        let copy = ModCopy(name: "board", mod: "board", block: nil, project: "core-api", window: nil,
                           read: ModData.Read(subscribes: ["ws": "workspace"]), manifest: manifest)
        guard case .array(let projects)? = data.values(copy)["ws"]?["projects"],
              let core = projects.first(where: { $0["id"] == .string("core-api") }),
              case .array(let tabs)? = core["tabs"] else { return XCTFail("tabs") }
        XCTAssertEqual(tabs.first { $0["id"] == .string("codex-1") }?["snoozedUntil"], .string("indefinitely"))
        XCTAssertNotNil(tabs.first { $0["id"] == .string("bench") }?["snoozedUntil"]?.string)
        XCTAssertEqual(tabs.first { $0["id"] == .string("codex-2") }?["snoozedUntil"], .null)
    }
}
