import XCTest
@testable import CoralTerminal

/// The permissions store: the New agents default each start copies, live rules files, and the saved file.
@MainActor
final class PermissionsStoreTests: XCTestCase {
    private var root: URL!
    private var fileURL: URL { root.appendingPathComponent("permissions.json") }
    private var guardFiles: AgentGuard { AgentGuard(folder: root.appendingPathComponent("guard")) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PermissionsStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func rulesFile(_ id: String) throws -> String {
        try String(contentsOf: guardFiles.rulesURL(agentID: id), encoding: .utf8)
    }

    func testStartCopiesTheDefaultAndLaterDefaultChangesDontTouchRunningAgents() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        store.set(.tool("vercel"), on: false, column: .newAgents, project: "/p")
        let launch = store.startAgent(id: "A1", kind: .codex, project: "/p", servers: ["vercel"], codexTrust: nil)
        XCTAssertEqual(launch.arguments, ["-c", "mcp_servers.vercel.enabled=false"])
        XCTAssertFalse(launch.liveGuard)
        XCTAssertEqual(store.rules(.agent("A1"), project: "/p").offTools, ["vercel"])
        XCTAssertEqual(store.kind(ofAgent: "A1"), .codex)
        XCTAssertEqual(try rulesFile("A1"), "prefix mcp__vercel__ vercel\n")
        // The guard was installed with it.
        XCTAssertTrue(FileManager.default.fileExists(atPath: guardFiles.scriptURL.path))

        store.set(.cli("gh"), on: false, column: .newAgents, project: "/p")
        XCTAssertEqual(store.rules(.agent("A1"), project: "/p").offCLIs, [])
        XCTAssertEqual(try rulesFile("A1"), "prefix mcp__vercel__ vercel\n")
        XCTAssertEqual(store.rules(.newAgents, project: "/p").offCLIs, ["gh"])
    }

    func testSettingAnAgentsSwitchRewritesItsRulesFileAtOnce() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        let launch = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertTrue(launch.liveGuard)
        XCTAssertEqual(try rulesFile("A1"), "")

        store.set(.action(server: "supabase", name: "execute_sql"), on: false, column: .agent("A1"), project: "/p")
        XCTAssertEqual(try rulesFile("A1"), "tool mcp__supabase__execute_sql execute_sql\n")
        store.set(.action(server: "supabase", name: "execute_sql"), on: true, column: .agent("A1"), project: "/p")
        XCTAssertEqual(try rulesFile("A1"), "")
        XCTAssertEqual(store.rules(.newAgents, project: "/p"), PermissionRules())

        // An agent this project doesn't have is ignored, unless its kind is given: then it starts from New agents.
        store.set(.cli("gh"), on: false, column: .agent("B2"), project: "/p")
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.rulesURL(agentID: "B2").path))
        store.set(.tool("vercel"), on: false, column: .newAgents, project: "/p")
        store.set(.cli("gh"), on: false, column: .agent("B2"), project: "/p", kind: .copilot)
        XCTAssertEqual(store.kind(ofAgent: "B2"), .copilot)
        XCTAssertEqual(store.rules(.agent("B2"), project: "/p"), PermissionRules(offTools: ["vercel"], offCLIs: ["gh"]))
        XCTAssertEqual(try rulesFile("B2"), "cli gh\nprefix vercel- vercel\n")
        store.set(.cli("gh"), on: false, column: .agent("../x"), project: "/p", kind: .codex)
        XCTAssertNil(store.kind(ofAgent: "../x"))
        store.set(.tool("vercel"), on: true, column: .newAgents, project: "/p")

        store.endAgent(id: "A1")
        XCTAssertNil(store.kind(ofAgent: "A1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.rulesURL(agentID: "A1").path))
    }

    func testPersistenceRoundTrip() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: nil)
        store.set(.tool("figma"), on: false, column: .newAgents, project: "~/code/app/")
        _ = store.startAgent(id: "A1", kind: .openCode, project: "~/code/app", servers: [], codexTrust: nil)
        // lint: allow live-host: only builds a path string; the store writes a temp file
        store.set(.cli("gh"), on: false, column: .agent("A1"), project: NSHomeDirectory() + "/code/./app")

        let mode = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 1)
        let projects = object?["projects"] as? [String: Any]
        // lint: allow live-host: only builds a path string; the store writes a temp file
        let project = projects?[NSHomeDirectory() + "/code/app"] as? [String: Any]
        XCTAssertNotNil(project?["newAgents"])
        let agent = (project?["agents"] as? [String: Any])?["A1"] as? [String: Any]
        XCTAssertEqual(agent?["kind"] as? String, "openCode")

        let again = PermissionsStore(fileURL: fileURL, guard: nil)
        XCTAssertEqual(again.rules(.newAgents, project: "~/code/app").offTools, ["figma"])
        XCTAssertEqual(again.rules(.agent("A1"), project: "~/code/app"),
                       PermissionRules(offTools: ["figma"], offCLIs: ["gh"]))
        XCTAssertEqual(again.kind(ofAgent: "A1"), .openCode)
    }

    func testACorruptFileIsKeptAsBadAndLeftUntilTheFirstChange() throws {
        try Data("{not json".utf8).write(to: fileURL)
        let store = PermissionsStore(fileURL: fileURL, guard: nil)
        XCTAssertEqual(store.rules(.newAgents, project: "/p"), PermissionRules())
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "{not json")
        XCTAssertEqual(try String(contentsOf: fileURL.appendingPathExtension("bad"), encoding: .utf8), "{not json")

        store.set(.cli("gh"), on: false, column: .newAgents, project: "/p")
        XCTAssertEqual(PermissionsStore(fileURL: fileURL, guard: nil).rules(.newAgents, project: "/p").offCLIs, ["gh"])

        try Data(#"{"version":9,"projects":{}}"#.utf8).write(to: fileURL)
        XCTAssertEqual(PermissionsStore(fileURL: fileURL, guard: nil).rules(.newAgents, project: "/p"), PermissionRules())
    }

    func testTheSampleStoreWritesNothing() throws {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        store.set(.tool("vercel"), on: false, column: .newAgents, project: "/p")
        let launch = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertFalse(launch.liveGuard)
        XCTAssertEqual(launch.arguments, ["--disallowedTools=mcp__vercel"])
        store.set(.cli("gh"), on: false, column: .agent("A1"), project: "/p")
        XCTAssertEqual(store.rules(.agent("A1"), project: "/p").offCLIs, ["gh"])
        store.endAgent(id: "A1")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testAShellIsTrackedButGetsNoRulesFile() {
        let store = PermissionsStore(fileURL: nil, guard: guardFiles)
        let launch = store.startAgent(id: "S1", kind: .shell, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(launch, PermissionLaunch(arguments: [], environment: [:], liveGuard: false, unsetVariables: []))
        XCTAssertEqual(store.kind(ofAgent: "S1"), .shell)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFiles.folder.path))
    }

    func testTurningBackOnWhatTheStartHidWaitsForTheNextStart() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        let sql = PermissionTarget.action(server: "supabase", name: "execute_sql")
        store.set(sql, on: false, column: .newAgents, project: "/p")
        store.set(.cli("gh"), on: false, column: .newAgents, project: "/p")
        _ = store.startAgent(id: "C1", kind: .claudeCode, project: "/p", servers: ["supabase"], codexTrust: nil)
        let trust = CodexHookTrust.Entry(key: "k", hash: "sha256:x")
        _ = store.startAgent(id: "X1", kind: .codex, project: "/p", servers: ["supabase"], codexTrust: trust)
        _ = store.startAgent(id: "X2", kind: .codex, project: "/p", servers: ["supabase"], codexTrust: nil)

        // Off at start and still off: nothing waits.
        XCTAssertFalse(store.waitsForNextStart(sql, agent: "C1", project: "/p"))
        // Turning off works at once with the guard.
        store.set(.tool("vercel"), on: false, column: .agent("C1"), project: "/p")
        XCTAssertFalse(store.waitsForNextStart(.tool("vercel"), agent: "C1", project: "/p"))
        // Turning back on what the start hid waits.
        store.set(sql, on: true, column: .agent("C1"), project: "/p")
        XCTAssertTrue(store.waitsForNextStart(sql, agent: "C1", project: "/p"))
        store.set(.cli("gh"), on: true, column: .agent("C1"), project: "/p")
        XCTAssertTrue(store.waitsForNextStart(.cli("gh"), agent: "C1", project: "/p"))
        // Codex hides no CLI at start, so turning gh back on is at once.
        store.set(.cli("gh"), on: true, column: .agent("X1"), project: "/p")
        XCTAssertFalse(store.waitsForNextStart(.cli("gh"), agent: "X1", project: "/p"))
        store.set(sql, on: true, column: .agent("X1"), project: "/p")
        XCTAssertTrue(store.waitsForNextStart(sql, agent: "X1", project: "/p"))
        // No guard attached: a change to a server Codex got a flag for waits, both ways.
        store.set(sql, on: true, column: .agent("X2"), project: "/p")
        XCTAssertTrue(store.waitsForNextStart(sql, agent: "X2", project: "/p"))
        XCTAssertEqual(store.enforcement(sql, agent: "X2", project: "/p"), .nextStart)
        // A server Codex got no flag for, and a CLI: nothing will ever hold them for X2.
        store.set(.tool("vercel"), on: false, column: .agent("X2"), project: "/p")
        XCTAssertEqual(store.enforcement(.tool("vercel"), agent: "X2", project: "/p"), PermissionsStore.Enforcement.none)
        XCTAssertEqual(store.enforcement(.cli("gh"), agent: "X2", project: "/p"), PermissionsStore.Enforcement.none)
        XCTAssertFalse(store.waitsForNextStart(.tool("vercel"), agent: "X2", project: "/p"))
        // A tab Coral didn't start: what is on is fine, what is off holds from the start Coral gives it.
        store.set(sql, on: true, column: .agent("T1"), project: "/p", kind: .claudeCode)
        XCTAssertFalse(store.waitsForNextStart(sql, agent: "T1", project: "/p"))
        XCTAssertEqual(store.enforcement(sql, agent: "T1", project: "/p"), .live(.strong))
        XCTAssertEqual(store.enforcement(.cli("gh"), agent: "T1", project: "/p"), .nextStart)
        XCTAssertFalse(store.isGuarded(agent: "T1", project: "/p"))
        XCTAssertTrue(store.isGuarded(agent: "C1", project: "/p"))
        XCTAssertFalse(store.isGuarded(agent: "X2", project: "/p"))
        // A tab the store doesn't know yet shows New agents' switches, by its kind.
        XCTAssertEqual(store.enforcement(.cli("gh"), agent: "U1", project: "/p", kind: .copilot), .nextStart)
        // pi takes no guard and no flags: no CLI or tool switch ever holds for it, only its secrets.
        XCTAssertEqual(store.enforcement(.cli("gh"), agent: "P1", project: "/p", kind: .pi), PermissionsStore.Enforcement.none)
        XCTAssertEqual(store.enforcement(.tool("vercel"), agent: "P1", project: "/p", kind: .pi), PermissionsStore.Enforcement.none)
        XCTAssertNotEqual(store.enforcement(.secret("OPENAI_API_KEY"), agent: "P1", project: "/p", kind: .pi),
                          PermissionsStore.Enforcement.none)
        XCTAssertEqual(store.enforcement(.tool("x"), agent: "U1", project: "/p", kind: .copilot), .live(.strong))
        XCTAssertEqual(store.enforcement(.cli("gh"), agent: "U1", project: "/p", kind: .shell), PermissionsStore.Enforcement.none)

        // Kept across a relaunch.
        let again = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        XCTAssertTrue(again.waitsForNextStart(sql, agent: "C1", project: "/p"))

        // Starting the same agent again keeps its own switches, not New agents', and the wait is over.
        let restart = again.startAgent(id: "C1", kind: .claudeCode, project: "/p", servers: ["supabase"],
                                       codexTrust: nil)
        XCTAssertEqual(restart.arguments.last, "--disallowedTools=mcp__vercel")
        XCTAssertTrue(again.rules(.agent("C1"), project: "/p").allows(sql))
        XCTAssertFalse(again.waitsForNextStart(sql, agent: "C1", project: "/p"))
    }

    func testAHiddenSecretIsUnsetAtStartAndTurningItBackOnWaits() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        let gemini = PermissionTarget.secret("GEMINI_API_KEY")
        let openAI = PermissionTarget.secret("OPENAI_API_KEY")
        store.set(gemini, on: false, column: .newAgents, project: "/p")
        let claude = store.startAgent(id: "C1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(claude.unsetVariables, ["GEMINI_API_KEY"])
        XCTAssertTrue(claude.liveGuard)
        XCTAssertEqual(try rulesFile("C1"), "secret gemini_api_key\n")
        let trust = CodexHookTrust.Entry(key: "k", hash: "sha256:x")
        let codex = store.startAgent(id: "X1", kind: .codex, project: "/p", servers: [], codexTrust: trust)
        XCTAssertEqual(codex.unsetVariables, ["GEMINI_API_KEY"])
        let unguarded = store.startAgent(id: "X2", kind: .codex, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(unguarded.unsetVariables, ["GEMINI_API_KEY"])
        XCTAssertFalse(unguarded.liveGuard)
        let shell = store.startAgent(id: "S1", kind: .shell, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(shell.unsetVariables, [])

        for id in ["C1", "X1"] {
            // Hidden at start and still hidden: the guard holds it, as far as it can.
            XCTAssertEqual(store.enforcement(gemini, agent: id, project: "/p"), .live(.partial), id)
            // Hiding another one mid-session: the guard refuses commands that name it at once.
            store.set(openAI, on: false, column: .agent(id), project: "/p")
            XCTAssertEqual(store.enforcement(openAI, agent: id, project: "/p"), .live(.partial), id)
            // Back on: the variable was taken out at start, so it is back only from the next one. Codex too.
            store.set(gemini, on: true, column: .agent(id), project: "/p")
            XCTAssertEqual(store.enforcement(gemini, agent: id, project: "/p"), .nextStart, id)
            XCTAssertTrue(store.waitsForNextStart(gemini, agent: id, project: "/p"), id)
        }
        XCTAssertEqual(try rulesFile("C1"), "secret openai_api_key\n")

        // No guard: env -u still applies at start, so any change waits for the next one, never nothing.
        XCTAssertEqual(store.enforcement(gemini, agent: "X2", project: "/p"), .live(.partial))
        store.set(gemini, on: true, column: .agent("X2"), project: "/p")
        XCTAssertEqual(store.enforcement(gemini, agent: "X2", project: "/p"), .nextStart)
        store.set(openAI, on: false, column: .agent("X2"), project: "/p")
        XCTAssertEqual(store.enforcement(openAI, agent: "X2", project: "/p"), .nextStart)

        // A tab Coral didn't start: hidden holds from the start Coral gives it.
        store.set(openAI, on: false, column: .agent("T1"), project: "/p", kind: .copilot)
        XCTAssertEqual(store.enforcement(openAI, agent: "T1", project: "/p"), .nextStart)
        XCTAssertEqual(store.enforcement(gemini, agent: "T1", project: "/p"), .nextStart)
        store.set(gemini, on: true, column: .agent("T1"), project: "/p")
        XCTAssertEqual(store.enforcement(gemini, agent: "T1", project: "/p"), .live(.partial))

        // A shell reads its own dotfiles.
        XCTAssertEqual(store.enforcement(gemini, agent: "S1", project: "/p"), PermissionsStore.Enforcement.none)
        XCTAssertEqual(store.enforcement(gemini, agent: "U1", project: "/p", kind: .shell),
                       PermissionsStore.Enforcement.none)

        // Kept across a relaunch, and the next start is the wait's end.
        let again = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        XCTAssertEqual(again.rules(.agent("C1"), project: "/p").offSecrets, ["OPENAI_API_KEY"])
        XCTAssertEqual(again.enforcement(gemini, agent: "C1", project: "/p"), .nextStart)
        let restart = again.startAgent(id: "C1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        XCTAssertEqual(restart.unsetVariables, ["OPENAI_API_KEY"])
        XCTAssertEqual(again.enforcement(gemini, agent: "C1", project: "/p"), .live(.partial))
    }

    func testSwitchesUseTheAgentsOwnSpelling() throws {
        let store = PermissionsStore(fileURL: nil, guard: guardFiles)
        store.set(.tool("Supabase"), on: false, column: .newAgents, project: "/p")
        let launch = store.startAgent(id: "X1", kind: .codex, project: "/p", servers: ["supabase"], codexTrust: nil)
        XCTAssertEqual(launch.arguments, ["-c", "mcp_servers.supabase.enabled=false"])
        XCTAssertEqual(try rulesFile("X1"), "prefix mcp__supabase__ supabase\n")
        // Turning it back on waits: the start flag named the agent's own "supabase".
        store.set(.tool("Supabase"), on: true, column: .agent("X1"), project: "/p")
        XCTAssertEqual(store.enforcement(.tool("Supabase"), agent: "X1", project: "/p"), .nextStart)

        store.set(.tool("GitHub"), on: false, column: .newAgents, project: "/p")
        let copilot = store.startAgent(id: "C1", kind: .copilot, project: "/p",
                                       servers: ["github", "github-enterprise", "supabase"], codexTrust: nil)
        XCTAssertTrue(copilot.arguments.contains("--disable-mcp-server=github"))
        XCTAssertEqual(try rulesFile("C1"), "keep github-enterprise-\nprefix github- github\nprefix supabase- supabase\n")
        // A later change rewrites the file with the same servers, so the keep stays.
        store.set(.cli("gh"), on: false, column: .agent("C1"), project: "/p")
        XCTAssertEqual(try rulesFile("C1"),
                       "cli gh\nkeep github-enterprise-\nprefix github- github\nprefix supabase- supabase\n")
        store.set(.tool("GitHub"), on: true, column: .agent("C1"), project: "/p")
        XCTAssertEqual(store.enforcement(.tool("GitHub"), agent: "C1", project: "/p"), .nextStart)
    }

    func testAFailedRulesWriteRollsTheSwitchBackAndSaysSo() throws {
        let store = PermissionsStore(fileURL: fileURL, guard: guardFiles)
        _ = store.startAgent(id: "A1", kind: .claudeCode, project: "/p", servers: [], codexTrust: nil)
        let saved = try Data(contentsOf: fileURL)
        XCTAssertNil(store.lastWriteError)

        // The agents' folder becomes a link: the guard's file work refuses it.
        let agentFolder = guardFiles.agentsFolder
        try FileManager.default.removeItem(at: agentFolder)
        try FileManager.default.createSymbolicLink(at: agentFolder, withDestinationURL: root)
        store.set(.cli("gh"), on: false, column: .agent("A1"), project: "/p")
        XCTAssertEqual(store.lastWriteError, "Couldn't save this switch. Coral Terminal couldn't write its rules file.")
        XCTAssertTrue(store.rules(.agent("A1"), project: "/p").isCLIOn("gh"))
        XCTAssertEqual(try Data(contentsOf: fileURL), saved)

        // A tab the store didn't know isn't added either.
        store.set(.cli("gh"), on: false, column: .agent("B1"), project: "/p", kind: .claudeCode)
        XCTAssertNil(store.kind(ofAgent: "B1"))

        // The next change that goes through clears it.
        try FileManager.default.removeItem(at: agentFolder)
        store.set(.cli("gh"), on: false, column: .agent("A1"), project: "/p")
        XCTAssertNil(store.lastWriteError)
        XCTAssertFalse(store.rules(.agent("A1"), project: "/p").isCLIOn("gh"))
        XCTAssertEqual(try rulesFile("A1"), "cli gh\n")
    }

    func testTheSampleHasItsOwnStoreAndAdoptedTabsReadAsStarted() {
        XCTAssertTrue(PermissionsStore.store(sample: true) === PermissionsStore.sample)
        let store = PermissionsStore(fileURL: nil, guard: nil)
        store.set(.action(server: "supabase", name: "execute_sql"), on: false, column: .newAgents, project: "/p")
        store.adoptForSample(id: "x4", kind: .codex, project: "/p", servers: ["supabase"])
        XCTAssertTrue(store.isGuarded(agent: "x4", project: "/p"))
        let sql = PermissionTarget.action(server: "supabase", name: "execute_sql")
        XCTAssertEqual(store.enforcement(sql, agent: "x4", project: "/p"), .live(.strong))
        XCTAssertEqual(store.enforcement(.cli("vercel"), agent: "x4", project: "/p"), .live(.partial))
        store.set(sql, on: true, column: .agent("x4"), project: "/p")
        XCTAssertEqual(store.enforcement(sql, agent: "x4", project: "/p"), .nextStart)
    }
}
