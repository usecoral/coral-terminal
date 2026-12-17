#if CORAL_MEMORY
import enum CoralKit.AntigravityHooks
import XCTest
@testable import CoralTerminal

/// MEM3.1 & MEM3.2: verifies Coral Terminal's separable `#if CORAL_MEMORY` extension seam across all 6 agents,
/// the zero-byte/zero-hook invariant when off, Coral Island coexistence, and live `coral-memory ctl` round-trips.
final class MemoryExtensionTests: XCTestCase {
    private var root: URL!
    private var guardFolder: URL!
    private var memRoot: URL!
    private var fakeHook: URL!
    private var fakeMemory: URL!
    private var agyHooks: URL!
    private var agyMCP: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryExtensionTests-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guardFolder = root.appendingPathComponent("guard", isDirectory: true)
        memRoot = root.appendingPathComponent("Memory", isDirectory: true)
        let binDir = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        fakeHook = binDir.appendingPathComponent("coral-hook", isDirectory: false)
        fakeMemory = binDir.appendingPathComponent("coral-memory", isDirectory: false)
        let face = binDir.appendingPathComponent("coral-terminal", isDirectory: false)
        for exe in [fakeHook!, fakeMemory!, face] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }
        agyHooks = root.appendingPathComponent("gemini/config/hooks.json", isDirectory: false)
        agyMCP = root.appendingPathComponent("gemini/config/mcp_config.json", isDirectory: false)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func makeHooks(state: MemoryExtension.State, agentTools: Bool = true, missions: Bool = false) -> AgentHooks {
        let codexCfg = root.appendingPathComponent("codex-config.toml", isDirectory: false)
        return AgentHooks(
            guard: AgentGuard(folder: guardFolder),
            hookBinary: fakeHook,
            openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
            antigravityHooks: agyHooks,
            notchHook: root.appendingPathComponent("no-notch/coral-hook", isDirectory: false),
            agentTools: agentTools,
            missionsGuide: missions,
            codexConfig: codexCfg,
            memoryBinary: fakeMemory,
            memoryRoot: memRoot,
            memoryState: state,
            memoryBinaryPresent: true,
            antigravityMCP: agyMCP
        )
    }

    private var allSix: Set<AgentKind> {
        [.claudeCode, .codex, .copilot, .openCode, .antigravity, .pi]
    }

    // MARK: - Off truly means off

    func testOffStateReadsZeroBytesCreatesNothingAndAttachesZeroMemoryHooksOrMCP() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))
        let state = MemoryExtension.readState(at: memRoot)
        XCTAssertEqual(state, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path), "reading off state must never create Memory/")

        let hooks = makeHooks(state: .off)
        try hooks.setOn(true)
        let codex = URL(fileURLWithPath: "/bin/sh")
        let trust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h\($0)") }
        try hooks.writeLaunchFiles(codex: (codex, trust))

        let claudeJSON = try XCTUnwrap(hooks.claudeSettings()["hooks"] as? [String: [[String: Any]]])
        let allClaudeCommands = claudeJSON.values.flatMap { $0 }.compactMap {
            (($0["hooks"] as? [[String: Any]])?.first)?["command"] as? String
        }
        XCTAssertFalse(allClaudeCommands.contains(where: { $0.contains("coral-memory") }))

        let mcpJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: hooks.mcpConfig()) as? [String: Any])
        let mcpServers = try XCTUnwrap(mcpJSON["mcpServers"] as? [String: Any])
        XCTAssertNil(mcpServers["coral-memory"])

        XCTAssertFalse(hooks.codexOverrides().joined(separator: "\n").contains("coral-memory"))
        XCTAssertFalse(hooks.codexToolArguments.joined(separator: "\n").contains("coral-memory"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooks.copilotMemoryMCPConfigURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooks.openCodeMemoryFolder.appendingPathComponent("server.js").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooks.piMemoryURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: agyMCP.path))
    }

    func testDevTagRootIsolation() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        XCTAssertEqual(
            MemoryExtension.defaultRootURL(devTag: "mem3-dev", home: home).path,
            "/Users/tester/Library/Application Support/Coral Terminal Dev/mem3-dev/Memory"
        )
        XCTAssertEqual(
            MemoryExtension.defaultRootURL(devTag: nil, home: home).path,
            "/Users/tester/Library/Application Support/Coral/Memory"
        )
    }

    // MARK: - All 6 agents wired when Memory is ON

    func testAllSixAgentsAttachHooksAndMCPWhenMemoryIsOnAndCleanUpWhenTurnedOff() throws {
        try FileManager.default.createDirectory(at: agyHooks.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"user-hook":{"Stop":[{"type":"command","command":"/usr/bin/true"}]}}"#.utf8).write(to: agyHooks)
        try Data(#"{"mcpServers":{"user-mcp":{"command":"/usr/bin/true","args":[]}}}"#.utf8).write(to: agyMCP)

        let active = MemoryExtension.State(
            enabled: true,
            wantsLearn: true,
            wantsInject: true,
            pickedAgents: allSix,
            consentAnswered: true
        )
        let hooks = makeHooks(state: active, agentTools: true, missions: true)
        try hooks.setOn(true)

        let codexBin = URL(fileURLWithPath: "/bin/sh")
        let codexCount = AgentHooks.countCodexHandlers(in: hooks.codexOverrides())
        XCTAssertEqual(codexCount, AgentHooks.codexHandlerCount + 4, "SessionStart, PreCompact, Stop, SessionEnd added")
        let codexTrust = (0..<codexCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h\($0)") }
        try hooks.writeLaunchFiles(codex: (codexBin, codexTrust))

        // 1. Claude Code: hooks + coral-mcp.json contains both coral-terminal and coral-memory.
        let claudeHooks = try XCTUnwrap(hooks.claudeSettings()["hooks"] as? [String: [[String: Any]]])
        for ev in ["SessionStart", "PreCompact", "Stop", "SessionEnd"] {
            let cmds = (claudeHooks[ev] ?? []).compactMap { (($0["hooks"] as? [[String: Any]])?.first)?["command"] as? String }
            XCTAssertTrue(cmds.contains(where: { $0.contains("coral-memory\" hook --agent claudeCode --root \"\(memRoot.path)\"") }), ev)
        }
        // Mission step brief still runs first on SessionStart.
        let startCmds = (claudeHooks["SessionStart"] ?? []).compactMap { (($0["hooks"] as? [[String: Any]])?.first)?["command"] as? String }
        XCTAssertEqual(startCmds.first, hooks.guardFiles.briefCommand("claude"))
        let claudeMCP = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: hooks.mcpConfigURL)) as? [String: Any])
        let claudeServers = try XCTUnwrap(claudeMCP["mcpServers"] as? [String: Any])
        XCTAssertEqual(Set(claudeServers.keys), ["coral-terminal", "coral-memory"])

        // 2. Codex: hooks + mcp_servers.coral-memory + developer_instructions still last.
        let codexOverrides = hooks.codexOverrides()
        for ev in ["SessionStart", "PreCompact", "Stop", "SessionEnd"] {
            let line = try XCTUnwrap(codexOverrides.first(where: { $0.hasPrefix("hooks.\(ev)=") }))
            XCTAssertTrue(line.contains("coral-memory"), ev)
        }
        let codexTools = hooks.codexToolArguments
        XCTAssertTrue(codexTools.contains(where: { $0.hasPrefix("mcp_servers.coral-memory.command=") }))
        XCTAssertTrue(codexTools.contains(where: { $0.hasPrefix("mcp_servers.coral-memory.args=") }))
        #if MISSIONS
        XCTAssertTrue(codexTools.last?.hasPrefix("developer_instructions=") == true)
        #endif

        // 3. Copilot: 5 memory events + coral-memory-copilot-mcp.json + --additional-mcp-config @<file>.
        let copilotHooks = try XCTUnwrap(hooks.copilotHooks()["hooks"] as? [String: [[String: Any]]])
        for ev in ["sessionStart", "userPromptSubmitted", "preCompact", "agentStop", "sessionEnd"] {
            let cmds = (copilotHooks[ev] ?? []).compactMap { $0["bash"] as? String }
            XCTAssertTrue(cmds.contains(where: { $0.contains("hook --agent copilot --event \(ev)") }), ev)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hooks.copilotMemoryMCPConfigURL.path))
        let copilotLaunch = try String(contentsOf: XCTUnwrap(hooks.launchURL(.copilot)), encoding: .utf8)
        XCTAssertEqual(
            copilotLaunch,
            "--additional-mcp-config\n@\(hooks.copilotMemoryMCPConfigURL.path)\n--plugin-dir\n\(hooks.copilotFolder.path)\n"
        )
        let copilotStarted = PermissionLaunch.make(
            kind: .copilot,
            agentID: "A1",
            rules: PermissionRules(),
            guard: hooks.guardFiles,
            servers: [],
            codexTrust: nil
        ).adding(AgentHooks.Launch(hooks: hooks, codexArguments: nil, toolArguments: hooks.copilotToolArguments), kind: .copilot)
        XCTAssertEqual(Array(copilotStarted.arguments.prefix(4)), [
            "--additional-mcp-config", "@\(hooks.copilotMemoryMCPConfigURL.path)",
            "--plugin-dir", hooks.copilotFolder.path,
        ])

        // 4. OpenCode: opencode-memory/server.js + OPENCODE_CONFIG_CONTENT["mcp"]["coral-memory"].
        XCTAssertTrue(FileManager.default.fileExists(atPath: hooks.openCodeMemoryFolder.appendingPathComponent("server.js").path))
        let ocLaunchText = try String(contentsOf: XCTUnwrap(hooks.launchURL(.openCode)), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ocJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ocLaunchText.utf8)) as? [String: Any])
        let ocPlugins = try XCTUnwrap(ocJSON["plugin"] as? [String])
        XCTAssertEqual(ocPlugins.count, 3)
        XCTAssertTrue(ocPlugins.last?.contains("opencode-memory/") == true)
        let ocMCP = try XCTUnwrap((ocJSON["mcp"] as? [String: Any])?["coral-memory"] as? [String: Any])
        XCTAssertEqual(ocMCP["type"] as? String, "local")
        XCTAssertEqual(ocMCP["codemode"] as? Bool, false)
        XCTAssertEqual(ocMCP["command"] as? [String], [fakeMemory.path, "mcp", "--agent", "openCode", "--root", memRoot.path])

        // 5. Antigravity: "coral-memory" in hooks.json and mcp_config.json alongside user entries.
        let agyHooksJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyHooks)) as? [String: Any])
        XCTAssertNotNil(agyHooksJSON["user-hook"])
        XCTAssertTrue(AntigravityHooks.hasEntry(agyHooksJSON))
        let agyMemHooks = try XCTUnwrap(agyHooksJSON["coral-memory"] as? [String: Any])
        XCTAssertEqual(Set(agyMemHooks.keys), ["SessionStart", "PreInvocation", "Stop"])
        let agyMCPJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyMCP)) as? [String: Any])
        let agyServers = try XCTUnwrap(agyMCPJSON["mcpServers"] as? [String: Any])
        XCTAssertEqual(Set(agyServers.keys), ["user-mcp", "coral-memory"])

        // 6. pi: pi/memory.js written and passed with -e, idempotently.
        XCTAssertTrue(FileManager.default.fileExists(atPath: hooks.piMemoryURL.path))
        let piLaunch = try String(contentsOf: XCTUnwrap(hooks.launchURL(.pi)), encoding: .utf8)
        XCTAssertTrue(piLaunch.contains("-e\n\(hooks.piMemoryURL.path)\n"))
        let piMade = PermissionLaunch.make(kind: .pi, agentID: "A1", rules: PermissionRules(), guard: hooks.guardFiles,
                                           servers: [], codexTrust: nil)
        let piLaunchStruct = AgentHooks.Launch(hooks: hooks, codexArguments: nil, toolArguments: hooks.piAllToolArguments)
        let piAdded = piMade.adding(piLaunchStruct, kind: .pi)
        XCTAssertTrue(piAdded.arguments.contains(hooks.piMemoryURL.path))
        XCTAssertEqual(piAdded.adding(piLaunchStruct, kind: .pi).arguments, piAdded.arguments)

        // Turning Memory OFF removes all memory files, MCP attachments, and Antigravity entries immediately!
        let disabledHooks = makeHooks(state: .off, agentTools: true, missions: true)
        try disabledHooks.install()
        try disabledHooks.syncAntigravityMemory()
        let baseTrust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h\($0)") }
        try disabledHooks.writeLaunchFiles(codex: (codexBin, baseTrust))

        XCTAssertFalse(FileManager.default.fileExists(atPath: disabledHooks.copilotMemoryMCPConfigURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: disabledHooks.openCodeMemoryFolder.appendingPathComponent("server.js").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: disabledHooks.piMemoryURL.path))
        let agyHooksAfter = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyHooks)) as? [String: Any])
        XCTAssertNil(agyHooksAfter["coral-memory"])
        XCTAssertNotNil(agyHooksAfter["user-hook"])
        let agyMCPAfter = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyMCP)) as? [String: Any])
        let agyServersAfter = try XCTUnwrap(agyMCPAfter["mcpServers"] as? [String: Any])
        XCTAssertEqual(Set(agyServersAfter.keys), ["user-mcp"])
    }

    // MARK: - Coral Island coexistence (`includeCoralHook: false`)

    func testCoralIslandCoexistenceSuppressesDuplicateCoralHookWhileKeepingBriefToolsAndMemory() throws {
        let active = MemoryExtension.State(
            enabled: true,
            wantsLearn: true,
            wantsInject: true,
            pickedAgents: [.claudeCode, .codex, .copilot, .openCode],
            consentAnswered: true
        )
        let hooks = makeHooks(state: active, agentTools: true, missions: true)
        try hooks.setOn(true)

        // Claude island settings: guard + brief + coral-memory, NO coral-hook!
        let claudeIslandText = try XCTUnwrap(hooks.claudeSettingsText(includeCoralHook: false))
        XCTAssertFalse(claudeIslandText.contains("coral-hook"))
        XCTAssertTrue(claudeIslandText.contains("guard.sh' claude brief"))
        XCTAssertTrue(claudeIslandText.contains("coral-memory"))

        // Codex island overrides: guard PreToolUse + SessionStart brief + 4 coral-memory handlers (6 total), NO coral-hook!
        let codexIsland = hooks.codexOverrides(includeCoralHook: false)
        XCTAssertFalse(codexIsland.joined(separator: "\n").contains("coral-hook"))
        XCTAssertTrue(codexIsland.joined(separator: "\n").contains("codex brief"))
        XCTAssertEqual(AgentHooks.countCodexHandlers(in: codexIsland), 6)

        // Copilot island hooks: guard preToolUse + 5 coral-memory events, NO coral-hook!
        let copilotIslandData = try JSONSerialization.data(withJSONObject: hooks.copilotHooks(includeCoralHook: false))
        let copilotIslandText = String(decoding: copilotIslandData, as: UTF8.self)
        XCTAssertFalse(copilotIslandText.contains("coral-hook"))
        XCTAssertTrue(copilotIslandText.contains("coral-memory"))

        // OpenCode island config: guard/opencode + opencode-memory-island + mcp.coral-memory, NO hooks/opencode!
        let ocIsland = try XCTUnwrap(hooks.launchFile(.openCode, includeCoralHook: false))
        XCTAssertFalse(ocIsland.contains("/hooks/opencode/"))
        XCTAssertTrue(ocIsland.contains("opencode-memory-island/"))
        XCTAssertTrue(ocIsland.contains("coral-memory"))

        // Verify writeLaunchFiles writes .island launcher files and agent-launch.sh uses them when Island is installed!
        let codexBin = URL(fileURLWithPath: "/bin/sh")
        let fullTrust = (0..<AgentHooks.countCodexHandlers(in: hooks.codexOverrides())).map {
            CodexHookTrust.Entry(key: "f\($0)", hash: "h")
        }
        let islandTrust = (0..<AgentHooks.countCodexHandlers(in: codexIsland)).map {
            CodexHookTrust.Entry(key: "i\($0)", hash: "h")
        }
        try hooks.writeLaunchFiles(codex: (codexBin, fullTrust), islandCodex: (codexBin, islandTrust))
        for kind in [AgentKind.claudeCode, .codex, .copilot, .openCode] {
            let url = try XCTUnwrap(hooks.islandLaunchURL(kind))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(kind)")
        }

        // Run agent-launch.sh for typed `claude` and `copilot` with simulated Coral Island hooks installed.
        let home = root.appendingPathComponent("home", isDirectory: true)
        let realBin = root.appendingPathComponent("real-bin", isDirectory: true)
        let islandBin = home.appendingPathComponent("Library/Application Support/Coral/bin", isDirectory: true)
        let dotClaude = home.appendingPathComponent(".claude", isDirectory: true)
        let dotCopilot = home.appendingPathComponent(".copilot/hooks", isDirectory: true)
        for dir in [home, realBin, islandBin, dotClaude, dotCopilot] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let islandHook = islandBin.appendingPathComponent("coral-hook")
        try "#!/bin/sh\n\0\(AgentHooks.reachesTerminal)\n".write(to: islandHook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: islandHook.path)
        try "coral-hook".write(to: dotClaude.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        try "coral-hook".write(to: dotCopilot.appendingPathComponent("coral.json"), atomically: true, encoding: .utf8)

        let echoFake = "#!/bin/sh\nfor a; do printf '[%s]' \"$a\"; done; printf '\\n'\n"
        for name in ["claude", "copilot"] {
            let exe = realBin.appendingPathComponent(name)
            try echoFake.write(to: exe, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }
        let integration = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration", isDirectory: true)
        let env = [
            "HOME": home.path,
            "CORAL_TERMINAL_HOOKS": hooks.guardFiles.folder.path,
            "PATH": integration.appendingPathComponent("bin").path + ":" + realBin.path + ":/usr/bin:/bin",
        ]
        func runLauncher(_ name: String, _ args: [String]) throws -> String {
            let p = Process()
            let out = Pipe()
            let launcher = integration.appendingPathComponent("bin/\(name)").path
            p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            p.arguments = ["-q", "/dev/null", launcher] + args
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = out
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "^D\u{8}\u{8}", with: "")
        }

        let claudeOut = try runLauncher("claude", ["hi"])
        XCTAssertEqual(claudeOut, "[--mcp-config][\(hooks.mcpConfigURL.path)][--settings][\(hooks.claudeIslandSettingsURL.path)][hi]\n")

        let copilotOut = try runLauncher("copilot", ["-i", "hi"])
        XCTAssertEqual(
            copilotOut,
            "[--additional-mcp-config][@\(hooks.copilotMemoryMCPConfigURL.path)][--plugin-dir][\(hooks.copilotIslandFolder.path)][-i][hi]\n"
        )
    }

    @MainActor
    func testAntigravityPromptWatchExposesConversationBeforeForgetAndBundledControlRoundTrip() async throws {
        let watch = AntigravityPromptWatch(logs: root.appendingPathComponent("agy-logs", isDirectory: true))
        let convID = "7ed1f443-472d-4553-9782-1d83f4a81e9f"
        watch.register(conversation: convID, tab: "tab-1") { _, _ in }
        XCTAssertEqual(watch.conversation(forTab: "tab-1"), convID)
        watch.forget(tab: "tab-1")
        XCTAssertNil(watch.conversation(forTab: "tab-1"))

        // If Contents/Helpers/coral-memory was embedded by the Debug build, verify live `runControl` round-trip!
        if let realBinary = MemoryExtension.locateBinary() {
            let statusRes = await MemoryExtension.runControl(["status"], root: memRoot, binary: realBinary)
            let statusData = try statusRes.get()
            let statusObj = try XCTUnwrap(JSONSerialization.jsonObject(with: statusData) as? [String: Any])
            XCTAssertEqual(statusObj["ok"] as? Bool, true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path), "ctl status when off must write 0 bytes")

            let setRes = await MemoryExtension.runControl(
                ["set-config", "--enabled", "true", "--learn", "true", "--inject", "true",
                 "--consent", "true", "--agents", "claudeCode,codex,pi"],
                root: memRoot,
                binary: realBinary
            )
            _ = try setRes.get()
            let readBack = MemoryExtension.readState(at: memRoot)
            XCTAssertTrue(readBack.enabled)
            XCTAssertTrue(readBack.wantsLearn)
            XCTAssertTrue(readBack.wantsInject)
            XCTAssertEqual(readBack.pickedAgents, [.claudeCode, .codex, .pi])

            let delRes = await MemoryExtension.runControl(["delete-all"], root: memRoot, binary: realBinary)
            _ = try delRes.get()
            XCTAssertEqual(MemoryExtension.readState(at: memRoot), .off)
        }
    }

    // MARK: - Post-audit hardening tests (Codex dual-cache, Antigravity 0600/ownership, inject-only compaction, OpenCode args)

    func testAuditHardeningDualCodexTrustAntigravityPermissionsInjectOnlyAndOpenCodeLauncher() async throws {
        // 1. Mock a codex binary answering `app-server` `hooks/list` dynamically for whatever `-c hooks.<Event>=...` flags arrive.
        let mockCodex = root.appendingPathComponent("mock-codex", isDirectory: false)
        if let python3 = ["/usr/bin/python3", "/opt/homebrew/bin/python3"].first(where: FileManager.default.isExecutableFile) {
            let script = """
            #!\(python3)
            import json, re, sys
            args = sys.argv[1:]
            hooks = []
            idx = 0
            for i, a in enumerate(args):
                if a == "-c" and i + 1 < len(args) and args[i + 1].startswith("hooks.") and not args[i + 1].startswith("hooks.state="):
                    cnt = args[i + 1].count('{type="command",')
                    for _ in range(cnt):
                        hooks.append({"source": "sessionFlags", "eventName": "preToolUse", "key": f"k{idx}", "currentHash": f"h{idx}"})
                        idx += 1
            for raw in sys.stdin:
                msg = json.loads(raw)
                if msg.get("id") == 1:
                    sys.stdout.write(json.dumps({"id": 1, "result": {}}) + "\\n")
                    sys.stdout.flush()
                elif msg.get("id") == 2:
                    sys.stdout.write(json.dumps({"id": 2, "result": {"data": [{"hooks": hooks}]}}) + "\\n")
                    sys.stdout.flush()
                    sys.exit(0)
            """
            try Data(script.utf8).write(to: mockCodex)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockCodex.path)

            let active = MemoryExtension.State(
                enabled: true,
                wantsLearn: false,
                wantsInject: true,
                pickedAgents: allSix,
                consentAnswered: true
            )
            let hooks = makeHooks(state: active, agentTools: true, missions: true)
            try FileManager.default.createDirectory(at: agyHooks.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try hooks.setOn(true)
            await hooks.refresh(codex: mockCodex)

            // Both `launch/codex` and `launch/codex.island` exist simultaneously and cache both trust variants!
            let codexMain = try XCTUnwrap(hooks.launchURL(.codex))
            let codexIsland = try XCTUnwrap(hooks.islandLaunchURL(.codex))
            XCTAssertTrue(FileManager.default.fileExists(atPath: codexMain.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: codexIsland.path))
            let cacheData = try Data(contentsOf: CodexHookTrust.hooksCacheURL(guard: hooks.guardFiles))
            let cacheObj = try XCTUnwrap(JSONSerialization.jsonObject(with: cacheData) as? [String: Any])
            let cacheEntries = try XCTUnwrap(cacheObj["entries"] as? [String: Any])
            XCTAssertEqual(cacheEntries.count, 2, "full and island Codex hook sets coexist in codex-hooks-trust.json")

            // 2. Inject-only mode still attaches Copilot preCompact + sessionEnd, pi session_compact, and OpenCode RECORD=false!
            let copilotHooks = try XCTUnwrap(hooks.copilotHooks()["hooks"] as? [String: [[String: Any]]])
            for ev in ["sessionStart", "preCompact", "userPromptSubmitted", "sessionEnd"] {
                let cmds = (copilotHooks[ev] ?? []).compactMap { $0["bash"] as? String }
                XCTAssertTrue(cmds.contains(where: { $0.contains("coral-memory") }), "inject-only Copilot needs \(ev)")
            }
            let stopCmds = (copilotHooks["agentStop"] ?? []).compactMap { $0["bash"] as? String }
            XCTAssertFalse(stopCmds.contains(where: { $0.contains("coral-memory") }), "inject-only Copilot must not attach agentStop")

            let piMemSource = try String(contentsOf: hooks.piMemoryURL, encoding: .utf8)
            XCTAssertTrue(piMemSource.contains("const LEARN = false"))
            XCTAssertTrue(piMemSource.contains("const INJECT = true"))
            XCTAssertTrue(piMemSource.contains(#"pi.on("session_compact""#))
            let ocIslandSource = try String(contentsOf: hooks.openCodeMemoryIslandFolder.appendingPathComponent("server.js"), encoding: .utf8)
            XCTAssertTrue(ocIslandSource.contains("const RECORD = false"))

            // 3. Antigravity hooks.json and mcp_config.json are written 0600, refuse symlinks, and only remove owned entries.
            let hooksPerms = try FileManager.default.attributesOfItem(atPath: agyHooks.path)[.posixPermissions] as? NSNumber
            let mcpPerms = try FileManager.default.attributesOfItem(atPath: agyMCP.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual((hooksPerms?.intValue ?? 0) & 0o777, 0o600)
            XCTAssertEqual((mcpPerms?.intValue ?? 0) & 0o777, 0o600)

            let foreignHooks = #"{"coral-memory":{"SessionStart":[{"type":"command","command":"/opt/other/coral-memory hook --root /opt/other","timeout":10}]}}"#
            try Data(foreignHooks.utf8).write(to: agyHooks)
            try hooks.removeAntigravityMemory()
            let stillForeign = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyHooks)) as? [String: Any])
            XCTAssertNotNil(stillForeign["coral-memory"], "foreign installation entry must not be removed")

            let targetVictim = root.appendingPathComponent("victim.json")
            try Data("{\"keep\":true}".utf8).write(to: targetVictim)
            try FileManager.default.removeItem(at: agyHooks)
            try FileManager.default.createSymbolicLink(at: agyHooks, withDestinationURL: targetVictim)
            try? hooks.syncAntigravityMemory(agyHere: true)
            XCTAssertEqual(try String(contentsOf: targetVictim, encoding: .utf8), "{\"keep\":true}", "symlink target must never be overwritten")
        }

        // 4. AntigravityPromptWatch.takeSession atomically returns `(id, folder)` once so Cmd+W and .gone never double-flush.
        let agyLogDir = root.appendingPathComponent("agy-logs-2", isDirectory: true)
        let watch = await MainActor.run { () -> (String, String?)? in
            let w = AntigravityPromptWatch(logs: agyLogDir)
            w.register(conversation: "7ed1f443-472d-4553-9782-1d83f4a81e9f", tab: "tab-close", folder: "/Users/tester/repo") { _, _ in }
            let first = w.takeSession(forTab: "tab-close")
            XCTAssertNil(w.takeSession(forTab: "tab-close"))
            return first
        }
        XCTAssertEqual(watch?.0, "7ed1f443-472d-4553-9782-1d83f4a81e9f")
        XCTAssertEqual(watch?.1, "/Users/tester/repo")

        // 5. OpenCode launcher flag scanning stops at `--` and skips global flags before non-server subcommands.
        let home = root.appendingPathComponent("oc-home", isDirectory: true)
        let realBin = root.appendingPathComponent("oc-bin", isDirectory: true)
        let hookFolder = root.appendingPathComponent("oc-hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hookFolder.appendingPathComponent("launch"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: hookFolder.appendingPathComponent("hooks-on").path, contents: nil)
        try Data("{}".utf8).write(to: hookFolder.appendingPathComponent("launch/opencode"))
        let ocExe = realBin.appendingPathComponent("opencode")
        try "#!/bin/sh\nfor a; do printf '[%s]' \"$a\"; done; printf '\\n'\n".write(to: ocExe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ocExe.path)
        let integration = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration", isDirectory: true)
        let env = [
            "HOME": home.path,
            "CORAL_TERMINAL_HOOKS": hookFolder.path,
            "PATH": integration.appendingPathComponent("bin").path + ":" + realBin.path + ":/usr/bin:/bin",
        ]
        func runOC(_ args: [String]) throws -> String {
            let p = Process()
            let out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            p.arguments = ["-q", "/dev/null", integration.appendingPathComponent("bin/opencode").path] + args
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = out
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "^D\u{8}\u{8}", with: "")
        }
        XCTAssertEqual(try runOC(["--log-level", "debug", "auth", "list"]), "[--log-level][debug][auth][list]\n")
        XCTAssertEqual(try runOC(["run", "--", "--version"]), "[run][--standalone][--][--version]\n")
    }

    // MARK: - Live 6-agent + Missions brief.json integration check (MEM3.1 & MEM3.2)

    func testLiveAllSixAgentsAndMissionStepBriefCompositionEndToEnd() async throws {
        guard let realBinary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        let projectDir = root.appendingPathComponent("sample-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectDir.appendingPathComponent(".git"), withIntermediateDirectories: true)

        // Enable Memory across all 6 agents in isolated `memRoot`.
        _ = try await MemoryExtension.runControl(
            ["set-config", "--enabled", "true", "--learn", "true", "--inject", "true",
             "--consent", "true", "--agents", "claudeCode,codex,copilot,openCode,antigravity,pi"],
            root: memRoot,
            binary: realBinary
        ).get()

        // Seed USER.md and the project's INDEX.md via `coral-memory ctl edit` so both SessionStart recall
        // and `coral-memory mcp` `memory_search` return deterministic facts across all 6 agents.
        let userBody = "## Preferences\n- Keep pull requests under 300 lines and run verify-mem3-suite before merging.\n"
        _ = try await MemoryExtension.runControl(
            ["edit", "--path", "USER.md", "--stdin"],
            stdin: Data(userBody.utf8),
            root: memRoot,
            binary: realBinary
        ).get()
        let indexBody = "## Build & Test\n- Run `./scripts/verify-mem3-suite.sh --strict` for full regression verification.\n"
        _ = try await MemoryExtension.runControl(
            ["edit", "--project-root", projectDir.path, "--file", "INDEX.md", "--stdin"],
            stdin: Data(indexBody.utf8),
            root: memRoot,
            binary: realBinary
        ).get()

        let active = MemoryExtension.readState(at: memRoot)
        let hooks = AgentHooks(
            guard: AgentGuard(folder: guardFolder),
            hookBinary: fakeHook,
            openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
            antigravityHooks: agyHooks,
            notchHook: root.appendingPathComponent("no-notch/coral-hook", isDirectory: false),
            agentTools: true,
            missionsGuide: true,
            codexConfig: root.appendingPathComponent("codex.toml"),
            memoryBinary: realBinary,
            memoryRoot: memRoot,
            memoryState: active,
            memoryBinaryPresent: true,
            antigravityMCP: agyMCP
        )
        try hooks.setOn(true)
        try hooks.guardFiles.setBriefs(["STEP1": "Mission step S1: wire token refresh"])

        func runShell(_ command: String, stdin: [String: Any], env extraEnv: [String: String] = [:]) throws -> String {
            let p = Process()
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extraEnv { env[k] = v }
            p.environment = env
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice
            try p.run()
            let payload = try JSONSerialization.data(withJSONObject: stdin)
            try inPipe.fileHandleForWriting.write(contentsOf: payload)
            try inPipe.fileHandleForWriting.close()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, command)
            return String(decoding: out, as: UTF8.self)
        }

        func runMCPSearch(agent: String, query: String, extraEnv: [String: String] = [:]) throws -> String {
            let p = Process()
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.executableURL = realBinary
            p.arguments = ["mcp", "--agent", agent, "--root", memRoot.path]
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extraEnv { env[k] = v }
            p.environment = env
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice
            try p.run()
            let lines = [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"memory_search","arguments":{"query":"\#(query)","project":"\#(projectDir.path)"}}}"#,
            ].joined(separator: "\n") + "\n"
            try inPipe.fileHandleForWriting.write(contentsOf: Data(lines.utf8))
            try inPipe.fileHandleForWriting.close()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, agent)
            return String(decoding: out, as: UTF8.self)
        }

        // 1 & 2. Claude Code and Codex: Missions `brief.json` AND Memory `SessionStart` both arrive at `startup` and `compact`,
        // plus `coral-memory mcp` `memory_search` finds `verify-mem3-suite`.
        for (agentName, guardKind) in [("claudeCode", "claude"), ("codex", "codex")] {
            for source in ["startup", "compact"] {
                let briefReply = try runShell(
                    hooks.guardFiles.briefCommand(guardKind),
                    stdin: ["hook_event_name": "SessionStart", "session_id": "s-\(agentName)", "source": source, "cwd": projectDir.path],
                    env: [PermissionLaunch.agentVariable: "STEP1"]
                )
                XCTAssertTrue(briefReply.contains("Mission step S1: wire token refresh"), "\(agentName) \(source) brief")

                let memReply = try runShell(
                    hooks.memoryHookCommand(agent: agentName),
                    stdin: ["hook_event_name": "SessionStart", "session_id": "s-\(agentName)", "source": source, "cwd": projectDir.path],
                    env: [PermissionLaunch.agentVariable: "STEP1"]
                )
                XCTAssertTrue(memReply.contains("verify-mem3-suite"), "\(agentName) \(source) memory")
            }
            let mcpOut = try runMCPSearch(agent: agentName, query: "verify-mem3-suite")
            XCTAssertTrue(mcpOut.contains("verify-mem3-suite.sh --strict"), "\(agentName) mcp search")
        }

        // 3. Copilot: sessionStart -> preCompact -> userPromptSubmitted re-injects context, plus MCP search.
        let copilotStart = try runShell(
            hooks.memoryHookCommand(agent: "copilot", event: "sessionStart"),
            stdin: ["sessionId": "cp-1", "cwd": projectDir.path]
        )
        XCTAssertTrue(copilotStart.contains("verify-mem3-suite"))
        _ = try runShell(
            hooks.memoryHookCommand(agent: "copilot", event: "preCompact"),
            stdin: ["sessionId": "cp-1", "cwd": projectDir.path]
        )
        let copilotPostCompact = try runShell(
            hooks.memoryHookCommand(agent: "copilot", event: "userPromptSubmitted"),
            stdin: ["sessionId": "cp-1", "cwd": projectDir.path, "prompt": "continue"]
        )
        XCTAssertTrue(copilotPostCompact.contains("verify-mem3-suite"), "Copilot post-compaction re-injection")
        XCTAssertTrue(try runMCPSearch(agent: "copilot", query: "verify-mem3-suite").contains("verify-mem3-suite.sh --strict"))

        // 4. Antigravity: scoped to CORAL_TERMINAL_TAB when antigravityGlobal == false, plus MCP search.
        let agyOutside = try runShell(
            hooks.memoryHookCommand(agent: "antigravity"),
            stdin: ["hookEventName": "SessionStart", "conversationId": "7ed1f443-472d-4553-9782-1d83f4a81e9f", "cwd": projectDir.path],
            env: ["CORAL_TERMINAL_TAB": ""]
        )
        XCTAssertTrue(agyOutside.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "outside Terminal tab must stay silent")
        let agyInside = try runShell(
            hooks.memoryHookCommand(agent: "antigravity"),
            stdin: ["hookEventName": "SessionStart", "conversationId": "7ed1f443-472d-4553-9782-1d83f4a81e9f", "cwd": projectDir.path],
            env: ["CORAL_TERMINAL_TAB": "tab-agy-1"]
        )
        XCTAssertTrue(agyInside.contains("injectSteps"))
        XCTAssertTrue(agyInside.contains("verify-mem3-suite"))
        let agyMCPOut = try runMCPSearch(agent: "antigravity", query: "verify-mem3-suite", extraEnv: ["CORAL_TERMINAL_TAB": "tab-agy-1"])
        XCTAssertTrue(agyMCPOut.contains("verify-mem3-suite.sh --strict"))

        // 5 & 6. OpenCode and `pi`: execute their generated JS extensions in real Node.js against `coral-memory`, plus MCP search.
        XCTAssertTrue(try runMCPSearch(agent: "openCode", query: "verify-mem3-suite").contains("verify-mem3-suite.sh --strict"))
        XCTAssertTrue(try runMCPSearch(agent: "pi", query: "verify-mem3-suite").contains("verify-mem3-suite.sh --strict"))

        if let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile) {
            let ocPluginURL = hooks.openCodeMemoryFolder.appendingPathComponent("server.js")
            let piExtURL = hooks.piMemoryURL
            let driver = root.appendingPathComponent("verify-js.mjs")
            let driverJS = """
            import ocMod from \(GuardQuote.json(ocPluginURL.absoluteString))
            import piMod from \(GuardQuote.json(piExtURL.absoluteString))

            // Drive OpenCode 2 setup(ctx)
            const hooksMap = {}
            let pushEvent = null
            const ocStop = await ocMod.setup({
              location: { directory: \(GuardQuote.json(projectDir.path)) },
              session: {
                get: async () => ({ id: "ses_oc_1" }),
                context: async () => [],
                hook: async (name, fn) => { hooksMap[name] = fn },
              },
              tool: { hook: async () => {} },
              event: {
                subscribe: () => ({
                  async *[Symbol.asyncIterator]() {
                    await new Promise((r) => { pushEvent = r })
                  },
                }),
              },
            })
            await hooksMap.prompt({ sessionID: "ses_oc_1", prompt: { text: "hello" } })
            const ocSys = []
            hooksMap.context({ sessionID: "ses_oc_1", system: ocSys })
            pushEvent?.()
            await ocStop()

            // Drive pi extension
            const piHandlers = {}
            let registeredMCP = null
            piMod({
              registerMcpServer: (name, cfg) => { registeredMCP = { name, cfg } },
              getAllTools: () => [{ name: "mcp__coral_memory__memory_search" }],
              on: (ev, fn) => { piHandlers[ev] = fn },
            })
            const piCtx = {
              cwd: \(GuardQuote.json(projectDir.path)),
              sessionManager: { getSessionId: () => "pi_ses_1", getSessionFile: () => "" },
            }
            await piHandlers.session_start({ reason: "startup" }, piCtx)
            const sections1 = {}
            await piHandlers.before_agent_start({ systemPromptOptions: { sections: sections1 } })
            await piHandlers.session_compact({}, piCtx)
            const sections2 = {}
            await piHandlers.before_agent_start({ systemPromptOptions: { sections: sections2 } })

            console.log(JSON.stringify({
              ocInjected: ocSys.map((x) => x.text).join("\\n"),
              piMCP: registeredMCP?.name,
              piStart: sections1["coral-memory"] ?? "",
              piCompact: sections2["coral-memory"] ?? "",
            }))
            """
            try Data(driverJS.utf8).write(to: driver)
            let p = Process()
            let outPipe = Pipe()
            p.executableURL = URL(fileURLWithPath: node)
            p.arguments = [driver.path]
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice
            try p.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            let res = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertTrue((res["ocInjected"] as? String ?? "").contains("verify-mem3-suite"))
            XCTAssertEqual(res["piMCP"] as? String, "coral-memory")
            XCTAssertTrue((res["piStart"] as? String ?? "").contains("verify-mem3-suite"))
            XCTAssertTrue((res["piCompact"] as? String ?? "").contains("verify-mem3-suite"))
        }
    }
}
#endif
