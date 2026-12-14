import CoralKit
import CoralUsage
import XCTest
@testable import CoralTerminal

/// The top bar's Usage button (Figma US1–US10): which tool and limit it shows, the words of its tip, and the yes to
/// reading the tools' sign-ins.
@MainActor
final class UsagePickTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tool(_ kind: CoralKit.AgentKind, _ limits: [(String, Int)]) -> ToolUsage {
        ToolUsage(kind: kind, plan: "Max", onCredits: false, limits: limits.map { label, left in
            UsageLimit(id: "\(kind.rawValue).\(label.lowercased())", label: label, percentLeft: left,
                       resetsAt: now.addingTimeInterval(3600), isWeekly: label == "Week")
        }, fetchedAt: now)
    }

    func testTheOpenTabsToolShowsItsTightestLimit() {
        let tools = [tool(.claudeCode, [("Session", 41), ("Week", 72)]), tool(.codex, [("Session", 88), ("Week", 30)])]
        XCTAssertEqual(UsagePick.shown(tools, focused: .claudeCode), .init(kind: .claudeCode, limit: tools[0].limits[0]))
        XCTAssertEqual(UsagePick.shown(tools, focused: .codex), .init(kind: .codex, limit: tools[1].limits[1]))
    }

    func testAPlainTerminalShowsTheToolWithTheLeastLeft() {
        let tools = [tool(.claudeCode, [("Session", 41)]), tool(.codex, [("Week", 30)])]
        XCTAssertEqual(UsagePick.shown(tools, focused: nil)?.kind, .codex)
        // A tab whose tool has no usage source (OpenCode) shows the same.
        XCTAssertEqual(UsagePick.shown(tools, focused: .openCode)?.kind, .codex)
    }

    func testAToolUnder25TakesTheButtonLowestFirst() {
        let tools = [tool(.claudeCode, [("Session", 41)]), tool(.codex, [("Week", 18)]), tool(.copilot, [("Premium", 9)])]
        XCTAssertEqual(UsagePick.shown(tools, focused: .claudeCode)?.kind, .copilot)
        XCTAssertEqual(UsagePick.shown(Array(tools.prefix(2)), focused: .claudeCode)?.kind, .codex)
        // At 25 it is not low yet.
        XCTAssertEqual(UsagePick.shown([tool(.claudeCode, [("Session", 41)]), tool(.codex, [("Week", 25)])], focused: .claudeCode)?.kind,
                       .claudeCode)
    }

    /// A low tool no tab runs stays in the card: Antigravity at 9% doesn't take the button from a Claude-only window.
    func testALowToolNoTabRunsDoesNotTakeTheButton() {
        let tools = [tool(.claudeCode, [("Session", 41)]), tool(.antigravity, [("Week", 9)])]
        XCTAssertEqual(UsagePick.shown(tools, focused: .claudeCode, running: [.claudeCode])?.kind, .claudeCode)
        // A plain Terminal in a Claude window shows Claude too.
        XCTAssertEqual(UsagePick.shown(tools, focused: nil, running: [.claudeCode])?.kind, .claudeCode)
        // Once a tab runs Antigravity, its 9% takes the button again.
        XCTAssertEqual(UsagePick.shown(tools, focused: .claudeCode, running: [.claudeCode, .antigravity])?.kind, .antigravity)
        // Only Terminals open: nothing runs, so the least left still shows.
        XCTAssertEqual(UsagePick.shown(tools, focused: nil, running: [])?.kind, .antigravity)
    }

    /// A Fable-only week at 0% doesn't paint the button red for an Opus tab or a plain Terminal; a Fable tab sees it.
    func testAModelWeekCountsOnlyForThatModel() {
        let claude = ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [
            UsageLimit(id: "claude.session", label: "Session", percentLeft: 80, resetsAt: nil, isWeekly: false),
            UsageLimit(id: "claude.weekly", label: "Week", percentLeft: 33, resetsAt: nil, isWeekly: true),
            UsageLimit(id: "claude.weekly.fable", label: "Fable", percentLeft: 0, resetsAt: nil, isWeekly: true),
        ], fetchedAt: now)
        XCTAssertEqual(UsagePick.shown([claude], focused: .claudeCode, model: "Opus 5.5")?.limit.id, "claude.weekly")
        XCTAssertEqual(UsagePick.shown([claude], focused: .claudeCode)?.limit.id, "claude.weekly")
        XCTAssertEqual(UsagePick.shown([claude], focused: nil)?.limit.id, "claude.weekly")
        XCTAssertEqual(UsagePick.shown([claude], focused: .claudeCode, model: "Fable 5.1")?.limit.id, "claude.weekly.fable")
        XCTAssertEqual(UsagePick.shown([claude], focused: .claudeCode, model: "fable")?.limit.id, "claude.weekly.fable")
    }

    func testNothingToShowWithoutLimits() {
        XCTAssertNil(UsagePick.shown([], focused: .claudeCode))
        XCTAssertNil(UsagePick.shown([tool(.claudeCode, [])], focused: .claudeCode))
    }

    func testTabKindsMapToTheReadersKinds() {
        XCTAssertEqual(UsagePick.kind(.claudeCode), .claudeCode)
        XCTAssertEqual(UsagePick.kind(.codex), .codex)
        XCTAssertEqual(UsagePick.kind(.copilot), .copilot)
        XCTAssertNil(UsagePick.kind(.shell))
        XCTAssertNil(UsagePick.kind(nil))
    }

    func testLevelsAndWords() {
        XCTAssertEqual(UsageLevel(percentLeft: 25), .normal)
        XCTAssertEqual(UsageLevel(percentLeft: 24), .low)
        XCTAssertEqual(UsageLevel(percentLeft: 9), .critical)
        let claude = tool(.claudeCode, [("Session", 41), ("Fable", 60)])
        XCTAssertEqual(UsagePick.limitName(.claudeCode, claude.limits[0]), "Claude session")
        XCTAssertEqual(UsagePick.limitName(.claudeCode, claude.limits[1]), "Claude Fable")
        XCTAssertEqual(UsagePick.limitName(.codex, tool(.codex, [("Week", 1)]).limits[0]), "Codex week")
        XCTAssertEqual(UsagePick.tip(.init(kind: .claudeCode, limit: claude.limits[0]), now: now),
                       "Claude session · 41% left · resets in 1h")
    }

    func testTheYesIsKeptAndTakenBack() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "UsagePickTests"))
        defaults.removePersistentDomain(forName: "UsagePickTests")
        defer { defaults.removePersistentDomain(forName: "UsagePickTests") }
        // A demo store reads nothing, so no tool's sign-in is touched here.
        let store = UsageStore(isDemo: true, defaults: defaults)
        let usage = TerminalUsage(store: store, defaults: defaults)
        XCTAssertFalse(usage.consented)
        usage.consent()
        XCTAssertTrue(usage.consented)
        XCTAssertTrue(defaults.bool(forKey: TerminalUsage.consentKey))
        XCTAssertTrue(TerminalUsage(store: store, defaults: defaults).consented)
        usage.revoke()
        XCTAssertFalse(usage.consented)
        XCTAssertFalse(defaults.bool(forKey: TerminalUsage.consentKey))
    }

    /// With no tool signed in every read is absent: the card says so and the button hides, instead of "Reading…"
    /// for good. Taking the yes back stops reading and forgets what was read.
    func testNothingFoundOnceEveryToolIsAbsentAndRevokeForgets() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "UsagePickTests.absent"))
        defaults.removePersistentDomain(forName: "UsagePickTests.absent")
        defer { defaults.removePersistentDomain(forName: "UsagePickTests.absent") }
        let store = UsageStore(isDemo: false, defaults: defaults)
        // Fixtures only: nothing on this Mac is read.
        store.readers = [.claudeCode: { _ in .absent }, .codex: { _ in .absent }, .copilot: { _ in .absent }, .grok: { _ in .absent }]
        let usage = TerminalUsage(store: store, defaults: defaults)
        XCTAssertFalse(usage.loaded)
        usage.consent()
        await store.refresh(force: true)
        XCTAssertTrue(usage.loaded)
        XCTAssertTrue(usage.nothingFound)

        store.readers[.claudeCode] = { [now] _ in
            .usage(ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [], fetchedAt: now))
        }
        await store.refresh(force: true)
        XCTAssertEqual(usage.tools.map(\.kind), [.claudeCode])
        XCTAssertFalse(usage.nothingFound)

        usage.revoke()
        XCTAssertFalse(usage.consented)
        XCTAssertFalse(usage.loaded)
        XCTAssertTrue(usage.tools.isEmpty)
        // Stopped: a refresh reads nothing until the next yes.
        await store.refresh(force: true)
        XCTAssertTrue(usage.tools.isEmpty)
    }

    func testUsageIsABarItemOfCoralsOwnBeforeNeedsYou() {
        XCTAssertEqual(LayoutElement.usage.name, "coral/usage")
        XCTAssertEqual(LayoutElement.usage.slots, [.topbar])
        let trailing = CoralLayout.coral.topbar.trailing
        XCTAssertEqual(trailing.firstIndex(of: .usage).map { $0 + 1 }, trailing.firstIndex(of: .needsYou))
    }
}
