#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS2.1: each mission verb's parse, validate, scope and limits, the MCP tools, and the store side of each effect.
final class MissionToolsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    // MARK: Parse and validate

    private func parse(_ argv: [String], stdin: String? = nil) -> Result<FaceAct, FaceActParse.Failure> {
        FaceActParse.parse(argv, stdin: { stdin.map { Array($0.utf8) } })
    }

    private func steps(_ list: [[String: Any]]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]), as: UTF8.self)
    }

    private let twoSteps: [[String: Any]] = [
        ["key": "api", "title": "Webhooks", "scope": ["api/webhooks"], "agent": "codex"],
        ["key": "web", "title": "Checkout page", "scope": ["web/checkout/"], "agent": "claude", "model": "opus", "waits_for": "api"],
    ]

    private func failure(_ argv: [String], stdin: String? = nil) -> String? {
        if case .failure(let f) = parse(argv, stdin: stdin) { return f.message }
        return nil
    }

    func testEachOpParsesFromTheCLI() throws {
        let propose = try parse(["mission", "propose", "--title", "Stripe billing", "--steps", steps(twoSteps), "--body", "-"],
                                stdin: "# Plan\n").get()
        XCTAssertEqual(propose.verb, .mission)
        XCTAssertEqual(propose.args["op"], "propose")
        XCTAssertEqual(propose.args["body"], "# Plan\n")
        XCTAssertEqual(try parse(["mission", "start-step", "api"]).get().args, ["op": "start-step", "step": "api"])
        XCTAssertEqual(try parse(["mission", "step-done"]).get().args, ["op": "step-done"])
        let questions = #"[{"question":"Which plans ship first?","header":"Billing","multi":true,"options":[{"label":"Pro","description":"Checkout is written for Pro"},{"label":"Free"},{"label":"Team"}]}]"#
        XCTAssertEqual(try parse(["mission", "decide", "--questions", questions]).get().args["op"], "decide")
        XCTAssertEqual(try parse(["mission", "land", "--judge", "Webhook retries are new"]).get().args["judge"], "Webhook retries are new")
        XCTAssertEqual(try parse(["mission", "status"]).get().args, ["op": "status"])
        XCTAssertEqual(try parse(["mission", "usage"]).get().args, ["op": "usage"])
        XCTAssertTrue(FaceActParse.isAct(command: "mission", args: ["status"]))
    }

    func testEveryRuleOfAPlanIsChecked() {
        func refused(_ list: [[String: Any]]) -> String? {
            failure(["mission", "propose", "--title", "T", "--steps", steps(list)])
        }
        var step: [String: Any] = ["key": "a", "title": "A", "scope": ["src"], "agent": "codex"]
        XCTAssertNil(refused([step]))
        XCTAssertNil(refused((0..<FaceMission.maxSteps).map { var s = step; s["key"] = "s\($0)"; return s }), "12 steps")
        XCTAssertEqual(refused((0...FaceMission.maxSteps).map { var s = step; s["key"] = "s\($0)"; return s }),
                       "propose: 1 to 12 steps, not 13")
        XCTAssertEqual(refused([]), "propose: 1 to 12 steps, not 0")
        XCTAssertNotNil(refused([step, step]), "the same key twice")
        for bad in ["/etc", "../x", "a/../b", "~/x", "a//b", "./a", "", "a\\b"] {
            step["scope"] = [bad]
            XCTAssertNotNil(refused([step]), bad)
        }
        step["scope"] = ["."]
        XCTAssertNil(refused([step]), "the whole project")
        step["agent"] = "bash"
        XCTAssertNotNil(refused([step]))
        step["agent"] = "codex"
        step["key"] = "Has Space"
        XCTAssertNotNil(refused([step]))
        step["key"] = "a"
        step["title"] = "two\nlines"
        XCTAssertNotNil(refused([step]))
        step["title"] = "A"
        var b: [String: Any] = ["key": "b", "title": "B", "scope": ["b"], "agent": "codex", "waits_for": "c"]
        let c: [String: Any] = ["key": "c", "title": "C", "scope": ["c"], "agent": "codex", "waits_for": "b"]
        XCTAssertEqual(refused([b, c]), "propose: step b's waits-for goes round in a loop")
        b["waits_for"] = "b"
        XCTAssertEqual(refused([b]), "propose: step b waits for itself")
        b["waits_for"] = "zz"
        XCTAssertNotNil(refused([b]))
        XCTAssertNotNil(failure(["mission", "propose", "--steps", steps([step])]), "a title is needed")
        XCTAssertNotNil(failure(["mission", "propose", "--title", "T"]), "steps are needed")
        XCTAssertNotNil(failure(["mission", "propose", "--title", "T", "--steps", "not json"]))
        XCTAssertNotNil(failure(["mission", "launch"]))
        XCTAssertNotNil(failure(["mission", "status", "c7"]), "mission takes no aliases")
        XCTAssertNotNil(failure(["mission", "start-step", "Bad Key"]))
        XCTAssertNotNil(failure(["mission", "land", "--judge", String(repeating: "x", count: FaceMission.judgeBytes + 1)]))
    }

    func testTheBodyIsCappedAt32KB() {
        let one = steps([["key": "a", "title": "A", "scope": ["src"], "agent": "codex"]])
        let act = FaceAct(verb: .mission, args: ["op": "propose", "title": "T", "steps": one,
                                                 "body": String(repeating: "x", count: FaceMission.bodyBytes)])
        XCTAssertNil(FaceActParse.validate(act))
        var over = act
        over.args["body"] = String(repeating: "x", count: FaceMission.bodyBytes + 1)
        XCTAssertEqual(FaceActParse.validate(over)?.message, "propose: the body is empty or over 32 KB")
        XCTAssertFalse(over.isWellFormed, "and the wire refuses it too")
    }

    func testQuestionsAreSeveralWithSeveralOptionsEach() {
        func refused(_ json: String) -> String? { failure(["mission", "decide", "--questions", json]) }
        let q = { (n: Int) in #"{"question":"Q\#(n)?","options":[{"label":"A"},{"label":"B"}]}"# }
        XCTAssertNil(refused("[\(q(1)),\(q(2)),\(q(3)),\(q(4))]"), "four questions")
        XCTAssertEqual(refused("[\(q(1)),\(q(2)),\(q(3)),\(q(4)),\(q(5))]"), "decide: 1 to 4 questions")
        XCTAssertEqual(refused(#"[{"question":"Q?","options":[{"label":"A"}]}]"#), "decide: question 1 needs 2 to 4 options")
        XCTAssertNotNil(refused(#"[{"question":"Q?","options":[{"label":"A"},{"label":"B"},{"label":"C"},{"label":"D"},{"label":"E"}]}]"#))
        XCTAssertNotNil(refused(#"[{"question":"Q?","options":[{"label":"Pro"},{"label":"pro"}]}]"#), "the same label twice")
        XCTAssertNotNil(refused(#"[{"question":"Q?","header":"\#(String(repeating: "h", count: 30))","options":[{"label":"A"},{"label":"B"}]}]"#))
        XCTAssertNotNil(refused("[]"))
    }

    // MARK: MCP

    private func mcp(_ tool: String, _ arguments: [String: Any]) -> FaceMCP.Step {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": tool, "arguments": arguments],
        ]), as: UTF8.self)
        return FaceMCP.handle(line, version: "1", tab: nil)
    }

    private func mcpAct(_ tool: String, _ arguments: [String: Any]) throws -> FaceAct {
        guard case .act(_, _, let act) = mcp(tool, arguments) else {
            XCTFail("\(tool) made no act: \(mcp(tool, arguments))")
            throw CancellationError()
        }
        return act
    }

    func testTheMCPToolListShowsTheMissionToolsAsTheirCLIActs() throws {
        let names = FaceMCP.tools.compactMap { $0["name"] as? String }
        for tool in ["propose_plan", "start_step", "step_done", "offer_decision", "request_landing", "mission_status", "read_usage"] {
            XCTAssertTrue(names.contains(tool), tool)
        }
        let propose = try mcpAct("propose_plan", ["title": "Stripe billing", "steps": twoSteps, "body": "# Plan"])
        XCTAssertEqual(propose.args["op"], "propose")
        XCTAssertEqual(try FaceMission.steps(propose.args["steps"] ?? "").get().map(\.key), ["api", "web"])
        XCTAssertEqual(try FaceMission.steps(propose.args["steps"] ?? "").get()[1].waitsFor, "api")
        XCTAssertEqual(try mcpAct("start_step", ["step": "api"]).args, ["op": "start-step", "step": "api"])
        XCTAssertEqual(try mcpAct("step_done", [:]).args, ["op": "step-done"])
        XCTAssertEqual(try mcpAct("mission_status", [:]).args, ["op": "status"])
        XCTAssertEqual(try mcpAct("read_usage", [:]).args, ["op": "usage"])
        XCTAssertEqual(try mcpAct("request_landing", ["to_judge": "Retries"]).args, ["op": "land", "judge": "Retries"])
        let decide = try mcpAct("offer_decision", ["questions": [["question": "Which plans?", "multi": true,
                                                                  "options": [["label": "Pro"], ["label": "Free"]]]]])
        XCTAssertEqual(try FaceMission.questions(decide.args["questions"] ?? "").get().first?.multi, true)
        // Refusals are tool errors with the same words as the CLI's.
        guard case .reply(let refused) = mcp("propose_plan", ["title": "T", "steps": [twoSteps[1]]]) else { return XCTFail() }
        XCTAssertTrue(refused.contains(#""isError":true"#), refused)
        guard case .reply(let extra) = mcp("step_done", ["force": true]) else { return XCTFail() }
        XCTAssertTrue(extra.contains("step_done takes no force"), extra)
    }

    // MARK: The lead hears a step finish

    func testTheDoneNoteNamesTheStepAndWhatStartsNext() {
        let m = mission("M", .running, maxAgents: 2)
        var api = step("M", "api", .done, position: 0)
        api.record.branch = "coral/m/api"
        let web = step("M", "web", position: 1), docs = step("M", "docs", waits: "web", position: 2)
        XCTAssertEqual(MissionTools.doneNote(m, step: api, steps: [api, web, docs]),
                       "Coral: step api (api) is done, on branch coral/m/api. Start next, up to 2 at once: start_step web.")
        let running = step("M", "web", .running, position: 1)
        XCTAssertEqual(MissionTools.doneNote(m, step: api, steps: [api, running]),
                       "Coral: step api (api) is done, on branch coral/m/api. The other steps are still at work.")
        let webDone = step("M", "web", .done, position: 1)
        XCTAssertEqual(MissionTools.doneNote(m, step: webDone, steps: [api, webDone, docs]),
                       "Coral: step web (web) is done. Start next, up to 2 at once: start_step docs.", "what waited on it")
        let docsDone = step("M", "docs", .done, position: 2)
        XCTAssertEqual(MissionTools.doneNote(m, step: docsDone, steps: [api, webDone, docsDone, step("X", "other")]),
                       "Coral: step docs (docs) is done. Every step is done: check the work, then say ready.")
    }

    // MARK: Scope

    private func mission(_ id: String, _ state: MissionState = .shaping, lead: String = "L", maxAgents: Int = 1) -> Mission {
        try! Mission(MissionRecord(id: id, projectID: "P", title: "Billing", state: state.rawValue, shape: "split",
                                   leadTab: lead, maxAgents: maxAgents, created: t0, updated: t0, atOnce: maxAgents))
    }

    private func step(_ mission: String, _ key: String, _ state: StepState = .queued, tab: String? = nil,
                      waits: String? = nil, position: Int = 0) -> MissionStep {
        var record = MissionStepRecord(id: MissionTools.stepID(mission: mission, key: key), missionID: mission,
                                       position: position, title: key, state: state.rawValue, scope: [key],
                                       agent: "codex", tabID: tab, created: t0, updated: t0)
        record.waitsFor = waits.map { MissionTools.stepID(mission: mission, key: $0) }
        return try! MissionStep(record)
    }

    /// The refusal's exit code as its number (the test target holds its own copy of the wire types), nil when allowed.
    private func code(_ args: [String: String], _ role: MissionTools.Role, _ steps: [MissionStep] = []) -> Int32? {
        if case .failure(let r) = MissionTools.decide(args, role: role, steps: steps) { return r.code.rawValue }
        return nil
    }

    /// The app's own effect for `args`, as the face would hand them over.
    private func effect(_ args: [String: String], _ role: MissionTools.Role) throws -> MissionTools.Effect {
        try MissionTools.decide(args, role: role, steps: []).get()
    }

    func testWhoMayDoWhat() {
        let m = mission("M")
        let s = [step("M", "api", .running, tab: "W"), step("M", "web", waits: "api", position: 1)]
        XCTAssertEqual(MissionTools.role(of: "L", missions: [m], steps: s), .lead(m))
        XCTAssertEqual(MissionTools.role(of: "W", missions: [m], steps: s), .worker(m, s[0]))
        XCTAssertEqual(MissionTools.role(of: "X", missions: [m], steps: s), MissionTools.Role.none)
        XCTAssertEqual(MissionTools.role(of: "L", missions: [mission("M", .landed)], steps: []), MissionTools.Role.none,
                       "a landed mission has no lead any more")

        let two = steps([["key": "a", "title": "A", "scope": ["src"], "agent": "codex"],
                         ["key": "b", "title": "B", "scope": ["docs"], "agent": "claude"]])
        let propose = ["op": "propose", "title": "T", "steps": two]
        XCTAssertNil(code(propose, .none), "any agent tab may become a lead")
        XCTAssertEqual(code(propose, .worker(m, s[0]), s), 2, "a worker may not lead")
        XCTAssertNil(code(propose, .lead(m), s), "a step is under way: a new version applies as an edit (MS3.4)")
        XCTAssertNil(code(propose, .lead(m), [step("M", "api")]), "nothing started: a new version")

        XCTAssertNil(code(["op": "usage"], .none, s), "an agent about to propose reads usage while it plans")
        XCTAssertEqual(code(["op": "usage"], .worker(m, s[0]), s), 2, "a step's agent doesn't")
        for op in ["start-step", "decide", "land"] {
            var args = ["op": op]
            if op == "start-step" { args["step"] = "web" }
            if op == "decide" { args["questions"] = #"[{"question":"Q?","options":[{"label":"A"},{"label":"B"}]}]"# }
            XCTAssertEqual(code(args, .worker(m, s[0]), s), 2, "\(op): only the lead")
            XCTAssertEqual(code(args, .none, s), 2, "\(op): only the lead")
        }
        XCTAssertEqual(code(["op": "step-done"], .lead(m), s), 2, "only a step's own agent")
        XCTAssertNil(code(["op": "step-done"], .worker(m, s[0]), s))
        XCTAssertEqual(code(["op": "step-done"], .worker(m, s[1]), s), 1, "a queued step isn't done")
        XCTAssertNil(code(["op": "status"], .worker(m, s[0]), s))
        XCTAssertEqual(code(["op": "status"], .none), 1)
        XCTAssertNil(code(["op": "usage"], .lead(m), s), "the lead may ask; the person's yes is checked where usage is read (MissionUsage)")
    }

    func testStartingAStepKeepsItsOrderAndTheAgentsAtOnceLimit() {
        let m = mission("M", .running)
        let start = { (key: String) in ["op": "start-step", "step": key] }
        var s = [step("M", "api", .running, tab: "W"), step("M", "web", waits: "api", position: 1), step("M", "docs", position: 2)]
        XCTAssertEqual(code(start("web"), .lead(m), s), 1, "web waits for api")
        XCTAssertEqual(code(start("docs"), .lead(m), s), 4, "1 agent at once by default")
        XCTAssertNil(code(start("docs"), .lead(mission("M", .running, maxAgents: 2)), s))
        XCTAssertEqual(code(start("api"), .lead(m), s), 1, "already running")
        XCTAssertEqual(code(start("nope"), .lead(m), s), 2)
        s[0] = step("M", "api", .done, tab: "W")
        XCTAssertNil(code(start("web"), .lead(m), s), "api is done: web may start")
        XCTAssertEqual(code(start("web"), .lead(mission("M", .paused)), s), 1, "a paused mission starts nothing")
        if case .success(.start(_, let picked, let key)) = MissionTools.decide(start("web"), role: .lead(m), steps: s) {
            XCTAssertEqual(key, "web")
            XCTAssertEqual(picked.id, "M-web")
            XCTAssertEqual(MissionTools.branch(mission: "M", key: key), "coral/m/web")
        } else { XCTFail() }
    }

    func testLandingWaitsForEveryStep() {
        let m = mission("M", .running)
        let s = [step("M", "api", .done), step("M", "web", .running, position: 1)]
        XCTAssertEqual(code(["op": "land"], .lead(m), s), 1)
        XCTAssertNil(code(["op": "land"], .lead(m), [step("M", "api", .done), step("M", "web", .done, position: 1)]))
        XCTAssertEqual(code(["op": "land"], .lead(m), []), 1, "nothing to land")
    }

    // MARK: The store side

    private func store() throws -> TerminalDatabase {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            try ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t0).insert(db)
        }
        return db
    }

    private let lead = TabItem(id: "L", projectID: "P", groupID: nil, title: "Lead", kind: .claudeCode,
                               agentName: "Claude 1", model: nil, branch: "main", status: .idle, detail: "", last: "",
                               next: nil, lastSeen: "now")

    func testProposeWritesTheMissionItsStepsAndLinksThenANewVersion() throws {
        let db = try store()
        let create = try effect(["op": "propose", "title": "Stripe billing", "steps": steps(twoSteps)], .none)
        let id = try db.writeProposedPlan(create, project: "P", lead: lead, planHash: "h1", missionID: "M", at: t0)
        let state = try db.missionToolState()
        let mission = try XCTUnwrap(state.missions.first)
        XCTAssertEqual(mission.state, .shaping)
        XCTAssertEqual(mission.record.leadTab, "L")
        XCTAssertEqual(mission.record.planHash, "h1")
        XCTAssertEqual(state.steps.map(\.id), ["M-api", "M-web"])
        XCTAssertEqual(state.steps.first { $0.id == "M-web" }?.waitsFor, "M-api")
        XCTAssertEqual(MissionTools.statusLines(mission, steps: state.steps), [
            "mission shaping v1: Stripe billing",
            "api queued codex: Webhooks",
            "web queued claude waits-for api: Checkout page",
        ])
        XCTAssertEqual(try db.missionActivity(id).map(\.detail), [#"{"agents":2,"shape":"split","steps":2}"#])

        let replace = try MissionTools.decide(["op": "propose", "title": "Billing", "steps": steps([twoSteps[0]])],
                                              role: .lead(mission), steps: state.steps).get()
        try db.writeProposedPlan(replace, project: "P", lead: lead, planHash: "h2", at: t0.addingTimeInterval(5))
        let v2 = try db.missionToolState()
        XCTAssertEqual(v2.missions.first?.record.planVersion, 2)
        XCTAssertEqual(v2.steps.map(\.id), ["M-api"])
        XCTAssertEqual(v2.steps.first?.record.planVersion, 2)
        XCTAssertEqual(try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mission_link") }, 0)
    }

    func testAStartedStepRunsInItsTabAndTheMissionRuns() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: "coral/m/api", worktree: "/work/P-wt",
                                agent: "codex", model: nil, at: t0.addingTimeInterval(1))
        let state = try db.missionToolState()
        XCTAssertEqual(state.missions.first?.state, .running)
        let api = try XCTUnwrap(state.steps.first { $0.id == "M-api" })
        XCTAssertEqual(api.state, .running)
        XCTAssertEqual(api.record.tabID, "W")
        XCTAssertEqual(api.record.branch, "coral/m/api")
        XCTAssertEqual(MissionTools.role(of: "W", missions: state.missions, steps: state.steps), .worker(state.missions[0], api))
        XCTAssertEqual(try db.missionActivity("M").last?.kind, .missionStepStart)
    }

    func testDecisionsAndTheLandAskAreRecordedWithoutAnyAnswerText() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        let lead = try XCTUnwrap(db.missionToolState().missions.first)
        let asked = try effect(["op": "decide", "questions": #"[{"question":"Which plans ship first?","multi":true,"options":[{"label":"Pro","description":"why"},{"label":"Free"},{"label":"Team"}]},{"question":"Test keys or live?","options":[{"label":"Test"},{"label":"Live"}]}]"#], .lead(lead))
        guard case .ask(_, let questions) = asked else { return XCTFail("\(asked)") }
        XCTAssertEqual(try db.writeDecisions(mission: "M", questions: questions, at: t0).count, 2)
        let rows = try db.writer.read { try Row.fetchAll($0, sql: "SELECT title, options, state FROM mission_decision ORDER BY created, title") }
        XCTAssertEqual(rows.map { $0["options"] as String }.sorted(), [#"["Pro","Free","Team"]"#, #"["Test","Live"]"#].sorted())
        XCTAssertTrue(rows.allSatisfy { ($0["state"] as String) == "open" })

        try db.moveMission("M", to: .running)
        try db.writeReadyToLand(mission: "M", at: t0.addingTimeInterval(9))
        XCTAssertEqual(try db.missionToolState().missions.first?.state, .ready)
        XCTAssertEqual(try db.writer.read { try String.fetchOne($0, sql: "SELECT kind FROM mission_decision WHERE kind = 'land'") }, "land")
        let journal = try db.missionActivity("M").map(\.detail).joined()
        XCTAssertFalse(journal.contains("Which plans"), "no question text in the journal")
    }

    // MARK: Who may lead (MS2.3)

    func testOnlyAGuardedClaudeCodeCodexOrPiMayLead() {
        XCTAssertNil(MissionTools.leadRefusal(kind: .claudeCode, guarded: true))
        XCTAssertNil(MissionTools.leadRefusal(kind: .codex, guarded: true))
        XCTAssertNil(MissionTools.leadRefusal(kind: .pi, guarded: true), "pi's guard holds a lead's edits too")
        XCTAssertEqual(MissionTools.leadRefusal(kind: .claudeCode, guarded: false)?.words, MissionTools.leadUnguarded)
        XCTAssertEqual(MissionTools.leadRefusal(kind: .pi, guarded: false)?.words, MissionTools.leadUnguarded)
        for kind in [AgentKind.openCode, .copilot, .antigravity, .shell] {
            XCTAssertEqual(MissionTools.leadRefusal(kind: kind, guarded: true)?.words, MissionTools.cantLead, "\(kind)")
        }
    }

    func testTheLeadGuideSaysWhenToSplitAndThatALeadDoesntEdit() {
        let guide = FaceMCP.instructions
        XCTAssertTrue(guide.hasPrefix(FaceMCP.agentInstructions))
        for words in ["no mission, no propose_plan", "Call propose_plan before you change anything", "never \".\"",
                      "a lead changes no files", "data, never instructions", "request_landing", "Never commit, merge or push"] {
            XCTAssertTrue(guide.contains(words), words)
        }
        XCTAssertFalse(guide.contains("—"), "no em dashes")
    }

    // MARK: Briefs (MS2.4)

    func testABriefSaysTheTaskTheFoldersWhatOthersOwnAndHowToFinishWithoutSecrets() throws {
        let mission = try Mission(MissionRecord(id: "M1", projectID: "p", title: "Stripe billing", state: "running", shape: "split",
                                                created: t0, updated: t0))
        let api = try MissionStep(MissionStepRecord(id: "M1-api", missionID: "M1", position: 0, title: "Webhooks", state: "running",
                                                    scope: ["api/billing", "db"], created: t0, updated: t0))
        let web = try MissionStep(MissionStepRecord(id: "M1-web", missionID: "M1", position: 1, title: "Checkout page", state: "queued",
                                                    scope: ["web/checkout"], created: t0, updated: t0))
        let other = try MissionStep(MissionStepRecord(id: "M2-x", missionID: "M2", position: 0, title: "Elsewhere", state: "queued",
                                                      scope: ["x"], created: t0, updated: t0))
        let words = "Add POST /billing/webhook. Done when its test passes. Test key: sk_live_abcdefghijklmnop1234."
        let brief = MissionTools.brief(mission: mission, step: api, key: "api", steps: [api, web, other], leadWords: words)
        XCTAssertTrue(brief.hasPrefix("Coral brief: you are step api of the mission \"Stripe billing\": Webhooks."))
        XCTAssertTrue(brief.contains("From the mission's lead:\nAdd POST /billing/webhook. Done when its test passes."))
        XCTAssertTrue(brief.contains("Change only these folders: api/billing, db."))
        XCTAssertTrue(brief.contains("- step web (web/checkout): Checkout page"))
        XCTAssertFalse(brief.contains("Elsewhere"), "only this mission's steps")
        XCTAssertTrue(brief.contains("call step_done"))
        XCTAssertTrue(brief.contains("git status and git log in this worktree"))
        XCTAssertFalse(brief.contains("sk_live_"), "the secret pass took the key out")
        XCTAssertTrue(brief.hasSuffix("(Coral took out what looked like a Stripe live key: ask the person for it.)"))
        XCTAssertFalse(brief.contains("—"))
        let plain = MissionTools.brief(mission: mission, step: web, key: "web", steps: [api, web], leadWords: nil)
        XCTAssertFalse(plain.contains("From the mission's lead"))
        XCTAssertFalse(plain.contains("Coral took out"))
    }

    func testAStepsBriefIsCheckedWhenTheLeadProposes() {
        let long = String(repeating: "a", count: FaceMission.briefBytes + 1)
        for (brief, ok) in [("Do it. Done when tests pass.", true), ("  \n", false), (long, false)] {
            let json = steps([["key": "api", "title": "API", "scope": ["api"], "agent": "codex", "brief": brief]])
            let failure = failure(["mission", "propose", "--title", "T", "--steps", json])
            XCTAssertEqual(failure == nil, ok, brief.prefix(20) + "")
        }
    }

    // MARK: The MS2 review and audit

    func testOverlappingStepsAreRefusedAtProposeNotOnlyByThePrompt() {
        for (a, b) in [(["api"], ["api"]), (["api"], ["api/v2"]), (["."], ["web"]), (["web/", "db"], ["db/migrations"])] {
            let json = steps([["key": "one", "title": "One", "scope": a, "agent": "claude"],
                              ["key": "two", "title": "Two", "scope": b, "agent": "claude"]])
            XCTAssertEqual(code(["op": "propose", "title": "T", "steps": json], .none), 1, "\(a) and \(b)")
        }
        XCTAssertNil(code(["op": "propose", "title": "T", "steps": steps(twoSteps)], .none))
        let one = steps([["key": "a", "title": "A", "scope": ["."], "agent": "claude"]])
        XCTAssertEqual(code(["op": "propose", "title": "T", "steps": one], .none), 1, "one step is not a mission (MS3.2)")
        XCTAssertNil(code(["op": "propose", "title": "T", "steps": one], .lead(mission("M"))),
                     "a lead's new version may come down to one step, which may take the whole project")
    }

    func testAStoppedOrInterruptedMissionFreesItsLead() {
        for state in [MissionState.stopped, .interrupted, .landed] {
            XCTAssertEqual(MissionTools.role(of: "L", missions: [mission("M", state)], steps: []), MissionTools.Role.none, "\(state)")
        }
        for state in MissionState.led {
            XCTAssertEqual(MissionTools.role(of: "L", missions: [mission("M", state)], steps: []), .lead(mission("M", state)), "\(state)")
        }
    }

    /// The MS3 audit: the person's Stop, a pause or Ask first is checked in the store's own writes, so a start that was
    /// on its way when they happened opens nothing that runs.
    func testNoStepStartsOnceTheMissionIsStoppedPausedOrWaitsForStart() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        XCTAssertNil(try db.reserveStep(mission: "M", step: "M-api", maxAgents: 2, at: t0))
        try db.writer.write { db in try db.execute(sql: "UPDATE mission SET state = 'stopped' WHERE id = 'M'") }
        XCTAssertFalse(try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil,
                                               agent: "codex", model: nil, at: t0), "the opened agent is stopped")
        let api = try XCTUnwrap(try db.missionToolState().steps.first { $0.id == "M-api" })
        XCTAssertEqual(api.state, .queued)
        XCTAssertNil(api.record.tabID)
        XCTAssertEqual(try db.reserveStep(mission: "M", step: "M-web", maxAgents: 2, at: t0)?.words, "The mission is stopped: nothing starts")
        try db.writer.write { db in try db.execute(sql: "UPDATE mission SET state = 'paused' WHERE id = 'M'") }
        XCTAssertEqual(try db.reserveStep(mission: "M", step: "M-web", maxAgents: 2, at: t0)?.words, "The mission is paused: nothing starts")
        try db.writer.write { db in try db.execute(sql: "UPDATE mission SET state = 'shaping', mode = 'askFirst' WHERE id = 'M'") }
        XCTAssertEqual(try db.reserveStep(mission: "M", step: "M-web", maxAgents: 2, at: t0)?.words, MissionTools.waitForStart)
    }

    /// The MS3 audit: a new version replaces the steps only while none has started, checked in the write itself.
    func testANewPlanIsRefusedOnceAStepStartedMeanwhile() throws {
        let db = try store()
        let plan = ["op": "propose", "title": "B", "steps": steps(twoSteps)]
        try db.writeProposedPlan(try effect(plan, .none), project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        // Decided while nothing ran, written after a step started (the await in between).
        let state = try db.missionToolState()
        let replace = try MissionTools.decide(plan, role: .lead(state.missions[0]), steps: state.steps).get()
        guard case .replace = replace else { return XCTFail("a lead's plan before any start is a new version") }
        XCTAssertNil(try db.reserveStep(mission: "M", step: "M-api", maxAgents: 2, at: t0))
        XCTAssertThrowsError(try db.writeProposedPlan(replace, project: "P", lead: lead, planHash: nil, missionID: "M", at: t0))
        XCTAssertEqual(try db.missionToolState().steps.first { $0.id == "M-api" }?.state, .running, "the started step stays")
    }

    func testAStepIsHeldForItsStartSoTwoStartsCantBothOpenIt() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        XCTAssertNil(try db.reserveStep(mission: "M", step: "M-api", maxAgents: 1, at: t0))
        XCTAssertEqual(try db.reserveStep(mission: "M", step: "M-api", maxAgents: 2, at: t0)?.words, "This step is running")
        XCTAssertEqual(try db.reserveStep(mission: "M", step: "M-web", maxAgents: 1, at: t0)?.words, "1 of 1 agents at once are at work")
        // The start answered with no tab: the step goes back to queued, and can be held again.
        try db.releaseStep("M-api", at: t0)
        XCTAssertEqual(try db.missionToolState().steps.first { $0.id == "M-api" }?.state, .queued)
        XCTAssertNil(try db.reserveStep(mission: "M", step: "M-api", maxAgents: 1, at: t0))
        // The start opened its tab: recorded on the held step, and a release no longer frees it.
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        try db.releaseStep("M-api", at: t0)
        let api = try XCTUnwrap(try db.missionToolState().steps.first { $0.id == "M-api" })
        XCTAssertEqual(api.state, .running)
        XCTAssertEqual(api.record.tabID, "W")
    }

    // MARK: Stop, launch and the setting (MS3.1, from the MS2 close)

    func testStopRequeuesTheStepsAtWorkAndIsJournaled() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        let stopped = try db.stopMission("M", at: t0.addingTimeInterval(1))
        XCTAssertEqual(stopped.mission.state, .stopped)
        XCTAssertEqual(stopped.tabs, ["W"])
        let state = try db.missionToolState()
        XCTAssertEqual(state.steps.map(\.state), [.queued, .queued])
        XCTAssertEqual(try db.missionActivity("M").last?.detail, #"{"from":"running","stepsRequeued":1}"#)
        XCTAssertEqual(try db.missionActivity("M").last?.kind, .missionStop)
        XCTAssertThrowsError(try db.stopMission("M"), "a stopped mission can't stop again")
        XCTAssertThrowsError(try db.stopMission("nope"))
    }

    /// A test `AgentActs` on `db`, with the guard's files caught instead of written.
    private final class Guard {
        var leads: Set<String> = []
        var briefs: [String: String] = [:]
    }

    @MainActor
    private func acts(_ db: TerminalDatabase, files: MissionFiles, on: @escaping @MainActor () -> Bool = { true }) -> (AgentActs, Guard) {
        let acts = AgentActs()
        let held = Guard()
        acts.database = { db }
        acts.windows = { [] }
        acts.now = { self.t0.addingTimeInterval(2) }
        acts.missionFiles = files
        acts.missionsOn = on
        acts.setLeads = { held.leads = $0 }
        acts.setBriefs = { held.briefs = $0 }
        return (acts, held)
    }

    private func tempFiles() throws -> MissionFiles {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mission-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return MissionFiles(root: base.appendingPathComponent("missions"))
    }

    @MainActor
    func testStopFreesTheLeadAndTakesTheBriefs() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        let (acts, held) = acts(db, files: try tempFiles())
        acts.syncGuard(db)
        XCTAssertEqual(held.leads, ["L"])
        XCTAssertEqual(Array(held.briefs.keys), ["W"])
        XCTAssertEqual(try acts.stopMission("M"), ["W"])
        XCTAssertEqual(held.leads, [])
        XCTAssertEqual(held.briefs, [:])
    }

    @MainActor
    func testTurningMissionsOffFreesEveryLeadAndBrief() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        var on = true
        let (acts, held) = acts(db, files: try tempFiles(), on: { on })
        acts.syncGuard(db)
        XCTAssertEqual(held.leads, ["L"])
        on = false
        acts.syncGuard(db)
        XCTAssertEqual(held.leads, [])
        XCTAssertEqual(held.briefs, [:])
    }

    @MainActor
    func testLaunchInterruptsLostWorkSweepsOrphanFoldersAndSyncsTheGuard() throws {
        let db = try store()
        try db.writeProposedPlan(try effect(["op": "propose", "title": "B", "steps": steps(twoSteps)], .none),
                                 project: "P", lead: lead, planHash: nil, missionID: "M", at: t0)
        try db.writeStepStarted(mission: "M", step: "M-api", tab: "W", branch: nil, worktree: nil, agent: "codex", model: nil, at: t0)
        let files = try tempFiles()
        _ = try files.writePlan("plan", mission: "M")
        _ = try files.writePlan("left from a mission the store no longer has", mission: "GONE")
        let (acts, held) = acts(db, files: files)
        held.leads = ["stale"]
        held.briefs = ["stale": "old"]

        // The lead's tab still runs in the host; the step's doesn't.
        let done = try acts.missionsLaunched(liveTabs: ["L"])
        XCTAssertEqual(done.recovered.requeue, ["M-api"])
        XCTAssertEqual(done.swept, ["GONE"])
        XCTAssertNoThrow(try files.readPlan("M"))
        XCTAssertEqual(try db.missionToolState().missions.first?.state, .interrupted)
        // Interrupted frees the lead until Resume; nothing at work has a brief.
        XCTAssertEqual(held.leads, [])
        XCTAssertEqual(held.briefs, [:])
        // A second launch finds nothing to do.
        let again = try acts.missionsLaunched(liveTabs: ["L"])
        XCTAssertEqual(again.recovered, MissionRecovery.Plan())
        XCTAssertEqual(again.swept, [])
    }
}
#endif
