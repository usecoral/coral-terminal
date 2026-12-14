#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS3.4: change it in words. The marks between two versions (15 fixture pairs, the task's Done-when), the lead's new
/// version as Edit's draft, the version the store keeps, Undo, and the card's words.
final class MissionChangeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    typealias S = MissionChange.Step
    typealias M = MissionChange.Mark

    private func s(_ key: String, _ title: String? = nil, _ scope: [String]? = nil, agent: String? = "claude",
                   model: String? = nil, waits: String? = nil) -> S {
        S(key: key, title: title ?? key.capitalized, scope: scope ?? [key], agent: agent, model: model, waitsFor: waits)
    }

    /// The plan before every fixture: checkout (Opus), webhooks (Codex), review waits for webhooks.
    private var v1: [S] {
        [s("checkout", "Checkout page", ["web"], model: "claude-opus-5-5"),
         s("webhooks", "Webhooks", ["api"], agent: "codex", model: "gpt-5.5"),
         s("review", "Review", ["docs"], agent: "codex", waits: "webhooks")]
    }

    private struct Fixture {
        var name: String
        var new: [S]
        var marks: [String: [M]]
        var removed: [String] = []
        var count: Int
    }

    private var fixtures: [Fixture] {
        var f: [Fixture] = []
        func with(_ change: (inout [S]) -> Void) -> [S] { var n = v1; change(&n); return n }
        f.append(Fixture(name: "nothing changed", new: v1, marks: [:], count: 0))
        f.append(Fixture(name: "model changed (M1.3's was Opus)",
                         new: with { $0[0].model = "claude-sonnet-5-5" },
                         marks: ["checkout": [.agent(was: "Opus")]], count: 1))
        f.append(Fixture(name: "agent changed", new: with { $0[1].agent = "claude"; $0[1].model = nil },
                         marks: ["webhooks": [.agent(was: "Codex")]], count: 1))
        f.append(Fixture(name: "model set where there was none", new: with { $0[2].model = "gpt-5.5" },
                         marks: ["review": [.agent(was: "default")]], count: 1))
        f.append(Fixture(name: "renamed", new: with { $0[0].title = "Checkout with taxes" },
                         marks: ["checkout": [.title(was: "Checkout page")]], count: 1))
        f.append(Fixture(name: "other folders", new: with { $0[1].scope = ["api", "db"] },
                         marks: ["webhooks": [.folders(was: "api/")]], count: 1))
        f.append(Fixture(name: "a new step that waits (M1.3's email receipt)",
                         new: with { $0.insert(s("email", "Email receipt", ["mail"], agent: "codex", waits: "webhooks"), at: 2) },
                         marks: ["email": [.new]], count: 1))
        f.append(Fixture(name: "a step dropped, and what waited for it",
                         new: with { $0.remove(at: 1); $0[1].waitsFor = nil },
                         marks: ["review": [.waits(was: nil, gone: true)]], removed: ["webhooks"], count: 2))
        f.append(Fixture(name: "waits for another step", new: with { $0[2].waitsFor = "checkout" },
                         marks: ["review": [.waits(was: 2, gone: false)]], count: 1))
        f.append(Fixture(name: "waits for none now", new: with { $0[2].waitsFor = nil },
                         marks: ["review": [.waits(was: 2, gone: false)]], count: 1))
        f.append(Fixture(name: "waits where it didn't", new: with { $0[1].waitsFor = "checkout" },
                         marks: ["webhooks": [.waits(was: nil, gone: false)]], count: 1))
        f.append(Fixture(name: "only the order", new: with { $0.swapAt(0, 1) }, marks: [:], count: 0))
        f.append(Fixture(name: "several marks on one step, in the card's order",
                         new: with { $0[0].model = "claude-sonnet-5-5"; $0[0].title = "Checkout"; $0[0].scope = ["web/src"] },
                         marks: ["checkout": [.agent(was: "Opus"), .title(was: "Checkout page"), .folders(was: "web/")]],
                         count: 1))
        f.append(Fixture(name: "a key renamed is a new step and a dropped one",
                         new: with { $0[0].key = "pay" },
                         marks: ["pay": [.new]], removed: ["checkout"], count: 2))
        f.append(Fixture(name: "M1.3 as drawn: Sonnet for checkout, an email receipt after webhooks, review after it",
                         new: with {
                             $0[0].model = "claude-sonnet-5-5"
                             $0.insert(s("email", "Email receipt", ["mail"], agent: "codex", waits: "webhooks"), at: 2)
                             $0[3].waitsFor = "email"
                         },
                         marks: ["checkout": [.agent(was: "Opus")], "email": [.new], "review": [.waits(was: 2, gone: false)]],
                         count: 3))
        return f
    }

    func testDiffMarksAreRightForFifteenFixturePairs() {
        XCTAssertEqual(fixtures.count, 15)
        for fixture in fixtures {
            let diff = MissionChange.diff(old: v1, new: fixture.new)
            XCTAssertEqual(diff.marks, fixture.marks, fixture.name)
            XCTAssertEqual(diff.removed.map(\.key), fixture.removed, fixture.name)
            XCTAssertEqual(diff.count, fixture.count, fixture.name)
        }
    }

    func testTagsAndSpokenWords() {
        XCTAssertEqual(M.new.tag, "New")
        XCTAssertEqual(M.agent(was: "Opus").tag, "was Opus")
        XCTAssertEqual(M.title(was: "Checkout page").tag, "renamed")
        XCTAssertEqual(M.folders(was: "api/").tag, "was api/")
        XCTAssertEqual(M.waits(was: 2, gone: false).tag, "waits changed")
        XCTAssertEqual(M.waits(was: 2, gone: false).spoken, "used to wait for step 2")
        XCTAssertEqual(M.waits(was: nil, gone: false).spoken, "didn't wait before")
        XCTAssertEqual(M.waits(was: nil, gone: true).spoken, "waited for a removed step")
        XCTAssertEqual(M.title(was: "Checkout page").spoken, "renamed from Checkout page")
    }

    func testModelWords() {
        XCTAssertEqual(MissionChange.modelWord("claude-opus-5-5"), "Opus")
        XCTAssertEqual(MissionChange.modelWord("Sonnet 5.5 · high"), "Sonnet")
        XCTAssertEqual(MissionChange.modelWord("gpt-5.5"), "GPT-5.5")
        XCTAssertEqual(MissionChange.modelWord("o4-mini"), "o4-mini")
        XCTAssertEqual(MissionChange.modelWord(nil), "default")
        XCTAssertEqual(MissionChange.agentWord("codex"), "Codex")
        XCTAssertEqual(MissionChange.agentWord(nil), "your default agent")
    }

    // MARK: The card's words

    func testAppliedAndTheOutcomeLine() {
        XCTAssertEqual(MissionChange.applied(.lead, count: 3), "Applied · 3 changes")
        XCTAssertEqual(MissionChange.applied(.undo, count: 1), "Undone · 1 change")
        var now = v1
        now[0].model = "claude-sonnet-5-5"
        let previous = MissionChange.Previous(number: 1, steps: v1, by: .lead, restarted: ["checkout"], kept: ["webhooks"])
        XCTAssertEqual(MissionChange.outcome(previous, now: now), "Checkout page restarted on Sonnet; Webhooks kept going")
        now[0].model = "claude-opus-5-5"
        now[0].title = "Checkout with taxes"
        XCTAssertEqual(MissionChange.outcome(previous, now: now), "Checkout with taxes restarted; Webhooks kept going")
        XCTAssertNil(MissionChange.outcome(.init(number: 1, steps: v1, by: .person, restarted: [], kept: []), now: v1))
    }

    func testTheLeadHearsWhatApplied() {
        let diff = MissionChange.diff(old: v1, new: fixtures[14].new)
        XCTAssertEqual(MissionChange.leadApplied(diff: diff, version: 2, restarted: ["checkout"], kept: ["webhooks"],
                                                 start: ["email"]),
                       ["applied v2: 3 changes",
                        "Coral restarted checkout with the new plan; don't start them again",
                        "webhooks kept working, untouched",
                        "start when they may: email"])
        XCTAssertTrue(MissionChange.leadWaits(version: 2, keys: ["checkout"])[0].hasPrefix("v2 waits for the person: checkout has work"))
    }

    // MARK: Drafts

    private var mission: Mission {
        try! Mission(MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: "running", shape: "split",
                                   leadTab: "L", maxAgents: 3, created: t0, updated: t0, atOnce: 2))
    }

    private func step(_ key: String, _ state: StepState, _ position: Int, _ scope: [String], agent: String = "claude",
                      model: String? = nil, tab: String? = nil, worktree: String? = nil, waits: String? = nil,
                      title: String? = nil) -> MissionStep {
        var record = MissionStepRecord(id: "M-\(key)", missionID: "M", position: position, title: title ?? key.capitalized,
                                       state: state.rawValue, scope: scope, agent: agent, model: model, tabID: tab,
                                       worktree: worktree, created: t0, updated: t0)
        record.waitsFor = waits.map { "M-\($0)" }
        return try! MissionStep(record)
    }

    private var steps: [MissionStep] {
        [step("checkout", .running, 0, ["web"], model: "claude-opus-5-5", tab: "W1", worktree: "/wt/checkout", title: "Checkout page"),
         step("webhooks", .running, 1, ["api"], agent: "codex", model: "gpt-5.5", tab: "W2", worktree: "/wt/webhooks"),
         step("review", .queued, 2, ["docs"], agent: "codex", waits: "webhooks")]
    }

    func testAVersionIsReadFromTheStoreSteps() {
        XCTAssertEqual(MissionChange.steps(steps, mission: "M"), [
            s("checkout", "Checkout page", ["web"], model: "claude-opus-5-5"),
            s("webhooks", "Webhooks", ["api"], agent: "codex", model: "gpt-5.5"),
            s("review", "Review", ["docs"], agent: "codex", waits: "webhooks"),
        ])
    }

    /// A lead's steps as Coral reads them from its propose.
    private func propose(_ json: String) -> MissionTools.Effect? {
        try? MissionTools.decide(["op": "propose", "title": "T", "steps": json], role: .none, steps: []).get()
    }

    func testTheLeadsVersionIsEditsDraftByKey() {
        guard case .create(_, let proposal, _)? = propose("""
            [{"key":"checkout","title":"Checkout page","scope":["web/"],"agent":"claude","model":"claude-sonnet-5-5"},
             {"key":"webhooks","title":"Webhooks","scope":["api"],"agent":"codex","model":"gpt-5.5"},
             {"key":"email","title":"Email receipt","scope":["mail"],"agent":"codex","waits_for":"webhooks"},
             {"key":"review","title":"Review","scope":["docs"],"agent":"codex","waits_for":"email"}]
            """) else { return XCTFail("propose") }
        let draft = MissionChange.draft(MissionChange.steps(proposal), mission: mission, steps: steps)
        XCTAssertEqual(draft.steps.map(\.id), ["M-checkout", "M-webhooks", "M-email", "M-review"])
        XCTAssertEqual(draft.steps.map(\.isNew), [false, false, true, false])
        XCTAssertEqual(draft.steps.map(\.folders), ["web/", "api/", "mail/", "docs/"])
        XCTAssertEqual(draft.steps[3].waitsFor, "M-email")
        let changes = MissionEdit.changes(original: steps, draft: draft)
        XCTAssertEqual(changes, ["M-checkout": .changed, "M-webhooks": .same, "M-email": .added, "M-review": .same])
        // Only checkout's agent restarts; webhooks keeps going (M1.3's "webhooks kept going").
        let plan = MissionEdit.plan(original: steps, draft: draft, hasWork: [], answers: [:])
        XCTAssertEqual(plan.acts, [.newAgent(step: "M-checkout", tab: "W1", folder: "/wt/checkout")])
        // With work, it waits for the person's keep or clean, as Edit does.
        XCTAssertEqual(MissionEdit.plan(original: steps, draft: draft, hasWork: ["M-checkout"], answers: [:]).asks, ["M-checkout"])
    }

    // MARK: Store

    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
            try mission.record.insert(db)
            for step in steps { try step.record.insert(db) }
            try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES ('M-review', 'M-webhooks')")
        }
        return db
    }

    private func apply(_ db: TerminalDatabase, _ version: [S], by: MissionChange.By) throws {
        let state = try db.missionToolState()
        let current = state.missions.first { $0.id == "M" }!
        let draft = MissionChange.draft(version, mission: current, steps: state.steps)
        let plan = MissionEdit.plan(original: state.steps, draft: draft, hasWork: [], answers: [:])
        try db.writeMissionEdit(draft, plan: plan, seen: MissionEdit.seen(state.steps, mission: "M"), by: by,
                                at: t0.addingTimeInterval(60))
    }

    func testANewVersionKeepsTheOneBeforeAndTheCardMarksIt() throws {
        let db = try store()
        try apply(db, fixtures[14].new, by: .lead)
        let previous = try XCTUnwrap(db.previousVersions(["M"])["M"])
        XCTAssertEqual(previous, .init(number: 1, steps: v1, by: .lead, restarted: ["checkout"], kept: ["webhooks"]))
        let state = try db.missionToolState()
        let card = MissionLiveContent(mission: state.missions[0], steps: state.steps, previous: previous)
        XCTAssertEqual(card.version, 2)
        XCTAssertEqual(card.change?.applied, "Applied · 3 changes")
        XCTAssertEqual(card.change?.previous, 1)
        XCTAssertEqual(card.change?.outcome, "Checkout page restarted on Sonnet; Webhooks kept going")
        XCTAssertEqual(card.rows.map(\.marks), [[.agent(was: "Opus")], [], [.new], [.waits(was: 2, gone: false)], []])
        XCTAssertEqual(card.previousRows.map(\.title), ["Checkout page", "Webhooks", "Review"])
        XCTAssertEqual(card.previousRows[2].waits, "waits for 2")
        XCTAssertTrue(card.spoken.contains("Version 2, applied, 3 changes"))
        XCTAssertTrue(card.spoken.contains("was Opus"))
    }

    func testUndoBringsTheVersionBeforeBackAsANewVersion() throws {
        let db = try store()
        try apply(db, fixtures[14].new, by: .lead)
        let previous = try XCTUnwrap(db.previousVersions(["M"])["M"])
        try apply(db, previous.steps, by: .undo)
        let state = try db.missionToolState()
        XCTAssertEqual(MissionChange.steps(state.steps, mission: "M"), v1)
        XCTAssertEqual(state.missions[0].record.planVersion, 3)
        let kept = try XCTUnwrap(db.previousVersions(["M"])["M"])
        XCTAssertEqual(kept.number, 2)
        XCTAssertEqual(kept.by, .undo)
        XCTAssertEqual(MissionChange.diff(old: kept.steps, new: v1).count, 3)
        // Undo again is the lead's version again: the store always holds the one before.
        try apply(db, kept.steps, by: .undo)
        XCTAssertEqual(MissionChange.steps(try db.missionToolState().steps, mission: "M"), fixtures[14].new)
    }

    func testACardShowsNoMarksWhenTheKeptVersionIsNotTheOneBefore() throws {
        var v3 = mission
        v3.record.planVersion = 3
        let card = MissionLiveContent(mission: v3, steps: steps,
                                      previous: .init(number: 1, steps: [], by: .lead, restarted: [], kept: []))
        XCTAssertNil(card.change)
        XCTAssertTrue(card.rows.allSatisfy(\.marks.isEmpty))
    }

    func testAReplaceBeforeAnyStepStartsKeepsTheVersionBeforeToo() throws {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
        }
        let lead = TabItem(id: "L", projectID: "P", groupID: nil, title: "Lead", kind: .claudeCode, agentName: "Claude 1",
                           model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        let create = try XCTUnwrap(propose(#"[{"key":"a","title":"A","scope":["a"],"agent":"claude"},{"key":"b","title":"B","scope":["b"],"agent":"claude"}]"#))
        let id = try db.writeProposedPlan(create, project: "P", lead: lead, planHash: nil, missionID: "X", at: t0)
        let shaping = try XCTUnwrap(db.missionToolState().missions.first)
        let json = #"[{"key":"a","title":"A","scope":["a"],"agent":"claude"},{"key":"b","title":"B","scope":["b"],"agent":"claude","model":"claude-sonnet-5-5"}]"#
        let replace = try MissionTools.decide(["op": "propose", "title": "T", "steps": json], role: .lead(shaping),
                                              steps: db.missionToolState().steps).get()
        guard case .replace(_, _, let second, _) = replace else { return XCTFail("nothing started: a replace") }
        try db.writeProposedPlan(replace, project: "P", lead: lead, planHash: nil, missionID: id, at: t0)
        let previous = try XCTUnwrap(db.previousVersions([id])[id])
        XCTAssertEqual(previous.number, 1)
        XCTAssertEqual(MissionChange.diff(old: previous.steps, new: MissionChange.steps(second)).marks,
                       ["b": [.agent(was: "default")]])
    }

    // MARK: The lead's propose

    func testALeadsProposeOnAMissionUnderWayIsANewVersion() {
        let args = ["op": "propose", "title": "Stripe billing", "steps": """
            [{"key":"checkout","title":"Checkout page","scope":["web"],"agent":"claude","model":"claude-sonnet-5-5"},
             {"key":"webhooks","title":"Webhooks","scope":["api"],"agent":"codex"}]
            """]
        guard case .success(.revise(let m, let s, _)) = MissionTools.decide(args, role: .lead(mission), steps: steps) else {
            return XCTFail("expected a new version")
        }
        XCTAssertEqual(m.id, "M")
        XCTAssertEqual(s.map(\.key), ["checkout", "webhooks"])
        let one = ["op": "propose", "title": "T", "steps": #"[{"key":"checkout","title":"C","scope":["web"],"agent":"claude"}]"#]
        guard case .failure(let refusal) = MissionTools.decide(one, role: .lead(mission), steps: steps) else {
            return XCTFail("one step under way is refused")
        }
        XCTAssertEqual(refusal.words, MissionTools.reviseOne)
        var stopped = mission
        stopped.record.state = MissionState.stopped.rawValue
        stopped.state = .stopped
        guard case .failure(let held) = MissionTools.decide(args, role: .lead(stopped), steps: steps) else {
            return XCTFail("a stopped mission's plan can't change")
        }
        XCTAssertEqual(held.words, MissionTools.underWay)
    }
}
#endif
