import XCTest
@testable import CoralTerminal

/// F.8: rules merged from several sources, the strictest winning, each rule keeping its source; the company's
/// rules from a configuration profile; and what the store, the rules files and the guard make of them.
@MainActor
final class RuleSourcesTests: XCTestCase {
    private var root: URL!
    private var guardFiles: AgentGuard { AgentGuard(folder: root.appendingPathComponent("guard")) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RuleSourcesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func layer(_ source: RuleSource, _ build: (inout PermissionRules) -> Void) -> RuleLayer {
        var rules = PermissionRules()
        build(&rules)
        return RuleLayer(source: source, rules: rules)
    }

    // MARK: Merge

    func testAnyNumberOfSourcesMergeAndTheStrictestWins() {
        let coral = layer(.coral) { _ in }
        let person = layer(.person) {
            $0.setTool("vercel", on: false)
            $0.setAction(server: "supabase", action: "list_tables", on: false)
        }
        let project = layer(.project) { $0.setCLI("gh", on: false) }
        let managed = layer(.managed) {
            $0.setAction(server: "supabase", action: "execute_sql", on: false)
            $0.setSecret("OPENAI_API_KEY", on: false)
        }
        let merged = RuleSources.merge([coral, person, project, managed])
        XCTAssertEqual(merged.rules.offTools, ["vercel"])
        XCTAssertEqual(merged.rules.offActions, ["supabase": ["list_tables", "execute_sql"]])
        XCTAssertEqual(merged.rules.offCLIs, ["gh"])
        XCTAssertEqual(merged.rules.offSecrets, ["OPENAI_API_KEY"])
        XCTAssertFalse(merged.allows(.tool("vercel")))
        XCTAssertFalse(merged.allows(.action(server: "supabase", name: "execute_sql")))
        XCTAssertTrue(merged.allows(.action(server: "supabase", name: "apply_migration")))
        XCTAssertTrue(merged.allows(.cli("vercel")))

        // Order doesn't matter: off in any source is off.
        XCTAssertEqual(RuleSources.merge([managed, project, person, coral]).rules, merged.rules)
        XCTAssertEqual(RuleSources.merge([]).rules, PermissionRules())
        XCTAssertEqual(RuleSources.merge([person]).rules, person.rules)
    }

    func testEveryRuleKeepsItsSourcesAndOnlyLockedOnesLock() {
        let person = layer(.person) { $0.setTool("supabase", on: false); $0.setCLI("gh", on: false) }
        let project = layer(.project) { $0.setCLI("gh", on: false) }
        let managed = layer(.managed) { $0.setTool("Supabase", on: false) }
        let merged = RuleSources.merge([person, project, managed])
        // The company's spelling matches the person's ignoring case, as the guard does.
        XCTAssertEqual(merged.sources(of: .tool("supabase")), [.person, .managed])
        XCTAssertEqual(merged.lockedBy(.tool("supabase")), .managed)
        XCTAssertEqual(merged.sources(of: .cli("gh")), [.person, .project])
        XCTAssertEqual(merged.lockedBy(.cli("gh")), .project)
        XCTAssertEqual(merged.sources(of: .cli("vercel")), [])
        XCTAssertNil(merged.lockedBy(.cli("vercel")))
        // An action under a tool that is off is the tool's rule: the action itself isn't locked.
        XCTAssertFalse(merged.allows(.action(server: "supabase", name: "list_tables")))
        XCTAssertNil(merged.lockedBy(.action(server: "supabase", name: "list_tables")))
        // The person's own switches never lock.
        XCTAssertNil(RuleSources.merge([person]).lockedBy(.tool("supabase")))
    }

    func testAPersonsSwitchCantTurnOnWhatAnotherSourceTurnedOff() {
        let person = layer(.person) { $0.setTool("supabase", on: true) }
        let managed = layer(.managed) { $0.setTool("supabase", on: false) }
        XCTAssertFalse(RuleSources.merge([managed, person]).allows(.tool("supabase")))
        XCTAssertFalse(RuleSources.merge([person, managed]).allows(.tool("supabase")))
    }

    func testBlocksEverythingTurnsEverySwitchOffAndLocksIt() {
        let merged = RuleSources.merge(person: PermissionRules(), managed: .unreadable)
        XCTAssertTrue(merged.blocksEverything)
        for target: PermissionTarget in [.tool("x"), .action(server: "x", name: "y"), .cli("gh"), .secret("KEY")] {
            XCTAssertFalse(merged.allows(target), "\(target)")
            XCTAssertEqual(merged.lockedBy(target), .managed, "\(target)")
        }
        XCTAssertFalse(merged.rules.isEmpty)
    }

    func testNoCompanyRulesChangeNothing() {
        var person = PermissionRules()
        person.setTool("vercel", on: false)
        let merged = RuleSources.merge(person: person, managed: .none)
        XCTAssertEqual(merged.rules, person)
        XCTAssertEqual(merged.layers.map(\.source), [.coral, .person])
    }

    func testBlocksEverythingIsWrittenOnlyWhenSet() throws {
        let plain = String(decoding: try JSONEncoder().encode(PermissionRules()), as: UTF8.self)
        XCTAssertFalse(plain.contains("blocksEverything"))
        let all = try JSONEncoder().encode(PermissionRules(blocksEverything: true))
        XCTAssertTrue(try JSONDecoder().decode(PermissionRules.self, from: all).blocksEverything)
    }

    // MARK: Company rules

    func testParseReadsEveryKey() {
        let parsed = ManagedRules.parse([
            "PermissionsVersion": 1,
            "OffTools": ["supabase"],
            "OffActions": ["github": ["merge_pull_request"]],
            "OffCLIs": ["vercel"],
            "OffSecrets": ["OPENAI_API_KEY"],
            "SomethingElse": true,
        ])
        var expected = PermissionRules()
        expected.setTool("supabase", on: false)
        expected.setAction(server: "github", action: "merge_pull_request", on: false)
        expected.setCLI("vercel", on: false)
        expected.setSecret("OPENAI_API_KEY", on: false)
        XCTAssertEqual(parsed, .rules(expected))
        XCTAssertEqual(ManagedRules.parse([:]), .none)
        XCTAssertEqual(ManagedRules.parse(["SomethingElse": 1]), .none)
        XCTAssertEqual(ManagedRules.parse(["OffTools": [String]()]), .rules(PermissionRules()))
    }

    /// A company file Coral can't read fails strict: everything off, never on.
    func testAnythingCoralCantReadFailsStrict() {
        let bad: [[String: Any]] = [
            ["PermissionsVersion": 2, "OffTools": ["supabase"]],
            ["PermissionsVersion": "1"],
            ["PermissionsVersion": true],
            ["PermissionsVersion": 1.5],
            ["OffTools": "supabase"],
            ["OffTools": ["supabase", 3]],
            ["OffTools": [""]],
            ["OffCLIs": ["GH"]],
            ["OffCLIs": ["gh; rm"]],
            ["OffSecrets": ["NOT-A-NAME"]],
            ["OffActions": ["supabase"]],
            ["OffActions": ["supabase": "execute_sql"]],
            ["OffActions": ["supabase": [""]]],
        ]
        for values in bad {
            XCTAssertEqual(ManagedRules.parse(values), .unreadable, "\(values)")
        }
    }

    func testReadFileTakesAPlistAndFailsStrictOnAnythingElse() throws {
        let good = root.appendingPathComponent("managed.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["OffTools": ["supabase"]], format: .xml,
                                                      options: 0)
        try data.write(to: good)
        XCTAssertEqual(ManagedRules.read(file: good), .rules(PermissionRules(offTools: ["supabase"])))

        let garbage = root.appendingPathComponent("garbage.plist")
        try Data("not a plist".utf8).write(to: garbage)
        XCTAssertEqual(ManagedRules.read(file: garbage), .unreadable)
        XCTAssertEqual(ManagedRules.read(file: root.appendingPathComponent("missing.plist")), .unreadable)
        let list = root.appendingPathComponent("list.plist")
        try PropertyListSerialization.data(fromPropertyList: ["supabase"], format: .xml, options: 0).write(to: list)
        XCTAssertEqual(ManagedRules.read(file: list), .unreadable)
    }

    /// The real reader takes forced values only. This Mac has no profile for Coral, and a value the person
    /// wrote with `defaults` isn't forced, so nothing reads as the company's.
    func testReadForcedIgnoresValuesThatArentForced() {
        XCTAssertFalse(CFPreferencesAppValueIsForced("OffTools" as CFString, ManagedRules.domain as CFString))
        XCTAssertEqual(ManagedRules.readForced(), .none)
    }

    // MARK: Page

    func testThePageShowsALockedActionUncheckedAndSaysWhoSetIt() {
        var person = PermissionRules()
        person.setAction(server: "supabase", action: "list_tables", on: false)
        let effective = RuleSources.merge(person: person, managed: .rules(PermissionRules(
            offActions: ["supabase": ["execute_sql"]])))
        XCTAssertEqual(PermissionsPageModel.checkState(effective, server: "supabase", names: ["execute_sql"]), .off)
        XCTAssertEqual(PermissionsPageModel.checkState(effective, server: "supabase", names: ["get_logs"]), .on)
        XCTAssertEqual(PermissionsPageModel.checkState(effective, server: "supabase",
                                                       names: ["execute_sql", "get_logs"]), .mixed)
        let sql = PermissionTarget.action(server: "supabase", name: "execute_sql")
        let logs = PermissionTarget.action(server: "supabase", name: "get_logs")
        XCTAssertEqual(PermissionsPageModel.lockedBy(effective, targets: [sql]), .managed)
        XCTAssertNil(PermissionsPageModel.lockedBy(effective, targets: [sql, logs]))
        // The person's own unchecked action isn't locked.
        XCTAssertNil(PermissionsPageModel.lockedBy(effective, targets: [.action(server: "supabase", name: "list_tables")]))
        XCTAssertEqual(PermissionsPageModel.lockText(.managed), "Set by your company")

        XCTAssertEqual(PermissionsPageModel.lockedLine(names: ["Run any SQL"], source: .managed, everything: false),
                       LegendLine(tag: .locked(.managed),
                                  text: "Run any SQL is off for every agent on this Mac. Only your company can turn it on."))
        XCTAssertNil(PermissionsPageModel.lockedLine(names: [], source: nil, everything: false))
        XCTAssertEqual(PermissionsPageModel.lockedLine(names: [], source: nil, everything: true)?.tag, .locked(.managed))
    }

    /// A row with one action locked still turns the person's others off, and back on.
    func testAPartlyLockedRowStillTogglesThePersonsOwnActions() {
        let managed = ManagedRules.rules(PermissionRules(offActions: ["s": ["a"]]))
        let allOn = RuleSources.merge(person: PermissionRules(), managed: managed)
        XCTAssertEqual(PermissionsPageModel.checkState(allOn, server: "s", names: ["a", "b"]), .mixed)
        XCTAssertFalse(PermissionsPageModel.checkboxTurnsOn(allOn, server: "s", names: ["a", "b"]))
        var person = PermissionRules()
        person.setAction(server: "s", action: "b", on: false)
        let bOff = RuleSources.merge(person: person, managed: managed)
        XCTAssertTrue(PermissionsPageModel.checkboxTurnsOn(bOff, server: "s", names: ["a", "b"]))
        // With nothing locked it is the click it always was.
        XCTAssertFalse(PermissionsPageModel.checkboxTurnsOn(RuleSources.merge(person: PermissionRules(), managed: .none),
                                                           server: "s", names: ["a", "b"]))
    }

    /// A company's spelling of a tool that differs from the agent's doesn't make a start-time rule read as
    /// waiting for the next start.
    func testACompanySpellingThatDiffersInCaseStaysLive() {
        let store = store(.rules(PermissionRules(offTools: ["supabase"])))
        _ = store.startAgent(id: "A1", kind: .codex, project: "/p", servers: ["Supabase"], codexTrust: nil)
        XCTAssertEqual(store.enforcement(.tool("Supabase"), agent: "A1", project: "/p"), .live(.strong))
    }

    /// With no company rules the grid reads exactly as before F.8.
    func testWithNoCompanyRulesThePageReadsAsBefore() {
        var person = PermissionRules()
        person.setAction(server: "supabase", action: "execute_sql", on: false)
        let effective = RuleSources.merge(person: person, managed: .none)
        for names in [["execute_sql"], ["get_logs"], ["execute_sql", "get_logs"]] {
            XCTAssertEqual(PermissionsPageModel.checkState(effective, server: "supabase", names: names),
                           PermissionsPageModel.checkState(person, server: "supabase", names: names))
        }
        XCTAssertNil(PermissionsPageModel.lockedBy(effective, targets: [.action(server: "supabase", name: "execute_sql")]))
    }

    // MARK: Store and guard

    private func store(_ managed: ManagedRules) -> PermissionsStore {
        let box = ManagedBox(managed)
        return PermissionsStore(fileURL: root.appendingPathComponent("permissions.json"), guard: guardFiles,
                                managed: { box.value })
    }

    private func rulesFile(_ id: String) throws -> String {
        try String(contentsOf: guardFiles.rulesURL(agentID: id), encoding: .utf8)
    }

    func testACompanyRuleReachesTheStartAndTheRulesFileAndCantBeFlipped() throws {
        let store = store(.rules(PermissionRules(offTools: ["supabase"])))
        let launch = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: ["supabase"],
                                      codexTrust: nil)
        XCTAssertTrue(launch.liveGuard)
        XCTAssertTrue(launch.arguments.contains("--disallowedTools=mcp__supabase"), "\(launch.arguments)")
        XCTAssertEqual(try rulesFile("A1"), "prefix mcp__supabase__ supabase\n")

        // The person's own switches stay theirs: the company's rule isn't copied into them.
        XCTAssertEqual(store.rules(.agent("A1"), project: "/p"), PermissionRules())
        XCTAssertEqual(store.effectiveRules(.agent("A1"), project: "/p").lockedBy(.tool("supabase")), .managed)

        // Turning it on does nothing, in the agent's column and in New agents.
        store.set(.tool("supabase"), on: true, column: .agent("A1"), project: "/p")
        store.set(.tool("supabase"), on: true, column: .newAgents, project: "/p")
        XCTAssertFalse(store.effectiveRules(.agent("A1"), project: "/p").allows(.tool("supabase")))
        XCTAssertEqual(try rulesFile("A1"), "prefix mcp__supabase__ supabase\n")

        // Other switches still work, and the file keeps the company's rule with them.
        store.set(.cli("gh"), on: false, column: .agent("A1"), project: "/p")
        XCTAssertEqual(try rulesFile("A1"), "cli gh\nprefix mcp__supabase__ supabase\n")
        store.set(.cli("gh"), on: true, column: .agent("A1"), project: "/p")
        XCTAssertEqual(try rulesFile("A1"), "prefix mcp__supabase__ supabase\n")
        XCTAssertEqual(store.enforcement(.tool("supabase"), agent: "A1", project: "/p"), .live(.strong))
    }

    func testACompanyChangeRewritesRunningAgentsRulesFiles() throws {
        let box = ManagedBox(.none)
        let store = PermissionsStore(fileURL: root.appendingPathComponent("permissions.json"), guard: guardFiles,
                                     managed: { box.value })
        _ = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(try rulesFile("A1"), "")

        box.value = .rules(PermissionRules(offCLIs: ["vercel"]))
        store.reloadManaged()
        XCTAssertEqual(try rulesFile("A1"), "cli vercel\n")

        box.value = .unreadable
        store.reloadManaged()
        XCTAssertEqual(try rulesFile("A1"), "all everything\n")

        box.value = .none
        store.reloadManaged()
        XCTAssertEqual(try rulesFile("A1"), "")
    }

    /// A start reads the company's rules again, so a profile that arrived while the app stayed active holds.
    func testAStartReadsTheCompanyRulesAgainAndUnreadableOnesRefuseStarts() throws {
        let box = ManagedBox(.none)
        let store = PermissionsStore(fileURL: root.appendingPathComponent("permissions.json"), guard: guardFiles,
                                     managed: { box.value })
        box.value = .rules(PermissionRules(offCLIs: ["vercel"]))
        _ = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(try rulesFile("A1"), "cli vercel\n")
        XCTAssertFalse(store.refusesAgentStarts())
        box.value = .unreadable
        XCTAssertTrue(store.refusesAgentStarts())
        XCTAssertEqual(try rulesFile("A1"), "all everything\n", "a running agent is stopped from its next call")
    }

    func testWithNoCompanyRulesTheStoreBehavesAsBefore() throws {
        let plain = PermissionsStore(fileURL: root.appendingPathComponent("a.json"), guard: guardFiles)
        let none = store(.none)
        for store in [plain, none] {
            store.set(.tool("vercel"), on: false, column: .newAgents, project: "/p")
            XCTAssertEqual(store.effectiveRules(.newAgents, project: "/p").rules,
                           store.rules(.newAgents, project: "/p"))
            store.set(.tool("vercel"), on: true, column: .newAgents, project: "/p")
            XCTAssertEqual(store.rules(.newAgents, project: "/p"), PermissionRules())
        }
    }

    func testTheGuardRefusesEveryCallWhenEverythingIsOff() throws {
        try guardFiles.install()
        try guardFiles.writeRules(agentID: "A1", kind: .claudeCode, rules: PermissionRules(blocksEverything: true))
        for payload in [#"{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}"#,
                        #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#,
                        #"{"tool_name":"mcp__x__y","tool_input":{}}"#] {
            let out = try guardOutput(payload, kind: "claude")
            XCTAssertTrue(out.contains(#""permissionDecision":"deny""#), out)
            XCTAssertTrue(out.contains("can't read the company's settings"), out)
        }
        XCTAssertTrue(AgentGuard.openCodePlugin.contains(#"if (verb === "all") return { all: true }"#))
    }

    func testTheGuardRefusesACompanyRuleLikeAnyOther() throws {
        let store = store(.rules(PermissionRules(offCLIs: ["vercel"])))
        _ = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        let out = try guardOutput(#"{"tool_name":"Bash","tool_input":{"command":"vercel deploy --prod"}}"#,
                                  kind: "claude")
        XCTAssertTrue(out.contains(#""permissionDecision":"deny""#), out)
        XCTAssertEqual(try guardOutput(#"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#, kind: "claude"), "")
    }

    private func guardOutput(_ payload: String, kind: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [guardFiles.scriptURL.path, kind]
        process.environment = [PermissionLaunch.agentVariable: "A1"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try? stdin.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }
}

/// The company's rules as a test changes them.
private final class ManagedBox: @unchecked Sendable {
    var value: ManagedRules
    init(_ value: ManagedRules) { self.value = value }
}
