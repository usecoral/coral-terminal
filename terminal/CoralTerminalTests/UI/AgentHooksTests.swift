import enum CoralKit.AntigravityHooks
import XCTest
@testable import CoralTerminal

/// T3.5: Coral Terminal's own agent hooks. The files each start carries (the guard's hook first, then Coral's events),
/// Codex's trust for every hook, the switch, the launcher files, the Coral Island check, how a start takes them, and
/// the launcher script itself with fake agents. Everything under a temp folder; nothing in the real home.
final class AgentHooksTests: XCTestCase {
    private var root: URL!
    private var hooks: AgentHooks!
    private let binary = URL(fileURLWithPath: "/Applications/Coral Terminal.app/Contents/Helpers/coral-hook")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AgentHooksTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        hooks = AgentHooks(guard: AgentGuard(folder: root.appendingPathComponent("guard", isDirectory: true)),
                           hookBinary: binary, openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                           antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                           notchHook: root.appendingPathComponent("no-notch/coral-hook"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var coral: String { #"/bin/sh -c '[ -x "$0" ] || exit 0; exec "$0" "$@"' "/Applications/Coral Terminal.app/Contents/Helpers/coral-hook""# }

    // MARK: Files

    func testClaudeSettingsRunTheGuardFirstThenEveryCoralEvent() throws {
        let hooksByEvent = try XCTUnwrap(hooks.claudeSettings()["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(hooksByEvent.keys), Set((AgentHooks.claudeToolEvents + AgentHooks.claudePlainEvents).map(\.name)))
        let pre = try XCTUnwrap(hooksByEvent["PreToolUse"])
        XCTAssertEqual(pre.count, 2)
        let first = try XCTUnwrap((pre[0]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["command"] as? String, hooks.guardFiles.hookCommand("claude"))
        XCTAssertEqual(first["timeout"] as? Int, 30)
        let second = try XCTUnwrap((pre[1]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(second["command"] as? String, coral)
        XCTAssertEqual(pre[1]["matcher"] as? String, "*")
        let stop = try XCTUnwrap(hooksByEvent["Stop"]?.first)
        XCTAssertNil(stop["matcher"])
        let permission = try XCTUnwrap((hooksByEvent["PermissionRequest"]?.first?["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(permission["timeout"] as? Int, 86_400)
    }

    func testCopilotHooksNameTheEventAndKeepTheGuardFirst() throws {
        let all = try XCTUnwrap(hooks.copilotHooks()["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(all["preToolUse"]?.first?["bash"] as? String, hooks.guardFiles.hookCommand("copilot"))
        XCTAssertEqual(all["preToolUse"]?.last?["bash"] as? String, coral + " --agent copilot --event preToolUse")
        XCTAssertEqual(all["agentStop"]?.first?["bash"] as? String, coral + " --agent copilot --event agentStop")
        XCTAssertEqual(all.count, AgentHooks.copilotEvents.count)
    }

    func testCodexOverridesGroupThePreToolUseHooksAndCountEveryHandler() {
        let overrides = hooks.codexOverrides()
        XCTAssertEqual(overrides.count, Set((AgentHooks.codexToolEvents + AgentHooks.codexPlainEvents).map(\.name)).count)
        let pre = overrides[0]
        XCTAssertTrue(pre.hasPrefix(#"hooks.PreToolUse=[{matcher="*",hooks=[{type="command",command="/bin/sh "#), pre)
        XCTAssertEqual(pre.components(separatedBy: "{matcher=").count - 1, 2)
        XCTAssertTrue(overrides.contains { $0.hasPrefix(#"hooks.Stop=[{hooks=[{type="command",command="/bin/sh -c '"#) })
        XCTAssertTrue(overrides.allSatisfy { !$0.contains("\n") })
        XCTAssertEqual(AgentHooks.codexHandlerCount, 11)
        // MS2.4: the guard's brief first at SessionStart, then Coral's own.
        let start = overrides.first { $0.hasPrefix("hooks.SessionStart=") } ?? ""
        XCTAssertTrue(start.hasPrefix(#"hooks.SessionStart=[{hooks=[{type="command",command="/bin/sh "#), start)
        XCTAssertTrue(start.contains(#"' codex brief",timeout=10}]}"#), start)
        XCTAssertEqual(start.components(separatedBy: "{hooks=").count - 1, 2)
    }

    func testCodexArgumentsNeedATrustForEveryHook() throws {
        XCTAssertNil(hooks.codexArguments(trust: nil))
        XCTAssertNil(hooks.codexArguments(trust: [.init(key: "k", hash: "h")]))
        let trust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "/<session-flags>/config.toml:e:\($0):0", hash: "sha256:\($0)") }
        let arguments = try XCTUnwrap(hooks.codexArguments(trust: trust))
        XCTAssertEqual(arguments.count, 2 * (hooks.codexOverrides().count + 1))
        XCTAssertEqual(arguments.last, CodexHookTrust.trustOverride(trust))
        XCTAssertEqual(CodexHookTrust.trustOverride(Array(trust.prefix(2))),
                       #"hooks.state={"/<session-flags>/config.toml:e:0:0"={trusted_hash="sha256:0"},"#
                       + #""/<session-flags>/config.toml:e:1:0"={trusted_hash="sha256:1"}}"#)
    }

    func testParseAllKeepsOnlySessionFlagHooksInOrder() {
        let answer = #"""
        {"id":2,"result":{"data":[{"cwd":"/","hooks":[
        {"source":"user","eventName":"stop","key":"/Users/me/.codex/hooks.json:stop:0:0","currentHash":"sha256:u"},
        {"source":"sessionFlags","eventName":"preToolUse","key":"/<session-flags>/config.toml:pre_tool_use:0:0","currentHash":"sha256:a"},
        {"source":"sessionFlags","eventName":"stop","key":"/<session-flags>/config.toml:stop:0:0","currentHash":"sha256:b"}]}]}}
        """#
        XCTAssertEqual(CodexHookTrust.parseAll(hooksList: Data(answer.utf8)), [
            .init(key: "/<session-flags>/config.toml:pre_tool_use:0:0", hash: "sha256:a"),
            .init(key: "/<session-flags>/config.toml:stop:0:0", hash: "sha256:b"),
        ])
        XCTAssertEqual(CodexHookTrust.parseAll(hooksList: Data("nope".utf8)), [])
    }

    func testOpenCodePluginIsCoralIslandsWithThisAppsHookAndFolder() {
        let source = hooks.openCodePlugin()
        XCTAssertTrue(source.contains(#"const HOOK = "/Applications/Coral Terminal.app/Contents/Helpers/coral-hook""#))
        XCTAssertTrue(source.contains("const SUPPORT = \"\(root.path)/support\""), String(source.prefix(900)))
        // Coral Island's folder is gone from it.
        XCTAssertFalse(source.contains(#""Application Support", "Coral")"#))
    }

    func testAPathAShellWouldReadIsNotAvailable() {
        XCTAssertTrue(hooks.isAvailable)
        for path in [#"/A "B"/coral-hook"#, "/A $B/coral-hook", "/A `B`/coral-hook", #"/A\B/coral-hook"#, "rel/coral-hook"] {
            XCTAssertFalse(AgentHooks.isSafe(path), path)
        }
    }

    // MARK: Switch and files on disk

    func testTurningOnWritesEveryFileOwnerOnlyAndOffRemovesOnlyTheSwitch() throws {
        XCTAssertFalse(hooks.isOn)
        try hooks.setOn(true)
        XCTAssertTrue(hooks.isOn)
        for file in hooks.files {
            let url = hooks.folder.appendingPathComponent(file.path)
            XCTAssertEqual(try Data(contentsOf: url), file.contents, file.path)
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
            XCTAssertEqual(mode & 0o077, 0, file.path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hooks.guardFiles.scriptURL.path))
        try hooks.setOn(false)
        XCTAssertFalse(hooks.isOn)
        XCTAssertTrue(FileManager.default.fileExists(atPath: hooks.claudeSettingsURL.path))
        try hooks.setOn(false)
    }

    // MARK: Antigravity (one shared entry in agy's own hooks file)

    private var agyFile: URL { root.appendingPathComponent("gemini/config/hooks.json") }
    private func agyJSON() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyFile)) as? [String: Any])
    }

    func testOnAddsCoralsAntigravityEntryKeepingTheUsersAndOffTakesItOut() throws {
        try FileManager.default.createDirectory(at: agyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"lint-guard":{"Stop":[{"type":"command","command":"/u/done.sh"}]}}"#.utf8).write(to: agyFile)
        try hooks.setOn(true)
        let on = try agyJSON()
        XCTAssertNotNil(on["lint-guard"])
        XCTAssertTrue(AntigravityHooks.hasEntry(on))
        XCTAssertTrue(AntigravityHooks.entryCommands(on).allSatisfy { $0 == coral + " --agent antigravity" })
        XCTAssertTrue(AntigravityHooks.isAppEntry(on))
        try hooks.setOn(false)
        let off = try agyJSON()
        XCTAssertNil(off["coral"])
        XCTAssertNotNil(off["lint-guard"])
    }

    func testNoEntryWithoutAgyAndNoneOverAnotherCorals() throws {
        // No ~/.gemini: agy isn't on this Mac.
        try hooks.setOn(true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: agyFile.path))
        try hooks.setOn(false)
        // Coral for the notch's entry is there: it reaches this app too, so it stays as it is, on and off.
        let notchHook = root.appendingPathComponent("notch-app/coral-hook")
        try FileManager.default.createDirectory(at: notchHook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: notchHook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notchHook.path)
        let notch = AgentHooks.command(binary: notchHook, arguments: " --agent antigravity")
        try FileManager.default.createDirectory(at: agyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let theirs = try XCTUnwrap(AntigravityHooks.merged(nil, command: notch))
        try theirs.write(to: agyFile)
        try hooks.setOn(true)
        XCTAssertEqual(try Data(contentsOf: agyFile), theirs)
        try hooks.setOn(false)
        XCTAssertEqual(try Data(contentsOf: agyFile), theirs)
    }

    func testAStaleCoralEntryIsReplacedAndOffHandsItToTheNotchApp() throws {
        try FileManager.default.createDirectory(at: agyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A Coral entry whose coral-hook is gone (a deleted build): replaced with this app's.
        let gone = #"/bin/sh -c '[ -x "$0" ] || exit 0; exec "$0" "$@"' "/nowhere/Coral Terminal.app/Contents/Helpers/coral-hook" --agent antigravity"#
        try XCTUnwrap(AntigravityHooks.merged(nil, command: gone)).write(to: agyFile)
        try hooks.addAntigravity()
        XCTAssertEqual(Set(AntigravityHooks.entryCommands(try agyJSON())), [coral + " --agent antigravity"])
        XCTAssertEqual(AgentHooks.hookPaths([gone]), ["/nowhere/Coral Terminal.app/Contents/Helpers/coral-hook"])
        // Off, with Coral for the notch here: the entry goes over to its hook, so it keeps its sessions.
        let notch = root.appendingPathComponent("notch/coral-hook")
        try FileManager.default.createDirectory(at: notch.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: notch)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notch.path)
        let withNotch = AgentHooks(guard: hooks.guardFiles, hookBinary: binary,
                                   openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                                   antigravityHooks: agyFile, notchHook: notch)
        try withNotch.removeAntigravity()
        XCTAssertEqual(AgentHooks.hookPaths(AntigravityHooks.entryCommands(try agyJSON())), Array(repeating: notch.path, count: 5))
        // The notch app's entry isn't this app's: off leaves it.
        try withNotch.removeAntigravity()
        XCTAssertTrue(AntigravityHooks.hasEntry(try agyJSON()))
    }

    func testAntigravityFileThatIsntJSONIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: agyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: agyFile)
        try hooks.setOn(true)
        XCTAssertEqual(try String(contentsOf: agyFile, encoding: .utf8), "{ not json")
    }

    func testASymlinkedSwitchOrFolderIsRefused() throws {
        try hooks.install()
        try FileManager.default.createSymbolicLink(at: hooks.onURL, withDestinationURL: root)
        XCTAssertFalse(hooks.isOn)
        XCTAssertThrowsError(try hooks.setOn(true))
    }

    func testLaunchFilesAndCodexOnlyWithItsTrust() throws {
        try hooks.install()
        let codex = root.appendingPathComponent("codex")
        FileManager.default.createFile(atPath: codex.path, contents: Data("x".utf8))
        let trust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h\($0)") }
        try hooks.writeLaunchFiles(codex: (codex, trust))
        func read(_ kind: AgentKind) -> String? {
            hooks.launchURL(kind).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        XCTAssertEqual(read(.claudeCode), "--settings\n\(hooks.claudeSettingsURL.path)\n")
        XCTAssertEqual(read(.copilot), "--plugin-dir\n\(hooks.copilotFolder.path)\n")
        // pi: the guard's extension and the card's, each after its own -e.
        XCTAssertEqual(read(.pi), "-e\n\(hooks.guardFiles.piGuardURL.path)\n-e\n\(hooks.piExtensionURL.path)\n")
        let guardJS = try String(contentsOf: hooks.guardFiles.piGuardURL, encoding: .utf8)
        XCTAssertTrue(guardJS.contains("const GUARD = " + GuardQuote.json(hooks.guardFiles.folder.path)))
        let cardJS = try String(contentsOf: hooks.piExtensionURL, encoding: .utf8)
        XCTAssertTrue(cardJS.contains("const HOOK = " + GuardQuote.json(hooks.hookBinary.path)))
        let openCode = try XCTUnwrap(read(.openCode))
        XCTAssertTrue(openCode.contains(URL(fileURLWithPath: hooks.openCodeFolder.path, isDirectory: true).absoluteString))
        XCTAssertTrue(openCode.contains(URL(fileURLWithPath: hooks.guardFiles.openCodeFolder.path, isDirectory: true).absoluteString))
        let codexFile = try XCTUnwrap(read(.codex)).split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(codexFile.first.map(String.init), "@ " + (AgentHooks.stamp(codex) ?? "?"))
        XCTAssertEqual(codexFile.dropFirst().dropLast().map(String.init), hooks.codexArguments(trust: trust))

        try hooks.writeLaunchFiles(codex: nil)
        XCTAssertNil(read(.codex))
        XCTAssertNotNil(read(.claudeCode))
    }

    func testTheStampIsWhatStatPrints() throws {
        let file = root.appendingPathComponent("agent")
        FileManager.default.createFile(atPath: file.path, contents: Data("12345".utf8))
        let stat = Process()
        let out = Pipe()
        stat.executableURL = URL(fileURLWithPath: "/usr/bin/stat")
        stat.arguments = ["-L", "-f", "%z %m", file.path]
        stat.standardOutput = out
        try stat.run()
        stat.waitUntilExit()
        let printed = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(AgentHooks.stamp(file), printed.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Coral Island

    func testCoralIslandHooksNeedItsHookAndTheAgentsConfigRunningIt() throws {
        let home = root.appendingPathComponent("home", isDirectory: true)
        func put(_ path: String, _ text: String, executable: Bool = false) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }
        try put(".claude/settings.json", #"{"hooks":{"Stop":[{"hooks":[{"command":"\"/x/coral-hook\""}]}]}}"#)
        try put(".codex/hooks.json", "coral-hook")
        try put(".copilot/hooks/coral.json", "coral-hook")
        try put(".config/opencode/plugins/coral.js", "coral-hook")
        // Coral for the notch's entry in agy's shared file, running its own coral-hook.
        let notchHook = home.appendingPathComponent("Library/Application Support/Coral/bin/coral-hook").path
        let agyEntry = try XCTUnwrap(AntigravityHooks.merged(nil, command: "\"\(notchHook)\" --agent antigravity"))
        try put(".gemini/config/hooks.json", String(decoding: agyEntry, as: UTF8.self))
        for kind in AgentHooks.kinds { XCTAssertFalse(AgentHooks.coralIslandHooks(kind, home: home, environment: [:]), "\(kind)") }

        // Coral Island 0.1.5's coral-hook only knew `run/hook.sock`: its hooks never reach a host, so this app's go in.
        try put("Library/Application Support/Coral/bin/coral-hook", "#!/bin/sh\n/hook.sock\n", executable: true)
        for kind in AgentHooks.kinds { XCTAssertFalse(AgentHooks.coralIslandHooks(kind, home: home, environment: [:]), "\(kind)") }
        try put("Library/Application Support/Coral/bin/coral-hook", "#!/bin/sh\n\0\(AgentHooks.reachesTerminal)\n", executable: true)
        // Coral Island has no hooks for pi: Coral Terminal's own always go in.
        for kind in AgentHooks.kinds where kind != .pi {
            XCTAssertTrue(AgentHooks.coralIslandHooks(kind, home: home, environment: [:]), "\(kind)")
        }
        XCTAssertFalse(AgentHooks.coralIslandHooks(.pi, home: home, environment: [:]))
        XCTAssertFalse(AgentHooks.coralIslandHooks(.shell, home: home, environment: [:]))
        // CODEX_HOME and XDG_CONFIG_HOME move where it looks.
        XCTAssertFalse(AgentHooks.coralIslandHooks(.codex, home: home, environment: ["CODEX_HOME": root.path]))
        XCTAssertFalse(AgentHooks.coralIslandHooks(.openCode, home: home, environment: ["XDG_CONFIG_HOME": root.path]))
        try put(".claude/settings.json", "{}")
        XCTAssertFalse(AgentHooks.coralIslandHooks(.claudeCode, home: home, environment: [:]))
        // T0.15's Copilot file runs this app's own hook: it counts with no Coral Island at all.
        let bare = root.appendingPathComponent("bare", isDirectory: true)
        try FileManager.default.createDirectory(at: bare.appendingPathComponent(".copilot/hooks"), withIntermediateDirectories: true)
        try #"{"bash":"\"/Applications/Coral Terminal.app/Contents/Helpers/coral-hook\" --agent copilot"}"#
            .write(to: bare.appendingPathComponent(".copilot/hooks/coral.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentHooks.coralIslandHooks(.copilot, home: bare, environment: [:]))
    }

    // MARK: A start

    func testAStartTakesTheHookFilesInPlaceOfTheGuards() throws {
        let rules = PermissionRules()
        let launch = AgentHooks.Launch(hooks: hooks, codexArguments: ["-c", "hooks.Stop=[]", "-c", "hooks.state={}"])
        func make(_ kind: AgentKind) -> PermissionLaunch {
            PermissionLaunch.make(kind: kind, agentID: "A1", rules: rules, guard: hooks.guardFiles, servers: [],
                                  codexTrust: .init(key: "k", hash: "h"))
        }
        XCTAssertEqual(make(.claudeCode).adding(launch, kind: .claudeCode).arguments,
                       ["--settings", hooks.claudeSettingsURL.path])
        XCTAssertEqual(make(.copilot).adding(launch, kind: .copilot).arguments.prefix(2),
                       ["--plugin-dir", hooks.copilotFolder.path])
        // pi: the guard's extension on every start, the card's beside it with the hooks; the guard holds live.
        let pi = make(.pi)
        XCTAssertEqual(pi.arguments, ["-e", hooks.guardFiles.piGuardURL.path])
        XCTAssertTrue(pi.liveGuard)
        XCTAssertEqual(pi.environment[PermissionLaunch.agentVariable], "A1")
        let piHooked = pi.adding(launch, kind: .pi)
        XCTAssertEqual(piHooked.arguments, ["-e", hooks.piExtensionURL.path, "-e", hooks.guardFiles.piGuardURL.path])
        XCTAssertEqual(piHooked.adding(launch, kind: .pi).arguments, piHooked.arguments, "added once")
        // The guard's hook and trust go; Coral's set, which holds the guard's hook too, comes first.
        XCTAssertEqual(make(.codex).adding(launch, kind: .codex).arguments, launch.codexArguments)
        let config = try XCTUnwrap(make(.openCode).adding(launch, kind: .openCode).environment["OPENCODE_CONFIG_CONTENT"])
        let plugins = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])?["plugin"] as? [String])
        XCTAssertEqual(plugins, [hooks.guardFiles.openCodeFolder, hooks.openCodeFolder].map {
            URL(fileURLWithPath: $0.path, isDirectory: true).absoluteString
        })
        // Without the guard: the hooks still join.
        let bare = PermissionLaunch.withoutGuard(kind: .claudeCode, rules: rules, servers: [])
        XCTAssertEqual(bare.adding(launch, kind: .claudeCode).arguments, ["--settings", hooks.claudeSettingsURL.path])
        // A Codex start whose guard trust was missing: the hooks bring the guard, live.
        let untrusted = PermissionLaunch.make(kind: .codex, agentID: "A1", rules: rules, guard: hooks.guardFiles,
                                              servers: [], codexTrust: nil)
        XCTAssertFalse(untrusted.liveGuard)
        XCTAssertTrue(untrusted.adding(launch, kind: .codex).liveGuard)
        // Codex without its trust, and no hooks at all: unchanged.
        let noTrust = AgentHooks.Launch(hooks: hooks, codexArguments: nil)
        XCTAssertEqual(make(.codex).adding(noTrust, kind: .codex), make(.codex))
        XCTAssertEqual(make(.claudeCode).adding(nil, kind: .claudeCode), make(.claudeCode))
    }

    // MARK: The launcher script

    private var integration: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/shell-integration", isDirectory: true)
    }

    /// Runs `agent` through the bundled launcher with `env`, on a terminal (`script` gives it one) unless `terminal`
    /// is false.
    private func launch(_ agent: String, _ arguments: [String], env: [String: String], terminal: Bool = true) throws -> String {
        let process = Process()
        let out = Pipe()
        let launcher = integration.appendingPathComponent("bin/\(agent)").path
        process.executableURL = URL(fileURLWithPath: terminal ? "/usr/bin/script" : launcher)
        process.arguments = terminal ? ["-q", "/dev/null", launcher] + arguments : arguments
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "^D\u{8}\u{8}", with: "")
        return text + "exit=\(process.terminationStatus)"
    }

    /// MS2.3: a typed agent with Coral's hooks gets its terminal session as its guard id, so it can lead with its
    /// edits held; never without the hooks, never a bad id, never in place of one already set.
    func testTheLauncherGivesATypedAgentItsSessionAsItsGuardID() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        let folder = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("launch"), withIntermediateDirectories: true)
        let url = real.appendingPathComponent("claude")
        try "#!/bin/sh\nprintf 'guard=%s\\n' \"${CORAL_GUARD_AGENT-}\"\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try "--settings\n/s.json\n".write(to: folder.appendingPathComponent("launch/claude"), atomically: true, encoding: .utf8)
        var env = ["HOME": root.path, "CORAL_TERMINAL_HOOKS": folder.path, "CORAL_TERMINAL_TAB": "4E744389-91C6-4680-8D46-C8E8B7CB11BF",
                   "PATH": integration.appendingPathComponent("bin").path + ":" + real.path + ":/usr/bin:/bin"]
        XCTAssertEqual(try launch("claude", [], env: env), "guard=\nexit=0", "hooks off: nothing")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("hooks-on").path, contents: nil)
        XCTAssertEqual(try launch("claude", [], env: env), "guard=4E744389-91C6-4680-8D46-C8E8B7CB11BF\nexit=0")
        XCTAssertEqual(try launch("claude", [], env: env.merging([PermissionLaunch.agentVariable: "T1"]) { $1 }), "guard=T1\nexit=0")
        env["CORAL_TERMINAL_TAB"] = "../x"
        XCTAssertEqual(try launch("claude", [], env: env), "guard=\nexit=0")
    }

    func testTheLauncherRunsTheRealAgentAndAddsTheHooksOnlyWhileOn() throws {
        let real = root.appendingPathComponent("real bin", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("launch"), withIntermediateDirectories: true)
        let fake = "#!/bin/sh\nfor a; do printf '[%s]' \"$a\"; done; printf 'occ=%s\\n' \"${OPENCODE_CONFIG_CONTENT-}\"\n"
        for name in ["claude", "codex", "opencode"] {
            let url = real.appendingPathComponent(name)
            try fake.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try "--settings\n/a b/s.json\n".write(to: folder.appendingPathComponent("launch/claude"), atomically: true, encoding: .utf8)
        let stamp = try XCTUnwrap(AgentHooks.stamp(real.appendingPathComponent("codex")))
        try "@ \(stamp)\n-c\nhooks.Stop=[{a=\"b c\"}]\n".write(to: folder.appendingPathComponent("launch/codex"),
                                                             atomically: true, encoding: .utf8)
        try #"{"plugin":["file:///p/"]}"#.write(to: folder.appendingPathComponent("launch/opencode"), atomically: true, encoding: .utf8)
        let env = ["HOME": home.path, "CORAL_TERMINAL_HOOKS": folder.path,
                   "PATH": integration.appendingPathComponent("bin").path + ":" + real.path + ":/usr/bin:/bin"]

        XCTAssertEqual(try launch("claude", ["a b", "-p"], env: env), "[a b][-p]occ=\nexit=0")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("hooks-on").path, contents: nil)
        XCTAssertEqual(try launch("claude", ["a b", "-p"], env: env), "[--settings][/a b/s.json][a b][-p]occ=\nexit=0")
        XCTAssertEqual(try launch("codex", ["exec", "x"], env: env), "[-c][hooks.Stop=[{a=\"b c\"}]][exec][x]occ=\nexit=0")
        // Not at a terminal (a script's pipe, another agent's tool): nothing added.
        XCTAssertEqual(try launch("claude", ["x"], env: env, terminal: false), "[x]occ=\nexit=0")
        XCTAssertEqual(try launch("opencode", ["run"], env: env), "[run][--standalone]occ={\"plugin\":[\"file:///p/\"]}\nexit=0")
        XCTAssertEqual(try launch("opencode", [], env: env), "[--standalone]occ={\"plugin\":[\"file:///p/\"]}\nexit=0")
        XCTAssertEqual(try launch("opencode", ["auth", "list"], env: env), "[auth][list]occ={\"plugin\":[\"file:///p/\"]}\nexit=0")
        // OpenCode config the person set stays theirs.
        XCTAssertEqual(try launch("opencode", ["run"], env: env.merging(["OPENCODE_CONFIG_CONTENT": "{}"]) { $1 }),
                       "[run]occ={}\nexit=0")
        // Another Codex binary: its trust isn't this one's, so nothing is added.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                              ofItemAtPath: real.appendingPathComponent("codex").path)
        XCTAssertEqual(try launch("codex", ["exec"], env: env), "[exec]occ=\nexit=0")
        // Coral Island's hooks for Claude Code from a coral-hook too old to reach Coral Terminal: ours still go in.
        let island = home.appendingPathComponent("Library/Application Support/Coral/bin")
        let islandHook = island.appendingPathComponent("coral-hook")
        try FileManager.default.createDirectory(at: island, withIntermediateDirectories: true)
        try "#!/bin/sh\n/hook.sock\n".write(to: islandHook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: islandHook.path)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try "coral-hook".write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]occ=\nexit=0")
        // One that reaches it: none of ours. A NUL, as in the real binary, which grep reads only with -a.
        try "#!/bin/sh\n\0\(AgentHooks.reachesTerminal)\n".write(to: islandHook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: islandHook.path)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[x]occ=\nexit=0")
        // A symlinked launch file isn't the app's own.
        try FileManager.default.removeItem(at: home.appendingPathComponent(".claude/settings.json"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("launch/claude"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("launch/claude"),
                                                   withDestinationURL: folder.appendingPathComponent("launch/codex"))
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[x]occ=\nexit=0")
        // Another build's launchers on PATH are skipped on the way to the real agent.
        let other = root.appendingPathComponent("Other.app bin", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: integration.appendingPathComponent("bin/codex"), to: other.appendingPathComponent("codex"))
        var twice = env
        twice["PATH"] = integration.appendingPathComponent("bin").path + ":" + other.path + ":" + real.path + ":/usr/bin:/bin"
        XCTAssertEqual(try launch("codex", ["exec"], env: twice), "[exec]occ=\nexit=0")
        // No real copilot on PATH.
        XCTAssertEqual(try launch("copilot", [], env: env), "copilot: command not found\nexit=127")

        // pi: another program named pi (cln's digits of π, a binary or a shell script) gets nothing added.
        try "-e\n/g/pi/guard.js\n".write(to: folder.appendingPathComponent("launch/pi"), atomically: true, encoding: .utf8)
        let piURL = real.appendingPathComponent("pi")
        try fake.write(to: piURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piURL.path)
        XCTAssertEqual(try launch("pi", ["1000"], env: env), "[1000]occ=\nexit=0")
        // pi behind a version manager's shim: volta (a link to volta-shim) and mise (a link to mise) are asked which pi
        // they run; a pi.dev pi gets its extension, anything else doesn't. The shim itself still runs.
        let tools = root.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let realPi = tools.appendingPathComponent("cli.js")
        try "#!/usr/bin/env node\n".write(to: realPi, atomically: true, encoding: .utf8)
        for manager in ["volta", "mise"] {
            let shim = tools.appendingPathComponent(manager == "volta" ? "volta-shim" : "mise")
            try fake.write(to: shim, atomically: true, encoding: .utf8)
            let which = tools.appendingPathComponent(manager == "volta" ? "volta" : "mise-cmd")
            try? FileManager.default.removeItem(at: piURL)
            try FileManager.default.createSymbolicLink(at: piURL, withDestinationURL: shim)
            let cli = real.appendingPathComponent(manager)
            try? FileManager.default.removeItem(at: cli)
            try "#!/bin/sh\n[ \"$1\" = which ] && [ \"$2\" = pi ] && echo '\(realPi.path)'\n".write(to: cli, atomically: true, encoding: .utf8)
            for url in [shim, cli] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            _ = which
            XCTAssertEqual(try launch("pi", ["go"], env: env), "[-e][/g/pi/guard.js][go]occ=\nexit=0", manager)
            try "#!/bin/sh\necho /bin/ls\n".write(to: cli, atomically: true, encoding: .utf8)
            XCTAssertEqual(try launch("pi", ["go"], env: env), "[go]occ=\nexit=0", "\(manager) runs another pi")
        }
        try? FileManager.default.removeItem(at: piURL)
        // pi.dev's agent, a node script: its extension goes in.
        if let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile) {
            let script = "#!/usr/bin/env node\nconsole.log(process.argv.slice(2).map((a) => `[${a}]`).join(\"\") + \"occ=\")\n"
            try script.write(to: piURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piURL.path)
            var withNode = env
            withNode["PATH"] = env["PATH"]! + ":" + (node as NSString).deletingLastPathComponent
            XCTAssertEqual(try launch("pi", ["fix it"], env: withNode), "[-e][/g/pi/guard.js][fix it]occ=\nexit=0")
        }
    }

    // MARK: Agent tools (AS1)

    private func tools(_ on: Bool, missions: Bool = false, codexConfig: String? = nil) -> AgentHooks {
        let config = root.appendingPathComponent("codex-config.toml")
        try? FileManager.default.removeItem(at: config)
        if let codexConfig { try? Data(codexConfig.utf8).write(to: config) }
        #if MISSIONS
        return AgentHooks(guard: hooks.guardFiles, hookBinary: binary, openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                          antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                          notchHook: root.appendingPathComponent("no-notch/coral-hook"), agentTools: on,
                          missionsGuide: missions, codexConfig: config)
        #else
        return AgentHooks(guard: hooks.guardFiles, hookBinary: binary, openCodeSupport: root.appendingPathComponent("support", isDirectory: true),
                          antigravityHooks: root.appendingPathComponent("gemini/config/hooks.json"),
                          notchHook: root.appendingPathComponent("no-notch/coral-hook"), agentTools: on)
        #endif
    }

    #if MISSIONS
    /// MS2.3: Codex gets the lead's guide as developer instructions while Missions is on, on one launcher line, and never
    /// in place of the person's own.
    func testCodexGetsTheLeadsGuideOnlyWhenMissionsIsOnAndTheConfigHasNone() throws {
        let trust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h") }
        let codex = URL(fileURLWithPath: "/bin/sh")
        let guide = "developer_instructions=" + GuardQuote.toml(FaceMission.leadGuide)
        let on = tools(true, missions: true, codexConfig: "model = \"x\"\n[profiles.p]\nmodel = \"y\"\n")
        try on.setOn(true)
        XCTAssertEqual(Array(on.codexToolArguments.suffix(2)), ["-c", guide])
        let lines = try XCTUnwrap(on.launchFile(.codex, codex: (codex, trust))).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.last, guide, "the guide is one line")
        XCTAssertFalse(tools(true, missions: false).codexToolArguments.contains(guide))
        XCTAssertFalse(tools(false, missions: true).codexToolArguments.contains(guide), "no tools, no guide")
        let plain = tools(true, missions: false, codexConfig: "model = \"x\"\n")
        try plain.setOn(true)
        XCTAssertFalse(plain.codexToolArguments.joined().contains("developer_instructions"), "the person's own are never replaced")
        let theirs = tools(true, missions: true, codexConfig: "# mine\n  developer_instructions   = '''\nBe brief\n'''\n")
        try theirs.setOn(true)
        XCTAssertFalse(theirs.codexToolArguments.contains(guide))
        for text in ["developer_instructions=\"x\"", "\"developer_instructions\" = \"x\"", "[profiles.p]\ndeveloper_instructions = \"x\"",
                     "model_instructions_file = \"/i.md\"", "profiles.p.developer_instructions = \"x\""] {
            XCTAssertTrue(AgentHooks.setsDeveloperInstructions(text), text)
        }
        for text in ["developer_instructions_extra = 1", "# developer_instructions = 1", "model = \"developer_instructions\"", ""] {
            XCTAssertFalse(AgentHooks.setsDeveloperInstructions(text), text)
        }
    }
    #endif

    private let face = "/Applications/Coral Terminal.app/Contents/Helpers/coral-terminal"

    /// Claude Code gets Coral's MCP server from a file of its own, beside the person's servers, while the hooks are on:
    /// all its tools with "Agents can start agents" on, the preview's only (T5.21) with it off. The typed words' `@?`
    /// lines still come first and still swap the `--settings` value.
    func testClaudesLaunchLinesNameTheMCPServerWhileTheHooksAreOn() throws {
        let off = tools(false)
        try off.setOn(true)
        try off.writeLaunchFiles(codex: nil)
        let claude = try XCTUnwrap(off.launchURL(.claudeCode))
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8),
                       "--mcp-config\n\(off.mcpConfigURL.path)\n--settings\n\(off.claudeSettingsURL.path)\n")
        let previewOnly = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: off.mcpConfigURL)) as? [String: Any])
        XCTAssertEqual(((previewOnly["mcpServers"] as? [String: Any])?["coral-terminal"] as? [String: Any])?["args"] as? [String],
                       ["mcp", "--preview-only"])

        let on = tools(true)
        XCTAssertEqual(on.faceBinary.path, face)
        try on.writeLaunchFiles(codex: nil)
        let config = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: on.mcpConfigURL)) as? [String: Any])
        let server = try XCTUnwrap((config["mcpServers"] as? [String: Any])?["coral-terminal"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, face)
        XCTAssertEqual(server["args"] as? [String], ["mcp"])
        XCTAssertEqual(Set((config["mcpServers"] as? [String: Any] ?? [:]).keys), ["coral-terminal"])
        let mode = try FileManager.default.attributesOfItem(atPath: on.mcpConfigURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let plain = "--mcp-config\n\(on.mcpConfigURL.path)\n--settings\n\(on.claudeSettingsURL.path)\n"
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), plain)
        XCTAssertFalse(plain.contains("--strict-mcp-config"))
        // The typed words: an `@?` line on top, the tools after it.
        let words = URL(fileURLWithPath: "/w/claude-words-1-2-3-4.json")
        XCTAssertEqual(on.claudeLaunchLines(typed: [("1 2 3 4", words)]), "@? 1 2 3 4 \(words.path)\n" + plain)

        // Off again: the server stays, with the preview's tools only.
        try off.writeLaunchFiles(codex: nil)
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8),
                       "--mcp-config\n\(off.mcpConfigURL.path)\n--settings\n\(off.claudeSettingsURL.path)\n")
        XCTAssertTrue(off.hasMCPConfig)
        XCTAssertFalse(on.hasMCPConfig, "the file now says preview only")
        // A config file that isn't Coral's own is never named.
        try "{}".write(to: on.mcpConfigURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(on.claudeToolArguments, [])
        // Hooks off: nothing, whatever the setting.
        try on.setOn(false)
        XCTAssertFalse(on.registersTools)
    }

    func testCodexsLaunchLinesAddTheMCPServerAsTOMLOverrides() throws {
        let trust = (0..<AgentHooks.codexHandlerCount).map { CodexHookTrust.Entry(key: "k\($0)", hash: "h") }
        let codex = URL(fileURLWithPath: "/bin/sh")
        let on = tools(true)
        try on.setOn(true)
        let lines = try XCTUnwrap(on.launchFile(.codex, codex: (codex, trust))).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "@ " + (AgentHooks.stamp(codex) ?? ""))
        XCTAssertEqual(Array(lines.suffix(4)), ["-c", "mcp_servers.coral-terminal.command=\"\(face)\"",
                                                "-c", #"mcp_servers.coral-terminal.args=["mcp"]"#])
        let off = try XCTUnwrap(tools(false).launchFile(.codex, codex: (codex, trust)))
        XCTAssertTrue(off.contains(#"mcp_servers.coral-terminal.args=["mcp","--preview-only"]"#), off)
        // No other agent gets it.
        for kind in [AgentKind.copilot, .openCode] { XCTAssertFalse(on.launchFile(kind)?.contains("coral-terminal\"") == true) }
    }

    /// An agent Coral starts gets the tools too: Claude's right before `--settings` (its `--mcp-config` takes every
    /// word up to the next flag), Codex's after its hooks.
    func testAStartTakesTheToolsWhenGiven() throws {
        let on = tools(true)
        try on.setOn(true)
        try on.writeMCPConfig()
        let rules = PermissionRules()
        let claude = AgentHooks.Launch(hooks: on, codexArguments: nil, toolArguments: on.claudeToolArguments)
        let made = PermissionLaunch.make(kind: .claudeCode, agentID: "A1", rules: rules, guard: on.guardFiles, servers: [],
                                         codexTrust: nil)
        let args = made.adding(claude, kind: .claudeCode).arguments
        let at = try XCTUnwrap(args.firstIndex(of: "--mcp-config"))
        XCTAssertEqual(args[at + 1], on.mcpConfigURL.path)
        XCTAssertEqual(args[at + 2], "--settings")
        let codex = AgentHooks.Launch(hooks: on, codexArguments: ["-c", "hooks.Stop=[]"], toolArguments: on.codexToolArguments)
        let codexMade = PermissionLaunch.make(kind: .codex, agentID: "A1", rules: rules, guard: on.guardFiles, servers: [],
                                              codexTrust: .init(key: "k", hash: "h"))
        XCTAssertEqual(Array(codexMade.adding(codex, kind: .codex).arguments.prefix(6)), ["-c", "hooks.Stop=[]"] + on.codexToolArguments)
    }

    /// pi gets the tools as a third `-e` extension while the hooks are on (the preview's only with the setting off), on
    /// its launcher line and on a start Coral makes; the extension names this app's face and tells the model about them.
    func testPiGetsTheToolsExtensionWhileTheHooksAreOn() throws {
        let off = tools(false)
        try off.setOn(true)
        XCTAssertEqual(off.piToolArguments, ["-e", off.piToolsURL.path])
        XCTAssertTrue(off.piTools().contains(#"args: ["mcp", "--preview-only"]"#))
        XCTAssertTrue(off.piTools().contains("const GUIDE = " + GuardQuote.json(FaceDraft.guide + "\n\n" + FacePreview.guide)))
        let on = tools(true)
        try on.setOn(true)
        XCTAssertEqual(on.piToolArguments, ["-e", on.piToolsURL.path])
        XCTAssertEqual(on.launchFile(.pi), "-e\n\(on.guardFiles.piGuardURL.path)\n-e\n\(on.piExtensionURL.path)\n-e\n\(on.piToolsURL.path)\n")
        let source = on.piTools()
        XCTAssertTrue(source.contains("const FACE = " + GuardQuote.json(face)))
        XCTAssertTrue(source.contains(#"registerMcpServer("coral-terminal", { command: FACE, args: ["mcp"], exposure: "direct""#))
        XCTAssertTrue(source.contains("const GUIDE = " + GuardQuote.json(FaceMCP.agentInstructions + "\n\n" + FaceDraft.guide + "\n\n" + FacePreview.guide)))
        XCTAssertFalse(source.contains("__CORAL_"))
        #if MISSIONS
        XCTAssertFalse(source.contains("Missions:"), "the lead's guide only while Missions is on")
        XCTAssertTrue(tools(true, missions: true).piTools().contains(GuardQuote.json(FaceMCP.agentInstructions + "\n\n" + FaceDraft.guide + "\n\n" + FacePreview.guide + "\n\n" + FaceMission.leadGuide)))
        #endif
        // A start Coral makes: card and tools before the person's arguments, once.
        let made = PermissionLaunch.make(kind: .pi, agentID: "A1", rules: PermissionRules(), guard: on.guardFiles, servers: [],
                                         codexTrust: nil)
        let launch = AgentHooks.Launch(hooks: on, codexArguments: nil, toolArguments: on.piToolArguments)
        let added = made.adding(launch, kind: .pi)
        XCTAssertEqual(added.arguments, ["-e", on.piExtensionURL.path, "-e", on.piToolsURL.path, "-e", on.guardFiles.piGuardURL.path])
        XCTAssertEqual(added.adding(launch, kind: .pi).arguments, added.arguments, "added once")
        let plain = made.adding(AgentHooks.Launch(hooks: off, codexArguments: nil), kind: .pi)
        XCTAssertFalse(plain.arguments.contains(on.piToolsURL.path), "no tool arguments given, none added")
    }

    /// The launcher with the tools' lines: the person's prompt comes after `--settings`, never right after
    /// `--mcp-config`; the words file still takes the `--settings` value.
    func testTheLauncherPutsTheToolsBeforeTheSettings() throws {
        let real = root.appendingPathComponent("real bin", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("launch"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("hooks-on").path, contents: nil)
        let claude = real.appendingPathComponent("claude")
        try "#!/bin/sh\nfor a; do printf '[%s]' \"$a\"; done; printf '\\n'\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let words = folder.appendingPathComponent("words.json")
        try "{}".write(to: words, atomically: true, encoding: .utf8)
        let stamp = try XCTUnwrap(SpinnerProbe.identity(claude.path)?.stamp)
        let env = ["HOME": home.path, "CORAL_TERMINAL_HOOKS": folder.path,
                   "PATH": integration.appendingPathComponent("bin").path + ":" + real.path + ":/usr/bin:/bin"]
        let file = folder.appendingPathComponent("launch/claude")
        let config = folder.appendingPathComponent("launch/coral mcp.json")
        try "{}".write(to: config, atomically: true, encoding: .utf8)
        try "--mcp-config\n\(config.path)\n--settings\n/a b/s.json\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["fix it"], env: env), "[--mcp-config][\(config.path)][--settings][/a b/s.json][fix it]\nexit=0")
        try "@? \(stamp) \(words.path)\n--mcp-config\n\(config.path)\n--settings\n/a b/s.json\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["fix it"], env: env),
                       "[--mcp-config][\(config.path)][--settings][\(words.path)][fix it]\nexit=0")
        // The setting went off between the lines and the start: the file is gone, and Claude still starts, with no tools.
        try FileManager.default.removeItem(at: config)
        XCTAssertEqual(try launch("claude", ["fix it"], env: env), "[--settings][\(words.path)][fix it]\nexit=0")
        // A link in its place isn't Coral's own file.
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: words)
        XCTAssertEqual(try launch("claude", ["fix it"], env: env), "[--settings][\(words.path)][fix it]\nexit=0")
    }

    /// SW (review round 1, A): the typed `claude`'s words file goes only to the one binary it was tried on, in the hooks
    /// file's place; any other binary, or a words file that is a link, gets the plain hooks file.
    func testTheLauncherHandsTheWordsFileOnlyToTheBinaryItWasTriedOn() throws {
        let real = root.appendingPathComponent("real bin", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("launch"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("hooks-on").path, contents: nil)
        let claude = real.appendingPathComponent("claude")
        try "#!/bin/sh\nfor a; do printf '[%s]' \"$a\"; done; printf '\\n'\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let words = folder.appendingPathComponent("claude words.json")
        try "{}".write(to: words, atomically: true, encoding: .utf8)
        // "<inode> <ctime> <size> <mtime>", as the launcher reads it with stat -L.
        let stamp = try XCTUnwrap(SpinnerProbe.identity(claude.path)?.stamp)
        let launchFile = folder.appendingPathComponent("launch/claude")
        try "@? \(stamp) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        let env = ["HOME": home.path, "CORAL_TERMINAL_HOOKS": folder.path,
                   "PATH": integration.appendingPathComponent("bin").path + ":" + real.path + ":/usr/bin:/bin"]
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][\(words.path)][x]\nexit=0")
        // Another binary (a new build of Claude): the plain hooks file.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: claude.path)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0")
        // The same binary, but the words file is a link: the plain hooks file.
        let restamped = try XCTUnwrap(SpinnerProbe.identity(claude.path)?.stamp)
        try FileManager.default.removeItem(at: words)
        try FileManager.default.createSymbolicLink(at: words, withDestinationURL: root.appendingPathComponent("x.json"))
        try "@? \(restamped) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0")
        // A real words file again, but a line that doesn't read (the old two-field form, a word for a number, a field
        // short): the plain hooks file.
        try FileManager.default.removeItem(at: words)
        try "{}".write(to: words, atomically: true, encoding: .utf8)
        let fresh = try XCTUnwrap(SpinnerProbe.identity(claude.path)?.stamp)
        try "@? \(fresh) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][\(words.path)][x]\nexit=0")
        let parts = fresh.split(separator: " ")
        for bad in ["\(parts[2]) \(parts[3])", "\(parts[0]) x \(parts[2]) \(parts[3])", "\(parts[0]) \(parts[1]) \(parts[2])"] {
            try "@? \(bad) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
            XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0", bad)
        }
        // The same size and time but another file in its place (new inode or change time): the plain hooks file.
        let date = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: claude.path)[.modificationDate] as? Date)
        try "@? \(fresh) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        let body = try Data(contentsOf: claude)
        try FileManager.default.removeItem(at: claude)
        try body.write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755, .modificationDate: date], ofItemAtPath: claude.path)
        XCTAssertNotEqual(SpinnerProbe.identity(claude.path)?.stamp, fresh)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0")
        // Two Claude binaries on one Mac (the user's, 2026-12-03): a line each; the one whose stamp is this binary's
        // gets its own file, wherever it is in the top lines.
        let now = try XCTUnwrap(SpinnerProbe.identity(claude.path)?.stamp)
        let otherWords = folder.appendingPathComponent("other.json")
        try "{}".write(to: otherWords, atomically: true, encoding: .utf8)
        try "@? 1 2 3 4 \(otherWords.path)\n@? \(now) \(words.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][\(words.path)][x]\nexit=0")
        try "@? \(now) \(words.path)\n@? 1 2 3 4 \(otherWords.path)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][\(words.path)][x]\nexit=0")
        // A line short of a field, or a file named relative to where Claude starts: never used.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("4"), withIntermediateDirectories: true)
        for line in ["@? \(now)", "@? \(now) claude words.json"] {
            try "\(line)\n--settings\n/a b/s.json\n".write(to: launchFile, atomically: true, encoding: .utf8)
            XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0", line)
        }
        // A line of that form below the top is never an argument, and never used.
        try "--settings\n/a b/s.json\n@? \(now) \(words.path)\n".write(to: launchFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try launch("claude", ["x"], env: env), "[--settings][/a b/s.json][x]\nexit=0")
    }
}
