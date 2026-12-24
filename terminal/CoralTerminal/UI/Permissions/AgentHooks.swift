import CoralKit
import CoralParts
import Darwin
import Foundation
import os
import TerminalKit

/// T3.5: Coral Terminal's own hooks for the agents that run in it, so a Mac without Coral Island still gets agent
/// states and ask cards. No agent's config file is written (the user's pick, Figma "Hook consent · T3.5", A): each
/// start carries them, the way the guard's hook rides along (`AgentGuard`). Every file here holds the guard's hook
/// too, so one set serves both, and the guard stays a no-op where no agent id is set (a typed agent). Agents Coral
/// starts get them through `PermissionLaunch.adding`; agents typed in a Terminal tab through the shell integration's
/// launchers (`ShellIntegration/agent-launch.sh`), which read `launch/<agent>`. Everything lives in the guard's
/// folder, owner-only, written only by the app.
///
/// On only once the person said yes: `hooks-on` in the folder, which the launchers and the shell integration read
/// too. An agent whose Coral Island hooks are installed gets none of these (`coralIslandHooks`): Coral Island's reach
/// Coral Terminal too, and both would fire for every event.
struct AgentHooks: Sendable {
    let guardFiles: AgentGuard
    /// The coral-hook inside this app, named in every command. A command checks it is still there first, so a moved
    /// or deleted app only makes the hooks quiet (`command`).
    let hookBinary: URL
    /// The folder OpenCode's plugin keeps its transcripts in (`OpenCodeCoralPlugin`'s `SUPPORT`).
    let openCodeSupport: URL
    /// Antigravity's global hooks file (`addAntigravity`); tests pass their own.
    let antigravityHooksURL: URL
    /// Coral for the notch's coral-hook, which reaches this app too (`removeAntigravity`); tests pass their own.
    let notchHook: URL
    /// AS1: whether Claude Code and Codex get Coral's agent tools as an MCP server (`coral-terminal mcp`); nil follows
    /// Settings › Agents › Agents can start agents (`agentTools`). Tests pass their own.
    let agentToolsSetting: Bool?
    /// MS2.3: whether Codex gets the lead's guide (`codexToolArguments`); nil follows Settings › Missions.
    /// Tests pass their own.
    let missionsGuide: Bool?
    /// Codex's own config, checked for the person's developer instructions; tests pass their own.
    let codexConfigURL: URL
    #if CORAL_MEMORY
    /// Standalone `coral-memory` helper binary (`Contents/Helpers/coral-memory` or `<appSupportFolder>/bin/coral-memory`).
    let memoryBinary: URL
    /// Active Memory folder (`~/Library/Application Support/Coral/Memory` or `Coral Terminal Dev/<tag>/Memory`).
    let memoryRoot: URL
    /// Explicit Memory state override for unit tests; nil reads `Self.memoryState`.
    let memoryStateSetting: MemoryExtension.State?
    /// Explicit binary-presence override for unit tests; nil checks `AgentAsk.runnable(memoryBinary.path)`.
    let memoryBinaryPresent: Bool?
    /// Antigravity's MCP config file (`~/.gemini/config/mcp_config.json`); tests default next to `antigravityHooksURL`.
    let antigravityMCPURL: URL
    #endif

    static var defaultAntigravityHooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/config/hooks.json", directoryHint: .notDirectory)
    }

    init(guard guardFiles: AgentGuard = .default,
         hookBinary: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/coral-hook", directoryHint: .notDirectory),
         openCodeSupport: URL = AgentGuard.appSupportFolder,
         antigravityHooks: URL = AgentHooks.defaultAntigravityHooksURL,
         notchHook: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Coral/bin/coral-hook", directoryHint: .notDirectory),
         agentTools: Bool? = nil,
         missionsGuide: Bool? = nil,
         codexConfig: URL = AgentHooks.codexHome.appending(path: "config.toml", directoryHint: .notDirectory),
         memoryBinary: URL? = nil,
         memoryRoot: URL? = nil,
         memoryBinaryPresent: Bool? = nil,
         antigravityMCP: URL? = nil) {
        agentToolsSetting = agentTools
        self.missionsGuide = missionsGuide
        codexConfigURL = codexConfig
        self.guardFiles = guardFiles
        self.hookBinary = hookBinary
        self.openCodeSupport = openCodeSupport
        antigravityHooksURL = antigravityHooks
        self.notchHook = notchHook
        #if CORAL_MEMORY
        self.memoryBinary = memoryBinary
            ?? MemoryExtension.locateBinary()
            ?? hookBinary.deletingLastPathComponent().appending(path: "coral-memory", directoryHint: .notDirectory)
        self.memoryRoot = memoryRoot ?? MemoryExtension.defaultRootURL()
        self.memoryStateSetting = nil
        self.memoryBinaryPresent = memoryBinaryPresent
        self.antigravityMCPURL = antigravityMCP
            ?? antigravityHooks.deletingLastPathComponent().appending(path: "mcp_config.json", directoryHint: .notDirectory)
        #endif
    }

    #if CORAL_MEMORY
    init(guard guardFiles: AgentGuard = .default,
         hookBinary: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/coral-hook", directoryHint: .notDirectory),
         openCodeSupport: URL = AgentGuard.appSupportFolder,
         antigravityHooks: URL = AgentHooks.defaultAntigravityHooksURL,
         notchHook: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Coral/bin/coral-hook", directoryHint: .notDirectory),
         agentTools: Bool? = nil,
         missionsGuide: Bool? = nil,
         codexConfig: URL = AgentHooks.codexHome.appending(path: "config.toml", directoryHint: .notDirectory),
         memoryBinary: URL? = nil,
         memoryRoot: URL? = nil,
         memoryState: MemoryExtension.State?,
         memoryBinaryPresent: Bool? = nil,
         antigravityMCP: URL? = nil) {
        agentToolsSetting = agentTools
        self.missionsGuide = missionsGuide
        codexConfigURL = codexConfig
        self.guardFiles = guardFiles
        self.hookBinary = hookBinary
        self.openCodeSupport = openCodeSupport
        antigravityHooksURL = antigravityHooks
        self.notchHook = notchHook
        self.memoryBinary = memoryBinary
            ?? MemoryExtension.locateBinary()
            ?? hookBinary.deletingLastPathComponent().appending(path: "coral-memory", directoryHint: .notDirectory)
        self.memoryRoot = memoryRoot ?? MemoryExtension.defaultRootURL()
        self.memoryStateSetting = memoryState
        self.memoryBinaryPresent = memoryBinaryPresent
        self.antigravityMCPURL = antigravityMCP
            ?? antigravityHooks.deletingLastPathComponent().appending(path: "mcp_config.json", directoryHint: .notDirectory)
    }
    #endif

    static var `default`: AgentHooks { AgentHooks() }

    /// Codex's folder: `CODEX_HOME` when Coral was started with one, else ~/.codex.
    static var codexHome: URL {
        if let home = ProcessInfo.processInfo.environment["CODEX_HOME"], home.hasPrefix("/") {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
    }

    /// Agents that get them, by the name the launchers use.
    static let kinds: [AgentKind] = [.claudeCode, .codex, .copilot, .openCode, .antigravity, .pi]

    var folder: URL { guardFiles.folder.appending(path: "hooks", directoryHint: .isDirectory) }
    /// There while the person has them on. The launchers and the shell integration check it.
    var onURL: URL { guardFiles.folder.appending(path: "hooks-on", directoryHint: .notDirectory) }
    var launchFolder: URL { guardFiles.folder.appending(path: "launch", directoryHint: .isDirectory) }
    /// Passed to Claude Code with `--settings`, in place of the guard's own.
    var claudeSettingsURL: URL { folder.appending(path: "claude-settings.json", directoryHint: .notDirectory) }
    /// Passed to Claude Code when Coral Island's global `coral-hook` already runs: keeps the guard, step brief and
    /// Memory hooks without duplicating `coral-hook`.
    var claudeIslandSettingsURL: URL { folder.appending(path: "claude-island-settings.json", directoryHint: .notDirectory) }
    /// Passed to Copilot with `--plugin-dir`, in place of the guard's own.
    var copilotFolder: URL { folder.appending(path: "copilot", directoryHint: .isDirectory) }
    /// Passed to Copilot when Coral Island's global `coral-hook` already runs.
    var copilotIslandFolder: URL { folder.appending(path: "copilot-island", directoryHint: .isDirectory) }
    /// Listed in OpenCode's `plugin` array next to the guard's.
    var openCodeFolder: URL { folder.appending(path: "opencode", directoryHint: .isDirectory) }
    /// Holds pi's Coral extension (`piExtension`), passed to pi with `-e` beside the guard's.
    var piFolder: URL { folder.appending(path: "pi", directoryHint: .isDirectory) }
    var piExtensionURL: URL { piFolder.appending(path: "coral.js", directoryHint: .notDirectory) }
    /// pi's agent tools (`piTools`), passed with `-e` only while the agents get them (`piToolArguments`).
    var piToolsURL: URL { piFolder.appending(path: "tools.js", directoryHint: .notDirectory) }
    #if CORAL_MEMORY
    var openCodeMemoryFolder: URL { folder.appending(path: "opencode-memory", directoryHint: .isDirectory) }
    var openCodeMemoryIslandFolder: URL { folder.appending(path: "opencode-memory-island", directoryHint: .isDirectory) }
    var piMemoryURL: URL { piFolder.appending(path: "memory.js", directoryHint: .notDirectory) }
    var copilotMemoryMCPConfigURL: URL { launchFolder.appending(path: "coral-memory-copilot-mcp.json", directoryHint: .notDirectory) }
    #endif

    // MARK: Agent tools (AS1)

    /// The bundled agent face, beside coral-hook: `coral-terminal mcp` is the MCP server.
    var faceBinary: URL { hookBinary.deletingLastPathComponent().appending(path: "coral-terminal", directoryHint: .notDirectory) }
    /// Claude Code's `--mcp-config` file, naming only Coral's server; the person's own servers stay (never
    /// `--strict-mcp-config`).
    var mcpConfigURL: URL { launchFolder.appending(path: "coral-mcp.json", directoryHint: .notDirectory) }

    /// The setting, as the app last told it (`setAgentTools`). Read from any thread.
    private static let agentToolsState = OSAllocatedUnfairLock(initialState: false)
    static var agentTools: Bool { agentToolsState.withLock { $0 } }

    /// Settings › Agents › Agents can start agents changed (or was read at launch): the launcher files follow.
    @MainActor
    static func setAgentTools(_ on: Bool, refresh: Bool = true) {
        let changed = agentToolsState.withLock { state in
            defer { state = on }
            return state != on
        }
        if changed, refresh { Task { await refreshForThisMac() } }
    }

    /// Whether the agents get Coral's server: the hooks are on (the launchers read nothing otherwise) and the face's
    /// path can stand in a flag and a TOML string. Its preview tools (T5.21) ask their own yes per project.
    var registersTools: Bool {
        isOn && Self.isSafe(faceBinary.path)
    }

    /// Settings › Agents › Agents can start agents: with it off, the server offers only the preview's tools.
    var agentToolsOn: Bool { agentToolsSetting ?? Self.agentTools }

    /// The server's arguments.
    var mcpArguments: [String] { agentToolsOn ? ["mcp"] : ["mcp", "--preview-only"] }

    /// Claude Code's MCP config: Coral's server (when `faceBinary` is safe) plus `coral-memory` when Memory injects into Claude.
    func mcpConfig() -> Data {
        var servers: [String: Any] = [:]
        if Self.isSafe(faceBinary.path) {
            servers["coral-terminal"] = ["command": faceBinary.path, "args": mcpArguments]
        }
        #if CORAL_MEMORY
        if hasMemoryBinary, activeMemoryState.injects(into: .claudeCode) {
            servers["coral-memory"] = [
                "command": memoryBinary.path,
                "args": ["mcp", "--agent", "claudeCode", "--root", memoryRoot.path],
            ]
        }
        #endif
        let object: [String: Any] = ["mcpServers": servers]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
    }

    var writesClaudeMCPConfig: Bool {
        #if CORAL_MEMORY
        return registersTools || registersMemoryMCP(.claudeCode)
        #else
        return registersTools
        #endif
    }

    /// The MCP config file is there, Coral's own, and as `mcpConfig` makes it: only then does Claude's launcher name it
    /// (a missing `--mcp-config` file stops Claude from starting).
    var hasMCPConfig: Bool {
        (try? SecureFiles.checkFile(mcpConfigURL)) == true && SecureFiles.matches(mcpConfigURL, mcpConfig())
    }

    /// Writes the MCP config file, owner-only in the checked launch folder, when it differs.
    func writeMCPConfig() throws {
        try SecureFiles.checkFolderIfPresent(guardFiles.folder)
        try SecureFiles.checkFolderIfPresent(launchFolder)
        try SecureFiles.ensureFolder(guardFiles.folder, createParents: true)
        try SecureFiles.ensureFolder(launchFolder, createParents: false)
        _ = try SecureFiles.checkFile(mcpConfigURL)
        if !SecureFiles.matches(mcpConfigURL, mcpConfig()) { try SecureFiles.writeAtomically(mcpConfig(), to: mcpConfigURL) }
    }

    /// Claude Code's two arguments for the tools, or none.
    var claudeToolArguments: [String] {
        writesClaudeMCPConfig && hasMCPConfig ? ["--mcp-config", mcpConfigURL.path] : []
    }

    /// Codex's `-c` values for the tools (TOML), or none.
    var codexToolArguments: [String] {
        var arguments: [String] = []
        if registersTools {
            arguments += ["-c", "mcp_servers.coral-terminal.command=\(GuardQuote.toml(faceBinary.path))",
                          "-c", "mcp_servers.coral-terminal.args=[" + mcpArguments.map(GuardQuote.toml).joined(separator: ",") + "]"]
        }
        #if CORAL_MEMORY
        if registersMemoryMCP(.codex) {
            let memArgs = ["mcp", "--agent", "codex", "--root", memoryRoot.path]
            arguments += ["-c", "mcp_servers.coral-memory.command=\(GuardQuote.toml(memoryBinary.path))",
                          "-c", "mcp_servers.coral-memory.args=[" + memArgs.map(GuardQuote.toml).joined(separator: ",") + "]"]
        }
        #endif
        #if MISSIONS
        // MS2.3: Codex doesn't show its model an MCP server's instructions (the lead eval, 2026-12-14), so the lead's
        // guide goes in as developer instructions, the way Claude Code reads it from the server. Never in place of the
        // person's own: a `-c` value replaces theirs, so a config that sets them keeps them, and Codex leads with the
        // tool descriptions alone.
        if registersTools, agentToolsOn, missionsGuide ?? Self.missions, !Self.setsDeveloperInstructions(codexConfigText) {
            #if CORAL_MEMORY
            let guide = FaceMission.leadGuide(memoryRecall: registersMemoryMCP(.codex))
            #else
            let guide = FaceMission.leadGuide
            #endif
            arguments += ["-c", "developer_instructions=\(GuardQuote.toml(guide))"]
        }
        #endif
        return arguments
    }

    /// pi's `-e` for the tools, or none. pi reads MCP servers only from its own folder (`~/.pi/agent/mcp.json`) and a
    /// trusted project's, which Coral never writes: the extension registers Coral's server for that one start instead.
    var piToolArguments: [String] {
        registersTools ? ["-e", piToolsURL.path] : []
    }

    /// pi's `-e` flags for tools plus Memory when Memory attaches to pi.
    var piAllToolArguments: [String] {
        #if CORAL_MEMORY
        return piToolArguments + (isOn && attachesMemory(to: .pi) ? ["-e", piMemoryURL.path] : [])
        #else
        return piToolArguments
        #endif
    }

    /// What pi's model reads about the tools, after pi's own system prompt: the server's instructions, which pi shows
    /// no model (pi 1.10's docs/mcp.md), and the lead's guide while Missions is on, as Codex gets it.
    var piToolsGuide: String {
        guard agentToolsOn else { return FaceDraft.guide + "\n\n" + FacePreview.guide }
        var guide = FaceMCP.agentInstructions + "\n\n" + FaceDraft.guide + "\n\n" + FacePreview.guide
        #if MISSIONS
        if missionsGuide ?? Self.missions {
            #if CORAL_MEMORY
            let recall = registersMemoryMCP(.pi)
            guide += "\n\n" + FaceMission.leadGuide(memoryRecall: recall)
            #else
            guide += "\n\n" + FaceMission.leadGuide
            #endif
        }
        #endif
        return guide
    }

    /// pi's tools extension (`piToolsTemplate`) with this app's agent face and the guide in it.
    func piTools() -> String {
        Self.piToolsTemplate
            .replacingOccurrences(of: Self.piFacePlaceholder, with: GuardQuote.json(faceBinary.path))
            .replacingOccurrences(of: Self.piGuidePlaceholder, with: GuardQuote.json(piToolsGuide))
            .replacingOccurrences(of: Self.piArgsPlaceholder, with: "[" + mcpArguments.map(GuardQuote.json).joined(separator: ", ") + "]")
    }

    /// Stand for the face's path and the guide in `piToolsTemplate`, each put in as a JSON string literal.
    static let piFacePlaceholder = "\"__CORAL_FACE__\""
    static let piGuidePlaceholder = "\"__CORAL_GUIDE__\""
    /// The server's arguments in `piToolsTemplate`, put in as a JSON array.
    static let piArgsPlaceholder = "[\"__CORAL_ARGS__\"]"

    /// Coral's agent tools for pi (pi 1.10's `pi.registerMcpServer`): `coral-terminal mcp` as a server of this start
    /// only, its tools declared to the model (`direct`: pi's default hides an MCP server's tools behind its codemode),
    /// named `mcp__coral_terminal__<tool>`. A server the person named coral-terminal in pi's own mcp.json wins (pi's
    /// rule). The face, pi's own child, proves its tab as Claude's and Codex's do (`FaceCaller`).
    static let piToolsTemplate = #"""
// Coral Terminal for pi: Coral's agent tools (start, message, wait for and read other agents in their own tabs).
// Loaded by Coral with `pi -e` (with Settings › Agents › Agents can start agents off, only the preview's tools). Never in pi's own folder.
const FACE = "__CORAL_FACE__"
const GUIDE = "__CORAL_GUIDE__"

export default function (pi) {
  try {
    pi.registerMcpServer("coral-terminal", { command: FACE, args: ["__CORAL_ARGS__"], exposure: "direct",
      description: "Coral Terminal: start other coding agents in their own tabs, message them, wait for and read them" })
  } catch {
    return
  }
  // A section of pi's system prompt of its own (never a forced prompt, which would drop the sections pi's own
  // extensions add), only while pi can connect the server: `pi --no-extensions` drops pi's MCP extension, whose
  // `tool_search` is the sign it's there (the server's own tools come only after this, as the run starts).
  pi.on("before_agent_start", (event) => {
    const sections = event.systemPromptOptions?.sections
    let names = []
    try { names = (pi.getAllTools?.() ?? []).map((t) => String(t?.name ?? "")) } catch {}
    if (sections && names.some((n) => n === "tool_search" || n.startsWith("mcp__coral_terminal__"))) sections["coral-terminal"] = GUIDE
  })
}

"""#

    #if MISSIONS
    /// Settings › Missions, as the app last told it (`setMissions`). Read from any thread.
    private static let missionsState = OSAllocatedUnfairLock(initialState: false)
    static var missions: Bool { missionsState.withLock { $0 } }

    /// The Missions switch changed (or was read at launch): Codex's launcher file follows.
    @MainActor
    static func setMissions(_ on: Bool, refresh: Bool = true) {
        let changed = missionsState.withLock { state in
            defer { state = on }
            return state != on
        }
        if changed, refresh { Task { await refreshForThisMac() } }
    }

    /// The person's own Codex config, read when the launcher is written.
    var codexConfigText: String {
        (try? String(contentsOf: codexConfigURL, encoding: .utf8)) ?? ""
    }

    /// Whether a Codex config sets instructions of the person's own anywhere: `developer_instructions` or an
    /// instructions file, at its top or in any table (a profile's too, the MS2 review). A line scanner: the key, spaces,
    /// then `=`; a dotted key ending in one counts as well.
    static func setsDeveloperInstructions(_ toml: String) -> Bool {
        let keys = ["developer_instructions", "model_instructions_file", "experimental_instructions_file"]
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let last = key.split(separator: ".").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) } ?? ""
            if keys.contains(last) { return true }
        }
        return false
    }
    #endif

    func launchURL(_ kind: AgentKind) -> URL? {
        Self.launcherName(kind).map { launchFolder.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// Coexistence launcher file read by `agent-launch.sh` when Coral Island's global `coral-hook` is present.
    func islandLaunchURL(_ kind: AgentKind) -> URL? {
        switch kind {
        case .claudeCode, .codex, .copilot, .openCode:
            return Self.launcherName(kind).map { launchFolder.appending(path: "\($0).island", directoryHint: .notDirectory) }
        case .pi, .antigravity, .shell:
            return nil
        }
    }

    /// Extra OpenCode plugin folders added after the guard's plugin.
    func openCodeExtraPluginFolders(includeCoralHook: Bool = true) -> [URL] {
        var out: [URL] = includeCoralHook ? [openCodeFolder] : []
        #if CORAL_MEMORY
        if attachesMemory(to: .openCode) {
            out.append(includeCoralHook ? openCodeMemoryFolder : openCodeMemoryIslandFolder)
        }
        #endif
        return out
    }

    #if CORAL_MEMORY
    // MARK: Memory extension seam (MEM3)

    private static let memoryStateLock = OSAllocatedUnfairLock(initialState: MemoryExtension.State.off)
    static var memoryState: MemoryExtension.State { memoryStateLock.withLock { $0 } }

    /// Updates cached Memory state and optionally refreshes launcher/hook files on disk.
    @discardableResult
    @MainActor
    static func setMemoryState(_ state: MemoryExtension.State, refresh: Bool = true) -> Bool {
        let changed = memoryStateLock.withLock { current in
            defer { current = state }
            return current != state
        }
        if changed, refresh { Task { await refreshForThisMac() } }
        return changed
    }

    var activeMemoryState: MemoryExtension.State { memoryStateSetting ?? Self.memoryState }

    var hasMemoryBinary: Bool {
        guard Self.isSafe(memoryBinary.path), Self.isSafe(memoryRoot.path),
              !memoryBinary.path.contains("__CORAL_"), !memoryRoot.path.contains("__CORAL_") else { return false }
        if let memoryBinaryPresent { return memoryBinaryPresent }
        return AgentAsk.runnable(memoryBinary.path) != nil
    }

    func attachesMemory(to kind: AgentKind) -> Bool {
        hasMemoryBinary && activeMemoryState.attaches(to: kind)
    }

    func learnsMemory(from kind: AgentKind) -> Bool {
        hasMemoryBinary && activeMemoryState.learns(from: kind)
    }

    func registersMemoryMCP(_ kind: AgentKind) -> Bool {
        isOn && hasMemoryBinary && activeMemoryState.injects(into: kind)
    }

    func memoryHookCommand(agent: String, event: String? = nil) -> String {
        var args = " hook --agent \(agent)"
        if let event { args += " --event \(event)" }
        args += " --root \"\(memoryRoot.path)\""
        return Self.command(binary: memoryBinary, arguments: args)
    }

    /// Copilot CLI's `--additional-mcp-config @<file>` JSON (`"type": "local", "tools": ["*"]`).
    func copilotMemoryMCPConfig() -> Data {
        let object: [String: Any] = [
            "mcpServers": [
                "coral-memory": [
                    "type": "local",
                    "command": memoryBinary.path,
                    "args": ["mcp", "--agent", "copilot", "--root", memoryRoot.path],
                    "tools": ["*"],
                ] as [String: Any],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
    }

    var hasCopilotMemoryMCPConfig: Bool {
        (try? SecureFiles.checkFile(copilotMemoryMCPConfigURL)) == true
            && SecureFiles.matches(copilotMemoryMCPConfigURL, copilotMemoryMCPConfig())
    }

    func writeCopilotMemoryMCPConfig() throws {
        try SecureFiles.checkFolderIfPresent(guardFiles.folder)
        try SecureFiles.checkFolderIfPresent(launchFolder)
        try SecureFiles.ensureFolder(guardFiles.folder, createParents: true)
        try SecureFiles.ensureFolder(launchFolder, createParents: false)
        _ = try SecureFiles.checkFile(copilotMemoryMCPConfigURL)
        let data = copilotMemoryMCPConfig()
        if !SecureFiles.matches(copilotMemoryMCPConfigURL, data) {
            try SecureFiles.writeAtomically(data, to: copilotMemoryMCPConfigURL)
        }
    }

    var copilotToolArguments: [String] {
        registersMemoryMCP(.copilot) && hasCopilotMemoryMCPConfig
            ? ["--additional-mcp-config", "@" + copilotMemoryMCPConfigURL.path]
            : []
    }

    var openCodeMemoryMCPMap: [String: Any] {
        guard registersMemoryMCP(.openCode) else { return [:] }
        return [
            "coral-memory": [
                "type": "local",
                "command": [memoryBinary.path, "mcp", "--agent", "openCode", "--root", memoryRoot.path],
                "codemode": false,
            ] as [String: Any],
        ]
    }
    #endif

    /// The command each launcher in `ShellIntegration/bin` is named after.
    static func launcherName(_ kind: AgentKind) -> String? {
        switch kind {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .copilot: "copilot"
        case .openCode: "opencode"
        case .pi: "pi"
        // agy takes no hooks for one start: no launcher (`antigravityHooksURL`).
        case .antigravity, .shell: nil
        }
    }

    // MARK: On and off

    var isOn: Bool {
        (try? SecureFiles.checkFile(onURL)) == true
    }

    /// Turns them on (writing every file first) or off. Off removes only the switch: the files stay, unused. Antigravity
    /// is the exception: it reads hooks only from its own config, so on adds Coral's entry there (when agy is here) and
    /// off takes out the one this app wrote (`antigravityHooksURL`).
    func setOn(_ on: Bool) throws {
        try SecureFiles.checkFolderIfPresent(guardFiles.folder)
        guard try SecureFiles.checkFile(onURL) != on else { return }
        if on {
            try install()
            try SecureFiles.writeAtomically(Data(), to: onURL)
            try? addAntigravity()
            #if CORAL_MEMORY
            try? syncAntigravityMemory()
            #endif
        } else {
            try FileManager.default.removeItem(at: onURL)
            try? removeAntigravity()
            #if CORAL_MEMORY
            try? removeAntigravityMemory()
            #endif
        }
    }

    // MARK: Antigravity

    /// Antigravity's global hooks file (`antigravityHooksURL`). agy takes no hook for one start (no flag, and `--settings` takes none), so on a
    /// Mac without Coral for the notch this app writes Coral's one `"coral"` entry here, the same one Coral for the notch
    /// writes (`AntigravityHooks.entry`): the person's pick (2026-12-08), the one exception to "no agent config is
    /// written". Every other key in the file stays as it is.
    /// Adds Coral's entry, running this app's coral-hook, when agy is on this Mac (its `~/.gemini` folder is there)
    /// and no working Coral entry is there yet: one already there reaches this app too. A Coral entry whose coral-hook
    /// is gone (a moved or deleted app) is replaced; one the person changed is theirs. A file that isn't JSON is left
    /// alone.
    func addAntigravity(agyHere: Bool? = nil) throws {
        guard isAvailable else { return }
        let url = antigravityHooksURL.resolvingSymlinksInPath()
        let gemini = url.deletingLastPathComponent().deletingLastPathComponent()
        guard agyHere ?? FileManager.default.fileExists(atPath: gemini.path) else { return }
        let existing = FileManager.default.contents(atPath: url.path)
        let parsed = existing.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        if AntigravityHooks.hasEntry(parsed),
           !(AntigravityHooks.isAppEntry(parsed) && Self.hookPaths(AntigravityHooks.entryCommands(parsed)).allSatisfy {
               !FileManager.default.isExecutableFile(atPath: $0) }) { return }
        guard let data = AntigravityHooks.merged(existing, command: Self.command(binary: hookBinary, arguments: " --agent antigravity"))
        else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Takes out Coral's entry when this app wrote it (it runs this app's coral-hook); Coral for the notch's stays. With
    /// Coral for the notch here (its coral-hook reaches both apps, `notchHook`), the entry goes over to its hook
    /// instead, so the notch app keeps its Antigravity sessions.
    func removeAntigravity() throws {
        let url = antigravityHooksURL.resolvingSymlinksInPath()
        guard let existing = FileManager.default.contents(atPath: url.path),
              let parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
              AntigravityHooks.isAppEntry(parsed),
              AntigravityHooks.entryCommands(parsed).contains(where: { $0.contains("\"" + hookBinary.path + "\"") })
        else { return }
        if FileManager.default.isExecutableFile(atPath: notchHook.path), Self.isSafe(notchHook.path),
           let data = AntigravityHooks.merged(existing, command: Self.command(binary: notchHook, arguments: " --agent antigravity")) {
            try data.write(to: url, options: .atomic)
            return
        }
        guard let data = AntigravityHooks.removed(existing) else { return }
        if data.isEmpty {
            try FileManager.default.removeItem(at: url)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    #if CORAL_MEMORY
    private var allowsAntigravityGlobalFiles: Bool {
        if antigravityHooksURL.standardizedFileURL.path != Self.defaultAntigravityHooksURL.standardizedFileURL.path {
            return true
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        if AgentGuard.devTag != nil {
            return ProcessInfo.processInfo.environment["CORAL_DEV_ALLOW_GLOBAL_AGY"] == "1"
        }
        #if DEBUG
        return ProcessInfo.processInfo.environment["CORAL_DEV_ALLOW_GLOBAL_AGY"] == "1"
        #else
        return true
        #endif
    }

    private enum ConfigFileRead {
        case missing
        case data(Data)
        case refused
    }

    private static func readOwnedConfigFile(at url: URL) -> ConfigFileRead {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            return errno == ENOENT ? .missing : .refused
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_uid == getuid() || st.st_uid == 0),
              st.st_size >= 0,
              st.st_size <= 4 * 1024 * 1024 else {
            return .refused
        }
        let count = Int(st.st_size)
        guard count > 0 else { return .data(Data()) }
        var buf = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = buf.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress!.advanced(by: offset), count - offset)
            }
            if n > 0 {
                offset += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .refused
            }
        }
        return .data(Data(buf.prefix(offset)))
    }

    private static func writePrivateConfigFile(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        var dirStat = stat()
        guard lstat(dir.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              (dirStat.st_uid == getuid() || dirStat.st_uid == 0) else {
            throw AgentGuardError.unsafe(dir.path)
        }
        var targetStat = stat()
        if lstat(url.path, &targetStat) == 0 {
            guard (targetStat.st_mode & S_IFMT) == S_IFREG,
                  (targetStat.st_uid == getuid() || targetStat.st_uid == 0) else {
                throw AgentGuardError.unsafe(url.path)
            }
        }
        let tmp = dir.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentGuardError.unsafe(tmp.path) }
        var closed = false
        defer {
            if !closed { close(fd) }
            unlink(tmp.path)
        }
        _ = fchmod(fd, 0o600)
        try data.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw AgentGuardError.unsafe(tmp.path)
                }
            }
        }
        close(fd)
        closed = true
        guard Darwin.rename(tmp.path, url.path) == 0 else {
            throw AgentGuardError.unsafe(url.path)
        }
    }

    /// Synchronizes the `"coral-memory"` entry in Antigravity's `hooks.json` and `mcp_config.json`.
    /// Immediately removes both entries when Memory or Antigravity is turned off.
    func syncAntigravityMemory(agyHere: Bool? = nil) throws {
        guard allowsAntigravityGlobalFiles else { return }
        guard isOn, isAvailable, attachesMemory(to: .antigravity) else {
            try removeAntigravityMemory()
            return
        }
        let gemini = antigravityHooksURL.deletingLastPathComponent().deletingLastPathComponent()
        guard agyHere ?? FileManager.default.fileExists(atPath: gemini.path) else { return }
        var geminiStat = stat()
        if agyHere == nil {
            guard lstat(gemini.path, &geminiStat) == 0,
                  (geminiStat.st_mode & S_IFMT) == S_IFDIR,
                  (geminiStat.st_uid == getuid() || geminiStat.st_uid == 0) else { return }
        }
        let hooksURL = antigravityHooksURL

        // 1. hooks.json: top-level "coral-memory" key alongside "coral" and any user keys.
        let existingHooksData: Data?
        var hooksRoot: [String: Any] = [:]
        switch Self.readOwnedConfigFile(at: hooksURL) {
        case .refused:
            return
        case .missing:
            existingHooksData = nil
        case .data(let bytes):
            existingHooksData = bytes
            if !bytes.isEmpty {
                guard let parsed = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
                    return
                }
                hooksRoot = parsed
            }
        }
        let cmd = memoryHookCommand(agent: "antigravity")
        let handler: [[String: Any]] = [["type": "command", "command": cmd, "timeout": 10]]
        var memEvents: [String: Any] = [
            "SessionStart": handler,
            "PreInvocation": handler,
        ]
        if learnsMemory(from: .antigravity) {
            memEvents["Stop"] = handler
        }
        hooksRoot["coral-memory"] = memEvents
        if let serializedHooks = try? JSONSerialization.data(
            withJSONObject: hooksRoot,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) {
            let data = serializedHooks + Data([0x0A])
            if existingHooksData != data {
                try Self.writePrivateConfigFile(data, to: hooksURL)
            }
        }

        // 2. mcp_config.json: "mcpServers.coral-memory" when Memory injects into Antigravity.
        if registersMemoryMCP(.antigravity) {
            let mcpURL = antigravityMCPURL
            let existingMCPData: Data?
            var mcpRoot: [String: Any] = [:]
            switch Self.readOwnedConfigFile(at: mcpURL) {
            case .refused:
                return
            case .missing:
                existingMCPData = nil
            case .data(let bytes):
                existingMCPData = bytes
                if !bytes.isEmpty {
                    guard let parsed = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
                        return
                    }
                    mcpRoot = parsed
                }
            }
            var servers = (mcpRoot["mcpServers"] as? [String: Any]) ?? [:]
            servers["coral-memory"] = [
                "command": memoryBinary.path,
                "args": ["mcp", "--agent", "antigravity", "--root", memoryRoot.path],
                "disabled": false,
            ] as [String: Any]
            mcpRoot["mcpServers"] = servers
            if let serializedMCP = try? JSONSerialization.data(
                withJSONObject: mcpRoot,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ) {
                let data = serializedMCP + Data([0x0A])
                if existingMCPData != data {
                    try Self.writePrivateConfigFile(data, to: mcpURL)
                }
            }
        } else {
            try removeAntigravityMemoryMCPOnly()
        }
    }

    func removeAntigravityMemory() throws {
        guard allowsAntigravityGlobalFiles else { return }
        let hooksURL = antigravityHooksURL
        if case .data(let existing) = Self.readOwnedConfigFile(at: hooksURL),
           !existing.isEmpty,
           var parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
           let memEntry = parsed["coral-memory"] as? [String: Any],
           isOwnedCoralMemoryHooksEntry(memEntry) {
            parsed.removeValue(forKey: "coral-memory")
            if parsed.isEmpty {
                unlink(hooksURL.path)
            } else if let serialized = try? JSONSerialization.data(
                withJSONObject: parsed,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ) {
                try Self.writePrivateConfigFile(serialized + Data([0x0A]), to: hooksURL)
            }
        }
        try removeAntigravityMemoryMCPOnly()
    }

    private func removeAntigravityMemoryMCPOnly() throws {
        let mcpURL = antigravityMCPURL
        guard case .data(let existing) = Self.readOwnedConfigFile(at: mcpURL),
              !existing.isEmpty,
              var parsed = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any],
              var servers = parsed["mcpServers"] as? [String: Any],
              let entry = servers["coral-memory"] as? [String: Any],
              isOwnedCoralMemoryMCPEntry(entry) else {
            return
        }
        servers.removeValue(forKey: "coral-memory")
        if servers.isEmpty, parsed.keys.allSatisfy({ $0 == "mcpServers" }) {
            unlink(mcpURL.path)
        } else {
            parsed["mcpServers"] = servers
            if let serialized = try? JSONSerialization.data(
                withJSONObject: parsed,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ) {
                try Self.writePrivateConfigFile(serialized + Data([0x0A]), to: mcpURL)
            }
        }
    }

    private func isOwnedCoralMemoryHooksEntry(_ entry: [String: Any]) -> Bool {
        var sawAny = false
        for value in entry.values {
            guard let list = value as? [[String: Any]] else { return false }
            for item in list {
                guard let cmd = item["command"] as? String,
                      cmd.contains("coral-memory"),
                      (cmd.contains(memoryBinary.path) || cmd.contains(memoryRoot.path)) else {
                    return false
                }
                sawAny = true
            }
        }
        return sawAny
    }

    private func isOwnedCoralMemoryMCPEntry(_ entry: [String: Any]) -> Bool {
        guard let cmd = entry["command"] as? String, cmd.hasSuffix("/coral-memory") else { return false }
        if cmd == memoryBinary.path { return true }
        let args = (entry["args"] as? [String]) ?? []
        return args.contains(memoryRoot.path)
    }
    #endif

    // MARK: Commands

    /// The coral-hook each guarded command runs (the quoted path after the guard).
    static func hookPaths(_ commands: [String]) -> [String] {
        commands.compactMap { command in
            guard let end = command.range(of: "\" --agent ", options: .backwards),
                  let start = command[..<end.lowerBound].range(of: "\"", options: .backwards) else { return nil }
            return String(command[start.upperBound..<end.lowerBound])
        }
    }

    /// Coral Island's guard (`HookOwnership.guardedCommand`): runs the hook, and exits 0 quietly when it's gone.
    static func command(binary: URL, arguments: String = "") -> String {
        #"/bin/sh -c '[ -x "$0" ] || exit 0; exec "$0" "$@"' ""# + binary.path + "\"" + arguments
    }

    /// Nothing a shell would read inside double quotes: no `"`, `$`, backtick or backslash, no control character.
    static func isSafe(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains {
            ["\"", "$", "`", "\\"].contains($0) || $0.properties.generalCategory == .control
        }
    }

    /// The hook can go in a command: its path is safe in one, and lasting. A copy run from a disk image, a
    /// translocated copy or anywhere but Applications would leave every file naming a hook that goes away. Debug
    /// builds run from their build folder.
    var isAvailable: Bool {
        guard Self.isSafe(hookBinary.path) else { return false }
        #if DEBUG
        return true
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").path + "/"
        return (hookBinary.path.hasPrefix("/Applications/") || hookBinary.path.hasPrefix(home))
            && !hookBinary.path.contains("/AppTranslocation/")
        #endif
    }

    // MARK: Events (Coral Island's installers, so both apps send the same)

    /// `HookInstaller`: tool events (matcher "*") and plain ones, with their timeouts in seconds.
    static let claudeToolEvents: [(name: String, timeout: Int)] = [
        ("PreToolUse", 10), ("PostToolUse", 10), ("PermissionRequest", 86_400), ("PermissionDenied", 600),
        ("PostToolUseFailure", 10),
    ]
    static let claudePlainEvents: [(name: String, timeout: Int)] = [
        ("SessionStart", 10), ("UserPromptSubmit", 10), ("Notification", 10), ("Stop", 10), ("SessionEnd", 10),
        ("PreCompact", 10), ("StopFailure", 10), ("Elicitation", 86_400),
    ]
    /// `CodexHookInstaller`. Codex ignores a matcher on UserPromptSubmit, Stop and Interrupt.
    static let codexToolEvents: [(name: String, timeout: Int)] = [
        ("PreToolUse", 86_400), ("PermissionRequest", 86_400), ("PostToolUse", 10),
    ]
    static let codexPlainEvents: [(name: String, timeout: Int)] = [
        ("SessionStart", 10), ("UserPromptSubmit", 10), ("Stop", 10), ("SessionEnd", 3), ("Interrupt", 3),
        ("PreCompact", 10),
    ]
    /// `CopilotHookInstaller`.
    static let copilotEvents: [(name: String, timeout: Int)] = [
        ("sessionStart", 10), ("sessionEnd", 10), ("userPromptSubmitted", 10), ("preToolUse", 86_400),
        ("postToolUse", 10), ("permissionRequest", 86_400), ("notification", 10), ("agentStop", 10),
        ("preCompact", 10),
    ]

    // MARK: Files

    /// Claude Code's settings: the guard's PreToolUse first, then Coral's events (when `includeCoralHook`), plus Memory when on.
    func claudeSettings(includeCoralHook: Bool = true) -> [String: Any] {
        var hooks: [String: [[String: Any]]] = [:]
        hooks["PreToolUse"] = [Self.claudeEntry(matcher: "*", command: guardFiles.hookCommand("claude"), timeout: 30)]
        // MS2.4: a mission step's brief, at every session start (the guard answers only where Coral wrote one).
        hooks["SessionStart"] = [Self.claudeEntry(matcher: nil, command: guardFiles.briefCommand("claude"), timeout: 10)]
        if includeCoralHook {
            let coral = Self.command(binary: hookBinary)
            for event in Self.claudeToolEvents {
                hooks[event.name, default: []].append(Self.claudeEntry(matcher: "*", command: coral, timeout: event.timeout))
            }
            for event in Self.claudePlainEvents {
                hooks[event.name, default: []].append(Self.claudeEntry(matcher: nil, command: coral, timeout: event.timeout))
            }
        }
        #if CORAL_MEMORY
        if attachesMemory(to: .claudeCode) {
            let mem = memoryHookCommand(agent: "claudeCode")
            hooks["SessionStart", default: []].append(Self.claudeEntry(matcher: nil, command: mem, timeout: 10))
            if learnsMemory(from: .claudeCode) {
                for eventName in ["PreCompact", "Stop", "SessionEnd"] {
                    hooks[eventName, default: []].append(Self.claudeEntry(matcher: nil, command: mem, timeout: 10))
                }
            }
        }
        #endif
        return ["hooks": hooks]
    }

    /// The text of Claude Code's settings file as `install` writes it; nil when it can't be written (then `install`
    /// leaves the file as it was, never `{}`).
    func claudeSettingsText(includeCoralHook: Bool = true, serialize: ClaudeSpinner.Serialize = Self.serialize) -> String? {
        (try? serialize(claudeSettings(includeCoralHook: includeCoralHook))).flatMap { String(data: $0, encoding: .utf8) }
    }

    static let serialize: ClaudeSpinner.Serialize = { object in
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: Claude's working words for a typed `claude` (SW, docs/36 §6.2 6)

    /// The hooks folders a typed words file was written in during this run (review round 2, E): until then nothing
    /// lists the folder, so a Mac with no spinner mod does no more file work than before.
    final class TypedState: @unchecked Sendable {
        private let lock = NSLock()
        private var written: Set<String> = []
        func contains(_ path: String) -> Bool { lock.withLock { written.contains(path) } }
        func insert(_ path: String) { lock.withLock { _ = written.insert(path) } }
        /// Every write of a typed words file, from `writeTypedWords` or from `install` making it anew, one at a time
        /// (round 3): a remake can't bring back words a later write took out.
        let files = NSRecursiveLock()
    }

    static let typedState = TypedState()

    /// `claude-words-<inode>-<ctime>-<size>-<mtime>.json` in the hooks folder: the hooks file with `spinnerVerbs`, one
    /// per Claude binary the words were tried on (`SpinnerProbe`); a Mac often has two (the native build in `~/.local`
    /// and Homebrew's npm package). The launcher hands a file in place of the hooks file only to the binary its stamp
    /// names (`agent-launch.sh`, `@?`); any other gets the plain hooks file. Only Coral's own files, each the current
    /// hooks file plus `spinnerVerbs` and nothing else (A/P2: a hooks file written since makes them stale), at most 4.
    func typedWordsFiles() -> [(stamp: String, url: URL)] {
        guard Self.typedState.contains(folder.path), (try? SecureFiles.checkFolderIfPresent(folder)) == true,
              let base = claudeSettingsText(),
              let plain = (try? JSONSerialization.jsonObject(with: Data(base.utf8))) as? [String: Any] else { return [] }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap(Self.typedStamp)
            .sorted { $0.name < $1.name }
        guard names.count <= Self.typedMax else { return [] }
        return names.compactMap { found in
            let url = folder.appending(path: found.name, directoryHint: .notDirectory)
            guard (try? SecureFiles.checkFile(url)) == true, let words = SecureFiles.read(url), words.count <= 512 * 1024,
                  var object = (try? JSONSerialization.jsonObject(with: words)) as? [String: Any],
                  object.removeValue(forKey: ClaudeSpinner.key) != nil,
                  NSDictionary(dictionary: object).isEqual(to: plain) else { return nil }
            return (found.stamp, url)
        }
    }

    /// At most this many typed words files: one per Claude binary found.
    static let typedMax = 4

    /// `claude-words-<inode>-<ctime>-<size>-<mtime>.json` read as its name and stamp ("<inode> <ctime> <size> <mtime>");
    /// nil for any other name.
    static func typedStamp(_ name: String) -> (name: String, stamp: String)? {
        guard name.hasPrefix("claude-words-"), name.hasSuffix(".json") else { return nil }
        let parts = name.dropFirst("claude-words-".count).dropLast(".json".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.count <= 20 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return (name, parts.joined(separator: " "))
    }

    /// Writes the typed `claude`'s words files, one for each of `binaries`, or with no words, none. Order (C): the new
    /// files, then Claude's launcher file, then the old ones go, so the launcher never names a file that isn't there
    /// (a missing `--settings` file stops Claude from starting). The hooks file itself never holds words. Only while
    /// the hooks are on.
    func writeTypedWords(_ setting: SpinnerSetting?, binaries: [SpinnerProbe.Binary],
                         serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws {
        try writeTypedWords(setting, stamps: binaries.map(\.stamp), serialize: serialize)
    }

    /// One binary: the same as a list of one.
    func writeTypedWords(_ setting: SpinnerSetting?, binary: SpinnerProbe.Binary?,
                         serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws {
        try writeTypedWords(setting, stamps: binary.map { [$0.stamp] } ?? [], serialize: serialize)
    }

    func writeTypedWords(_ setting: SpinnerSetting?, stamp: String?, serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws {
        try writeTypedWords(setting, stamps: stamp.map { [$0] } ?? [], serialize: serialize)
    }

    func writeTypedWords(_ setting: SpinnerSetting?, stamps: [String], serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws {
        Self.typedState.files.lock()
        defer { Self.typedState.files.unlock() }
        try SecureFiles.checkFolderIfPresent(guardFiles.folder)
        guard try SecureFiles.checkFolderIfPresent(folder) else { return }
        let old = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { Self.typedStamp($0) != nil }
        var written: [(stamp: String, url: URL)] = []
        var seen = Set<String>()
        if isOn, let setting, let base = claudeSettingsText() {
            let text = ClaudeSpinner.adding(setting, to: base, serialize: serialize)
            for stamp in stamps where written.count < Self.typedMax && seen.insert(stamp).inserted && text != base {
                let fields = stamp.split(separator: " ")
                guard fields.count == 4, fields.allSatisfy({ !$0.isEmpty && $0.count <= 20 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { continue }
                let url = folder.appending(path: "claude-words-\(fields.joined(separator: "-")).json", directoryHint: .notDirectory)
                try SecureFiles.writeAtomically(Data(text.utf8), to: url)
                Self.typedState.insert(folder.path)
                written.append((stamp, url))
            }
        }
        // Claude's launcher file says which binary gets which.
        if try SecureFiles.checkFolderIfPresent(launchFolder), let url = launchURL(.claudeCode) {
            _ = try SecureFiles.checkFile(url)
            let data = Data(claudeLaunchLines(typed: written).utf8)
            if !SecureFiles.matches(url, data) { try SecureFiles.writeAtomically(data, to: url) }
        }
        let kept = Set(written.map { $0.url.lastPathComponent })
        for name in old where !kept.contains(name) {
            // A link is removed as the link; never followed.
            unlink(folder.appending(path: name, directoryHint: .notDirectory).path)
        }
    }

    /// A/P2: the hooks file was just written anew; the typed words files made from the old one are made again from the
    /// new one (same words, same binaries), or go when they can't be read.
    private func regenerateTypedWords() {
        guard Self.typedState.contains(folder.path) else { return }
        // Read and written under the same lock as every typed write: it makes again what is there now, nothing older.
        Self.typedState.files.lock()
        defer { Self.typedState.files.unlock() }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap(Self.typedStamp)
            .sorted { $0.name < $1.name }
        var setting: SpinnerSetting?
        for found in names where setting == nil {
            let url = folder.appending(path: found.name, directoryHint: .notDirectory)
            if (try? SecureFiles.checkFile(url)) == true, let data = SecureFiles.read(url), data.count <= 512 * 1024,
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let value = object[ClaudeSpinner.key] as? [String: Any], let verbs = value["verbs"] as? [String],
               let mode = (value["mode"] as? String).flatMap(SpinnerMode.init(rawValue:)) {
                setting = SpinnerSetting(mode: mode, verbs: verbs)
            }
        }
        try? writeTypedWords(setting, stamps: setting == nil ? [] : names.map(\.stamp))
    }

    /// Claude's launcher lines: an `@?` line per typed words file (when `includeCoralHook`), then the plain hooks file.
    func claudeLaunchLines(typed: [(stamp: String, url: URL)], includeCoralHook: Bool = true) -> String {
        // The tools first: `--mcp-config` takes every word up to the next flag, and `--settings` is that flag, so the
        // person's own prompt after the added lines is never read as a config file.
        let settingsURL = includeCoralHook ? claudeSettingsURL : claudeIslandSettingsURL
        let plain = (claudeToolArguments + ["--settings", settingsURL.path]).joined(separator: "\n") + "\n"
        guard includeCoralHook else { return plain }
        // SW: "@? <inode> <ctime> <size> <mtime> <file>": that one binary gets the words file in the hooks file's place.
        let lines = typed.filter { !$0.url.path.contains("\n") }.prefix(Self.typedMax).map { "@? \($0.stamp) \($0.url.path)\n" }
        return lines.joined() + plain
    }

    private static func claudeEntry(matcher: String?, command: String, timeout: Int) -> [String: Any] {
        var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": timeout]]]
        if let matcher { entry["matcher"] = matcher }
        return entry
    }

    /// Copilot's plugin hooks: the guard's preToolUse first, then Coral's events (when `includeCoralHook`), plus Memory when on.
    func copilotHooks(includeCoralHook: Bool = true) -> [String: Any] {
        var hooks: [String: [[String: Any]]] = [:]
        hooks["preToolUse"] = [["type": "command", "bash": guardFiles.hookCommand("copilot"), "timeoutSec": 30]]
        if includeCoralHook {
            for event in Self.copilotEvents {
                let bash = Self.command(binary: hookBinary, arguments: " --agent copilot --event \(event.name)")
                hooks[event.name, default: []].append(["type": "command", "bash": bash, "timeoutSec": event.timeout])
            }
        }
        #if CORAL_MEMORY
        if attachesMemory(to: .copilot) {
            var memEvents = ["sessionStart", "preCompact", "userPromptSubmitted", "sessionEnd"]
            if learnsMemory(from: .copilot) {
                memEvents.append("agentStop")
            }
            for eventName in memEvents {
                let bash = memoryHookCommand(agent: "copilot", event: eventName)
                hooks[eventName, default: []].append(["type": "command", "bash": bash, "timeoutSec": 10])
            }
        }
        #endif
        return ["version": 1, "hooks": hooks]
    }

    /// Codex's `-c` values, one per event: the guard's PreToolUse and SessionStart brief first, then Coral's (when `includeCoralHook`), plus Memory when on.
    func codexOverrides(includeCoralHook: Bool = true) -> [String] {
        let guardGroup = Self.codexGroup(matcher: "*", command: CodexHookTrust.hookCommand(guard: guardFiles), timeout: 30)
        let briefGroup = Self.codexGroup(matcher: nil, command: CodexHookTrust.hookCommand(guard: guardFiles) + " brief", timeout: 10)
        var groups: [(event: String, groups: [String])] = [("PreToolUse", [guardGroup]), ("SessionStart", [briefGroup])]
        func add(_ event: String, _ group: String) {
            if let index = groups.firstIndex(where: { $0.event == event }) {
                groups[index].groups.append(group)
            } else {
                groups.append((event, [group]))
            }
        }
        if includeCoralHook {
            let coral = Self.command(binary: hookBinary, arguments: " --agent codex")
            for event in Self.codexToolEvents { add(event.name, Self.codexGroup(matcher: "*", command: coral, timeout: event.timeout)) }
            for event in Self.codexPlainEvents { add(event.name, Self.codexGroup(matcher: nil, command: coral, timeout: event.timeout)) }
        }
        #if CORAL_MEMORY
        if attachesMemory(to: .codex) {
            let mem = memoryHookCommand(agent: "codex")
            add("SessionStart", Self.codexGroup(matcher: nil, command: mem, timeout: 10))
            if learnsMemory(from: .codex) {
                add("PreCompact", Self.codexGroup(matcher: nil, command: mem, timeout: 10))
                add("Stop", Self.codexGroup(matcher: nil, command: mem, timeout: 10))
                add("SessionEnd", Self.codexGroup(matcher: nil, command: mem, timeout: 3))
            }
        }
        #endif
        return groups.map { "hooks.\($0.event)=[" + $0.groups.joined(separator: ",") + "]" }
    }

    private static func codexGroup(matcher: String?, command: String, timeout: Int) -> String {
        let handler = "{type=\"command\",command=\(GuardQuote.toml(command)),timeout=\(timeout)}"
        return "{" + (matcher.map { "matcher=\(GuardQuote.toml($0))," } ?? "") + "hooks=[\(handler)]}"
    }

    /// Counts command handlers across a set of `codexOverrides`.
    static func countCodexHandlers(in overrides: [String]) -> Int {
        overrides.reduce(0) { sum, line in
            sum + max(0, line.components(separatedBy: "{type=\"command\",").count - 1)
        }
    }

    /// The `-c` arguments for one Codex start: the hooks and their trust. Nil without a trust entry for every hook:
    /// Codex would stop to ask the person to review them.
    func codexArguments(overrides: [String]? = nil, trust: [CodexHookTrust.Entry]?) -> [String]? {
        let active = overrides ?? codexOverrides()
        guard let trust, trust.count == Self.countCodexHandlers(in: active) else { return nil }
        return active.flatMap { ["-c", $0] } + ["-c", CodexHookTrust.trustOverride(trust)]
    }

    /// Baseline hooks in `codexOverrides` when Memory is off: the guard's two (PreToolUse, and SessionStart's brief) and one per Coral event.
    static var codexHandlerCount: Int { 2 + codexToolEvents.count + codexPlainEvents.count }

    /// OpenCode's config for an agent Coral starts: the guard's plugin and this one.
    func openCodePlugin() -> String {
        OpenCodeCoralPlugin.source(hookBinary: hookBinary.path, support: openCodeSupport.path)
    }

    /// pi's Coral extension (`piExtensionTemplate`) with this app's coral-hook in it.
    func piExtension() -> String {
        Self.piExtensionTemplate.replacingOccurrences(of: Self.piHookPlaceholder, with: GuardQuote.json(hookBinary.path))
    }

    /// Stands for coral-hook's path in `piExtensionTemplate`, put in as a JSON string literal.
    static let piHookPlaceholder = "\"__CORAL_HOOK__\""

    /// The card half of pi's extension, and its session report (SessionStart with pi's own id and file, so a pi typed
    /// in a tab gets Chat too): it gives pi's guard (`AgentGuard.piGuardTemplate`) a way to ask on Coral's
    /// card (the tab, and Coral Island and the phone through Coral Terminal), as `coral.pi.ask`. Each ask is one
    /// `coral-hook --agent pi` run with a PermissionRequest in Claude Code's shape, held until it is answered or the
    /// guard drops it (pi's own dialog answered first: the hook is stopped, and the host takes the card away).
    static let piExtensionTemplate = #"""
// Coral Terminal for pi: puts pi's asks on Coral's card (the tab, Coral Island and the phone), next to pi's own
// dialog. Loaded by Coral with `pi -e` while Coral's hooks are on; Coral's guard for pi, loaded beside it, decides
// what asks. Never in pi's own folder.
import { spawn } from "node:child_process"

const HOOK = "__CORAL_HOOK__"

// The asks still open: pi quitting takes their cards away (coral-hook would wait on a card for a day).
const open = new Set()
process.on("exit", () => {
  for (const child of open) {
    try { child.kill() } catch {}
  }
})

// Resolves true (allow), false (deny) or null (no answer from Coral: the guard waits for pi's own dialog).
const ask = (call, signal) =>
  new Promise((resolve) => {
    let out = ""
    let child
    try {
      child = spawn(HOOK, ["--agent", "pi"], { stdio: ["pipe", "pipe", "ignore"] })
    } catch {
      return resolve(null)
    }
    open.add(child)
    const stop = () => {
      try { child.kill() } catch {}
    }
    signal?.addEventListener?.("abort", stop, { once: true })
    child.on("error", () => resolve(null))
    child.stdout.on("data", (d) => (out += d))
    child.on("close", () => {
      open.delete(child)
      signal?.removeEventListener?.("abort", stop)
      try {
        const behavior = JSON.parse(out)?.hookSpecificOutput?.decision?.behavior
        resolve(behavior === "allow" ? true : behavior === "deny" ? false : null)
      } catch {
        resolve(null)
      }
    })
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify({
      hook_event_name: "PermissionRequest",
      session_id: call.session_id,
      tool_name: call.tool_name,
      tool_input: call.tool_input,
      tool_use_id: call.tool_use_id,
      cwd: call.cwd,
    }))
  })

// Set once, so nothing loaded after it swaps the ask for one that says yes by itself.
try {
  Object.defineProperty(globalThis, Symbol.for("coral.pi.ask"), { value: ask, writable: false, configurable: false })
} catch {}

// Tells Coral which session pi is in, so the tab's Chat follows its file: at each start, and when /new, /resume or
// /fork moves pi to another session. A routine hook: Coral Terminal takes it and never answers.
const report = (ctx) => {
  if (ctx?.hasUI === false) return
  let id, file
  try {
    id = ctx.sessionManager?.getSessionId?.()
    file = ctx.sessionManager?.getSessionFile?.()
  } catch {}
  if (typeof id !== "string" || !/^[A-Za-z0-9_-]{1,64}$/.test(id)) return
  let child
  try {
    child = spawn(HOOK, ["--agent", "pi"], { stdio: ["pipe", "ignore", "ignore"] })
  } catch {
    return
  }
  child.on("error", () => {})
  child.stdin.on("error", () => {})
  child.stdin.end(JSON.stringify({
    hook_event_name: "SessionStart",
    session_id: id,
    ...(typeof file === "string" && file ? { transcript_path: file } : {}),
    cwd: ctx.cwd,
  }))
  child.unref?.()
}

export default function (pi) {
  pi.on("session_start", (_event, ctx) => report(ctx))
}

"""#

    #if CORAL_MEMORY
    static let memoryBinaryPlaceholder = "\"__CORAL_MEMORY__\""
    static let memoryRootPlaceholder = "\"__CORAL_MEMORY_ROOT__\""
    static let memorySupportPlaceholder = "\"__CORAL_SUPPORT__\""
    static let memoryRecordPlaceholder = "__CORAL_RECORD__"
    static let memoryLearnPlaceholder = "__CORAL_LEARN__"
    static let memoryInjectPlaceholder = "__CORAL_INJECT__"

    func openCodeMemoryPlugin(recordTranscript: Bool) -> String {
        Self.openCodeMemoryPluginTemplate
            .replacingOccurrences(of: Self.memoryBinaryPlaceholder, with: GuardQuote.json(memoryBinary.path))
            .replacingOccurrences(of: Self.memoryRootPlaceholder, with: GuardQuote.json(memoryRoot.path))
            .replacingOccurrences(of: Self.memorySupportPlaceholder, with: GuardQuote.json(openCodeSupport.path))
            .replacingOccurrences(of: Self.memoryRecordPlaceholder, with: recordTranscript ? "true" : "false")
            .replacingOccurrences(of: Self.memoryLearnPlaceholder, with: learnsMemory(from: .openCode) ? "true" : "false")
            .replacingOccurrences(of: Self.memoryInjectPlaceholder, with: activeMemoryState.injects(into: .openCode) ? "true" : "false")
    }

    func piMemory() -> String {
        Self.piMemoryTemplate
            .replacingOccurrences(of: Self.memoryBinaryPlaceholder, with: GuardQuote.json(memoryBinary.path))
            .replacingOccurrences(of: Self.memoryRootPlaceholder, with: GuardQuote.json(memoryRoot.path))
            .replacingOccurrences(of: Self.memoryLearnPlaceholder, with: learnsMemory(from: .pi) ? "true" : "false")
            .replacingOccurrences(of: Self.memoryInjectPlaceholder, with: activeMemoryState.injects(into: .pi) ? "true" : "false")
    }

    static let openCodeMemoryPluginTemplate = #"""
// Coral Memory for OpenCode: separable extension plugin loaded only while Memory is on for OpenCode.
import { spawn } from "node:child_process"
import { appendFile, mkdir } from "node:fs/promises"
import { isAbsolute, join } from "node:path"

const MEMORY = "__CORAL_MEMORY__"
const ROOT = "__CORAL_MEMORY_ROOT__"
const SUPPORT = "__CORAL_SUPPORT__"
const RECORD = __CORAL_RECORD__
const LEARN = __CORAL_LEARN__
const INJECT = __CORAL_INJECT__
const TRANSCRIPTS = join(SUPPORT, "opencode")

const validID = (sid) => typeof sid === "string" && /^[A-Za-z0-9_.-]{1,128}$/.test(sid) && sid !== "." && sid !== ".."
const transcript = (sid) => (validID(sid) ? join(TRANSCRIPTS, sid + ".jsonl") : null)

const record = (sid, line, cwd) => {
  const file = RECORD ? transcript(sid) : null
  return file
    ? mkdir(TRANSCRIPTS, { recursive: true, mode: 0o700 })
        .then(() =>
          appendFile(
            file,
            JSON.stringify({ oc: 1, ts: Date.now(), ...(typeof cwd === "string" && cwd ? { cwd } : {}), ...line }) + "\n",
            { mode: 0o600 }
          )
        )
        .catch(() => {})
    : Promise.resolve()
}

const callMemory = (payload, waitMs, cwd) =>
  new Promise((resolve) => {
    let out = ""
    let done = false
    const finish = (v) => {
      if (done) return
      done = true
      if (timer) clearTimeout(timer)
      resolve(v)
    }
    let child
    try {
      child = spawn(MEMORY, ["hook", "--agent", "openCode", "--root", ROOT], { stdio: ["pipe", "pipe", "ignore"] })
    } catch {
      return resolve(null)
    }
    const timer = waitMs
      ? setTimeout(() => {
          try { child.kill() } catch {}
          finish(null)
        }, waitMs)
      : null
    child.on("error", () => finish(null))
    child.stdout.on("data", (d) => (out += d))
    child.on("close", () => {
      try { finish(out.trim() ? JSON.parse(out) : null) } catch { finish(null) }
    })
    const full = { ...payload, cwd }
    const file = transcript(full.session_id)
    if (file) full.transcript_path = file
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify(full))
  })

const extractContext = (reply) => reply?.hookSpecificOutput?.additionalContext

export const CoralMemoryPlugin = async ({ client, directory }) => {
  const parentOf = new Map()
  const started = new Map()
  const notes = new Map()
  const aborted = new Set()

  const root = (sid) => {
    let id = sid
    for (let i = 0; i < 16 && parentOf.has(id); i++) id = parentOf.get(id)
    return id
  }

  const refreshStart = (sid, source) => {
    if (!validID(sid)) return Promise.resolve()
    const run = callMemory({ hook_event_name: "SessionStart", session_id: sid, source }, 3000, directory).then((reply) => {
      const text = extractContext(reply)
      if (typeof text === "string" && text) notes.set(sid, text)
    })
    started.set(sid, run)
    return run
  }

  const ensureStart = (sid, source) => (started.has(sid) ? started.get(sid) : refreshStart(sid, source))

  return {
    event: async ({ event }) => {
      try {
        const p = event.properties ?? {}
        switch (event.type) {
          case "session.created": {
            const info = p.info ?? {}
            if (info.parentID) parentOf.set(info.id, info.parentID)
            else if (info.id) await ensureStart(info.id, "startup")
            break
          }
          case "session.error": {
            if (p.sessionID && !parentOf.has(p.sessionID)) aborted.add(p.sessionID)
            break
          }
          case "session.idle": {
            const sid = p.sessionID
            if (!LEARN || !validID(sid) || parentOf.has(sid) || aborted.delete(sid)) break
            let last = ""
            try {
              const res = await client.session.messages({ path: { id: sid } })
              const msg = (res.data ?? []).filter((m) => m.info?.role === "assistant").pop()
              last = (msg?.parts ?? []).filter((x) => x.type === "text" && !x.synthetic).map((x) => x.text).join("\n").trim()
              if (last) await record(sid, { type: "assistant", text: last.slice(0, 20000), cost: msg.info?.cost }, directory)
            } catch {}
            await record(sid, { type: "stop" }, directory)
            void callMemory({ hook_event_name: "Stop", session_id: sid, last_assistant_message: last }, 3000, directory)
            break
          }
        }
      } catch {}
    },
    "chat.message": async (input, output) => {
      try {
        const sid = input.sessionID
        if (!validID(sid) || parentOf.has(sid)) return
        await ensureStart(sid, "resume")
        const text = (output.parts ?? []).filter((x) => x.type === "text" && !x.synthetic).map((x) => x.text).join("\n")
        if (text) await record(sid, { type: "user", text: text.slice(0, 20000) }, directory)
      } catch {}
    },
    "tool.execute.after": async (input, output) => {
      try {
        if (!RECORD) return
        const sid = root(input.sessionID)
        if (!validID(sid)) return
        const args = input.args ?? {}
        const files = output?.metadata?.files?.map?.((f) => f.filePath ?? f.file ?? f).filter((f) => typeof f === "string")
          ?? (["edit", "write"].includes(input.tool) && args.filePath ? [args.filePath] : [])
        await record(sid, { type: "tool", tool: input.tool, title: output?.title ?? "", files }, directory)
      } catch {}
    },
    "experimental.chat.system.transform": async (input, output) => {
      try {
        if (!INJECT) return
        const text = input.sessionID && notes.get(root(input.sessionID))
        if (text) output.system.push(text)
      } catch {}
    },
    "experimental.session.compacting": async (input) => {
      try {
        const sid = input.sessionID
        if (!validID(sid) || parentOf.has(sid)) return
        if (LEARN) await callMemory({ hook_event_name: "PreCompact", session_id: sid }, 3000, directory)
        if (INJECT) await refreshStart(sid, "compact")
      } catch {}
    },
    dispose: async () => {
      if (!LEARN) return
      try {
        await Promise.all([...started.keys()].map((sid) => callMemory({ hook_event_name: "SessionEnd", session_id: sid }, 2000, directory)))
      } catch {}
    },
  }
}

async function setup(ctx) {
  const here = ctx.location?.directory ?? process.cwd()
  const parentOf = new Map()
  const mine = new Set()
  const started = new Map()
  const notes = new Map()
  const abs = (p) => (typeof p === "string" && p ? (isAbsolute(p) ? p : join(here, p)) : null)

  const rootOf = async (sid) => {
    if (!parentOf.has(sid) && !mine.has(sid)) {
      try {
        const s = await ctx.session.get({ sessionID: sid })
        if (s?.parentID) parentOf.set(sid, s.parentID)
      } catch {}
    }
    let id = sid
    for (let i = 0; i < 16 && parentOf.has(id); i++) id = parentOf.get(id)
    return id
  }

  const refreshStart = (sid, source) => {
    if (!validID(sid)) return Promise.resolve()
    mine.add(sid)
    const run = callMemory({ hook_event_name: "SessionStart", session_id: sid, source }, 3000, here).then((reply) => {
      const text = extractContext(reply)
      if (typeof text === "string" && text) notes.set(sid, text)
    })
    started.set(sid, run)
    return run
  }

  const ensureStart = (sid, source) => {
    mine.add(sid)
    return started.has(sid) ? started.get(sid) : refreshStart(sid, source)
  }

  await ctx.session.hook("prompt", async (e) => {
    try {
      const sid = e.sessionID
      if (!validID(sid) || (await rootOf(sid)) !== sid) return
      await ensureStart(sid, "resume")
      const text = e.prompt?.text ?? ""
      if (text) await record(sid, { type: "user", text: text.slice(0, 20000) }, here)
    } catch {}
  })

  await ctx.session.hook("context", (e) => {
    try {
      if (!INJECT) return
      const text = notes.get(e.sessionID)
      if (text) e.system.push({ type: "text", text })
    } catch {}
  })

  if (RECORD) {
    await ctx.tool.hook("execute.after", async (e) => {
      try {
        const sid = await rootOf(e.sessionID)
        if (!validID(sid)) return
        const input = e.input ?? {}
        const done = e.status === "completed"
        const files = done
          ? [...(e.result?.metadata?.files ?? []).map((f) => abs(f?.file ?? f)), abs(e.result?.output?.target)].filter(Boolean)
          : []
        const title = input.command ?? input.path ?? input.pattern ?? input.url ?? input.description ?? ""
        await record(sid, { type: "tool", tool: e.tool, title: String(title).slice(0, 300), files: [...new Set(files)] }, here)
      } catch {}
    })
  }

  const turnEnded = async (sid) => {
    if (!LEARN || !validID(sid)) return
    let last = ""
    try {
      const messages = await ctx.session.context({ sessionID: sid })
      const msg = [...(messages ?? [])].reverse().find((m) => m.type === "assistant")
      last = (msg?.content ?? []).filter((p) => p.type === "text").map((p) => p.text).join("\n").trim()
      if (last) await record(sid, { type: "assistant", text: last.slice(0, 20000), cost: msg.cost }, here)
    } catch {}
    await record(sid, { type: "stop" }, here)
    void callMemory({ hook_event_name: "Stop", session_id: sid, last_assistant_message: last }, 3000, here)
  }

  const events = new AbortController()
  ;(async () => {
    for await (const ev of ctx.event.subscribe({ signal: events.signal })) {
      const d = ev.data ?? {}
      const sid = d.sessionID
      try {
        switch (ev.type) {
          case "session.created":
            if (d.location?.directory !== here) break
            if (d.parentID) parentOf.set(sid, d.parentID)
            else void ensureStart(sid, "startup")
            break
          case "session.execution.succeeded":
            if (mine.has(sid) && !parentOf.has(sid)) void turnEnded(sid)
            break
          case "session.compaction.started":
          case "session.compact":
            if (LEARN && mine.has(sid) && !parentOf.has(sid)) {
              void callMemory({ hook_event_name: "PreCompact", session_id: sid }, 3000, here)
            }
            break
          case "session.compaction.ended":
            if (INJECT && mine.has(sid) && !parentOf.has(sid)) {
              void refreshStart(sid, "compact")
            }
            break
        }
      } catch {}
    }
  })().catch(() => {})

  return async () => {
    events.abort()
    if (!LEARN) return
    try {
      await Promise.all([...started.keys()].map((sid) => callMemory({ hook_event_name: "SessionEnd", session_id: sid }, 2000, here)))
    } catch {}
  }
}

export default { id: "coral-memory", setup, server: CoralMemoryPlugin }

"""#

    static let piMemoryTemplate = #"""
// Coral Memory for pi: separable extension loaded with `pi -e` only while Memory is on for pi.
import { spawn } from "node:child_process"

const MEMORY = "__CORAL_MEMORY__"
const ROOT = "__CORAL_MEMORY_ROOT__"
const LEARN = __CORAL_LEARN__
const INJECT = __CORAL_INJECT__
const GUIDE = "Coral Memory tools (`memory_search`, `memory_read`, `session_search`, `session_read`) search durable notes and past coding sessions when older context is needed."

const validID = (id) => typeof id === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(id)

const callMemory = (payload, waitMs) =>
  new Promise((resolve) => {
    let out = ""
    let done = false
    const finish = (v) => {
      if (done) return
      done = true
      if (timer) clearTimeout(timer)
      resolve(v)
    }
    let child
    try {
      child = spawn(MEMORY, ["hook", "--agent", "pi", "--root", ROOT], { stdio: ["pipe", "pipe", "ignore"] })
    } catch {
      return resolve(null)
    }
    const timer = waitMs
      ? setTimeout(() => {
          try { child.kill() } catch {}
          finish(null)
        }, waitMs)
      : null
    child.on("error", () => finish(null))
    child.stdout.on("data", (d) => (out += d))
    child.on("close", () => {
      try { finish(out.trim() ? JSON.parse(out) : null) } catch { finish(null) }
    })
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify(payload))
  })

const sessionInfo = (ctx) => {
  try {
    const id = ctx?.sessionManager?.getSessionId?.()
    const file = ctx?.sessionManager?.getSessionFile?.()
    if (!validID(id)) return null
    return {
      session_id: id,
      ...(typeof file === "string" && file ? { transcript_path: file } : {}),
      cwd: ctx?.cwd,
    }
  } catch {
    return null
  }
}

export default function (pi) {
  if (INJECT) {
    try {
      pi.registerMcpServer("coral-memory", {
        command: MEMORY,
        args: ["mcp", "--agent", "pi", "--root", ROOT],
        exposure: "direct",
        description: "Coral Memory: search and read durable project notes and past coding sessions",
      })
    } catch {}
  }

  let note = ""
  let starting = null
  let endedSession = ""

  const loadContext = (ctx, source) => {
    const info = sessionInfo(ctx)
    if (!info) {
      note = ""
      return Promise.resolve()
    }
    endedSession = ""
    const run = callMemory({ hook_event_name: "SessionStart", source, ...info }, 2500).then((reply) => {
      const text = reply?.hookSpecificOutput?.additionalContext
      note = typeof text === "string" ? text : ""
    })
    starting = run
    return run
  }

  pi.on("session_start", async (event, ctx) => {
    const source = event?.reason === "resume" ? "resume" : "startup"
    await loadContext(ctx, source)
  })

  pi.on("session_compact", async (_event, ctx) => {
    await loadContext(ctx, "compact")
  })

  if (INJECT) {
    pi.on("before_agent_start", async (event) => {
      if (starting) {
        try { await starting } catch {}
      }
      const sections = event?.systemPromptOptions?.sections
      if (!sections) return
      let hasTools = false
      try {
        const names = (pi.getAllTools?.() ?? []).map((t) => String(t?.name ?? ""))
        hasTools = names.some((n) => n === "tool_search" || n.startsWith("mcp__coral_memory__"))
      } catch {}
      const parts = []
      if (note) parts.push(note)
      if (hasTools) parts.push(GUIDE)
      if (parts.length > 0) sections["coral-memory"] = parts.join("\n\n")
    })
  }

  if (LEARN) {
    pi.on("agent_settled", (_event, ctx) => {
      const info = sessionInfo(ctx)
      if (info) void callMemory({ hook_event_name: "Stop", ...info }, 2000)
    })

    pi.on("session_before_compact", (_event, ctx) => {
      const info = sessionInfo(ctx)
      if (info) void callMemory({ hook_event_name: "PreCompact", ...info }, 2000)
    })

    pi.on("session_shutdown", async (_event, ctx) => {
      const info = sessionInfo(ctx)
      if (!info || endedSession === info.session_id) return
      endedSession = info.session_id
      await callMemory({ hook_event_name: "SessionEnd", ...info }, 1500)
    })
  }
}

"""#
    #endif

    /// Every file `install` writes, by its path in `folder`.
    var files: [(path: String, contents: Data)] {
        func json(_ object: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
                ?? Data("{}".utf8)
        }
        // Claude's files: left as they were when they can't be written (`claudeSettingsText`).
        let claude = claudeSettingsText().map { [("claude-settings.json", Data($0.utf8))] } ?? []
        let claudeIsland = claudeSettingsText(includeCoralHook: false).map { [("claude-island-settings.json", Data($0.utf8))] } ?? []
        var out = claude + claudeIsland + [
            ("copilot/plugin.json", json(["name": "coral-terminal", "version": "1.0.0",
                                          "description": "Coral Terminal: agent states, asks and the guard"])),
            ("copilot/hooks.json", json(copilotHooks())),
            ("copilot-island/plugin.json", json(["name": "coral-terminal-coexist", "version": "1.0.0",
                                                 "description": "Coral Terminal: guard and memory alongside Coral Island"])),
            ("copilot-island/hooks.json", json(copilotHooks(includeCoralHook: false))),
            ("opencode/server.js", Data(openCodePlugin().utf8)),
            ("pi/coral.js", Data(piExtension().utf8)),
            ("pi/tools.js", Data(piTools().utf8)),
        ]
        #if CORAL_MEMORY
        if attachesMemory(to: .openCode) {
            out += [
                ("opencode-memory/server.js", Data(openCodeMemoryPlugin(recordTranscript: false).utf8)),
                ("opencode-memory-island/server.js", Data(openCodeMemoryPlugin(recordTranscript: learnsMemory(from: .openCode)).utf8)),
            ]
        }
        if attachesMemory(to: .pi) {
            out.append(("pi/memory.js", Data(piMemory().utf8)))
        }
        #endif
        return out
    }

    /// Writes the guard's files and these. The folders are 0700 and each file 0600, rewritten only when it differs.
    /// Throws, writing nothing more, when anything there is a symlink or someone else's.
    func install() throws {
        guard isAvailable else { throw AgentGuardError.unsafe(hookBinary.path) }
        try guardFiles.install()
        var subfolders = [copilotFolder, copilotIslandFolder, openCodeFolder, piFolder]
        #if CORAL_MEMORY
        if attachesMemory(to: .openCode) {
            subfolders += [openCodeMemoryFolder, openCodeMemoryIslandFolder]
        }
        #endif
        try SecureFiles.checkFolderIfPresent(folder)
        for sub in subfolders { try SecureFiles.checkFolderIfPresent(sub) }
        let files = files.map { (url: folder.appending(path: $0.path, directoryHint: .notDirectory), data: $0.contents) }
        for file in files { _ = try SecureFiles.checkFile(file.url) }
        try SecureFiles.ensureFolder(folder, createParents: false)
        for sub in subfolders { try SecureFiles.ensureFolder(sub, createParents: false) }
        var claudeWritten = false
        for file in files where !SecureFiles.matches(file.url, file.data) {
            try SecureFiles.writeAtomically(file.data, to: file.url)
            if file.url.path == claudeSettingsURL.path { claudeWritten = true }
        }
        #if CORAL_MEMORY
        if !attachesMemory(to: .openCode) {
            for stale in [openCodeMemoryFolder.appending(path: "server.js"), openCodeMemoryIslandFolder.appending(path: "server.js")]
            where (try? SecureFiles.checkFile(stale)) == true {
                unlink(stale.path)
            }
        }
        if !attachesMemory(to: .pi), (try? SecureFiles.checkFile(piMemoryURL)) == true {
            unlink(piMemoryURL.path)
        }
        #endif
        // A typed words file is the hooks file plus one key: a new hooks file makes it anew (A/P2).
        if claudeWritten { regenerateTypedWords() }
    }

    // MARK: Launchers

    /// What the launcher adds for `kind` (`agent-launch.sh`): the arguments, one per line, or OpenCode's config.
    /// Codex's start with "@ <size> <mtime>" of the binary its trust fits; nil without that trust.
    func launchFile(_ kind: AgentKind, codex: (binary: URL, trust: [CodexHookTrust.Entry])? = nil,
                    includeCoralHook: Bool = true) -> String? {
        switch kind {
        case .claudeCode:
            return claudeLaunchLines(typed: includeCoralHook ? typedWordsFiles() : [], includeCoralHook: includeCoralHook)
        case .copilot:
            let dir = includeCoralHook ? copilotFolder : copilotIslandFolder
            #if CORAL_MEMORY
            let prefix = copilotToolArguments
            #else
            let prefix: [String] = []
            #endif
            return (prefix + ["--plugin-dir", dir.path]).joined(separator: "\n") + "\n"
        case .openCode:
            #if CORAL_MEMORY
            let mcp = openCodeMemoryMCPMap
            #else
            let mcp: [String: Any] = [:]
            #endif
            return PermissionLaunch.openCodeConfig(rules: PermissionRules(), plugin: guardFiles.openCodeFolder,
                                                   extraPlugins: openCodeExtraPluginFolders(includeCoralHook: includeCoralHook),
                                                   mcp: mcp) + "\n"
        case .codex:
            let overrides = codexOverrides(includeCoralHook: includeCoralHook)
            guard let codex, let stamp = Self.stamp(codex.binary),
                  let arguments = codexArguments(overrides: overrides, trust: codex.trust),
                  !arguments.contains(where: { $0.contains("\n") }) else { return nil }
            let tools = codexToolArguments
            guard !tools.contains(where: { $0.contains("\n") }) else { return nil }
            return (["@ " + stamp] + arguments + tools).joined(separator: "\n") + "\n"
        case .pi:
            guard includeCoralHook else { return nil }
            // The guard (Coral's switches, a yes before risky actions) and the card. pi takes `-e` more than once.
            // The tools and Memory, while the agents get them.
            return (["-e", guardFiles.piGuardURL.path, "-e", piExtensionURL.path] + piAllToolArguments)
                .joined(separator: "\n") + "\n"
        case .antigravity, .shell:
            return nil
        }
    }

    /// "<size> <mtime seconds>" of the file `path` names (symlinks followed), as `stat -L -f '%z %m'` prints it.
    static func stamp(_ binary: URL) -> String? {
        var info = stat()
        guard stat(binary.path, &info) == 0 else { return nil }
        return "\(info.st_size) \(info.st_mtimespec.tv_sec)"
    }

    /// Writes every launcher file: Codex's only with its trust (`codex`), else the old one goes. One a path can't
    /// be written for is left out; its agent starts without Coral's hooks.
    func writeLaunchFiles(codex: (binary: URL, trust: [CodexHookTrust.Entry])?,
                          islandCodex: (binary: URL, trust: [CodexHookTrust.Entry])? = nil) throws {
        try SecureFiles.checkFolderIfPresent(guardFiles.folder)
        try SecureFiles.checkFolderIfPresent(launchFolder)
        try SecureFiles.ensureFolder(guardFiles.folder, createParents: true)
        try SecureFiles.ensureFolder(launchFolder, createParents: false)
        // The tools' configs go first and leave last, so a launcher never names a file that isn't there.
        let claudeMCP = writesClaudeMCPConfig
        if claudeMCP { try writeMCPConfig() } else { _ = try SecureFiles.checkFile(mcpConfigURL) }
        #if CORAL_MEMORY
        let copilotMCP = registersMemoryMCP(.copilot)
        if copilotMCP { try writeCopilotMemoryMCPConfig() } else { _ = try SecureFiles.checkFile(copilotMemoryMCPConfigURL) }
        #endif
        defer {
            if !claudeMCP, FileManager.default.fileExists(atPath: mcpConfigURL.path) {
                try? FileManager.default.removeItem(at: mcpConfigURL)
            }
            #if CORAL_MEMORY
            if !copilotMCP, FileManager.default.fileExists(atPath: copilotMemoryMCPConfigURL.path) {
                try? FileManager.default.removeItem(at: copilotMemoryMCPConfigURL)
            }
            #endif
        }
        for kind in Self.kinds {
            if let url = launchURL(kind) {
                _ = try SecureFiles.checkFile(url)
                if let text = launchFile(kind, codex: codex, includeCoralHook: true) {
                    let data = Data(text.utf8)
                    if !SecureFiles.matches(url, data) { try SecureFiles.writeAtomically(data, to: url) }
                } else if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            if let islandURL = islandLaunchURL(kind) {
                _ = try SecureFiles.checkFile(islandURL)
                if let text = launchFile(kind, codex: islandCodex, includeCoralHook: false) {
                    let data = Data(text.utf8)
                    if !SecureFiles.matches(islandURL, data) { try SecureFiles.writeAtomically(data, to: islandURL) }
                } else if FileManager.default.fileExists(atPath: islandURL.path) {
                    try FileManager.default.removeItem(at: islandURL)
                }
            }
        }
    }

    /// Everything the hooks need, on this Mac, when they're on: the files, Codex's trust (asked once per Codex
    /// build) and the launcher files. Off: ensures Antigravity's Memory entries are cleaned up.
    func refresh(codex: URL?) async {
        guard isOn else {
            #if CORAL_MEMORY
            try? removeAntigravityMemory()
            #endif
            return
        }
        #if CORAL_MEMORY
        if !attachesMemory(to: .antigravity) {
            try? removeAntigravityMemory()
        }
        #endif
        guard (try? install()) != nil else { return }
        try? addAntigravity()
        #if CORAL_MEMORY
        try? syncAntigravityMemory()
        #endif
        var codexTrust: (binary: URL, trust: [CodexHookTrust.Entry])?
        var islandCodexTrust: (binary: URL, trust: [CodexHookTrust.Entry])?
        if let codex {
            if let trust = await CodexHookTrust.resolve(codex: codex, overrides: codexOverrides(includeCoralHook: true), guard: guardFiles) {
                codexTrust = (codex, trust)
            }
            if let trust = await CodexHookTrust.resolve(codex: codex, overrides: codexOverrides(includeCoralHook: false), guard: guardFiles) {
                islandCodexTrust = (codex, trust)
            }
        }
        try? writeLaunchFiles(codex: codexTrust, islandCodex: islandCodexTrust)
    }

    // MARK: Coral Island

    /// Coral Island's own hooks for `kind`: its coral-hook is there, reaches Coral Terminal, and the agent's own
    /// config runs it. The same test as `agent-launch.sh`'s `island`. Its hooks reach Coral Terminal too (T0.14), so
    /// these stay out. Whether Coral Island runs doesn't matter: the agent runs its coral-hook for every event.
    static func coralIslandHooks(_ kind: AgentKind, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        func contains(_ url: URL, _ text: String) -> Bool {
            guard let data = try? Data(contentsOf: url) else { return false }
            return data.range(of: Data(text.utf8)) != nil
        }
        // The Copilot file T0.15's Turn on wrote, which runs this app's own hook.
        if kind == .copilot, copilotHooksFiles(home: home).contains(where: { contains($0, "Contents/Helpers/coral-hook") }) {
            return true
        }
        let coral = home.appending(path: "Library/Application Support/Coral/bin/coral-hook", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: coral.path), contains(coral, Self.reachesTerminal) else {
            return false
        }
        func runs(_ url: URL) -> Bool { contains(url, "coral-hook") }
        func nonEmpty(_ key: String) -> URL? {
            environment[key].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        }
        switch kind {
        case .claudeCode:
            return runs(home.appending(path: ".claude/settings.json", directoryHint: .notDirectory))
        case .codex:
            let codexHome = nonEmpty("CODEX_HOME") ?? home.appending(path: ".codex", directoryHint: .isDirectory)
            return runs(codexHome.appending(path: "hooks.json", directoryHint: .notDirectory))
        case .copilot:
            return copilotHooksFiles(home: home).contains(where: runs)
        case .openCode:
            let config = nonEmpty("XDG_CONFIG_HOME") ?? home.appending(path: ".config", directoryHint: .isDirectory)
            return runs(config.appending(path: "opencode/plugins/coral.js", directoryHint: .notDirectory))
        case .antigravity:
            // Coral for the notch's entry in agy's shared hooks file (its own coral-hook, not this app's).
            let file = home.appending(path: ".gemini/config/hooks.json", directoryHint: .notDirectory)
            let parsed = (try? Data(contentsOf: file)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            return AntigravityHooks.hasEntry(parsed)
                && AntigravityHooks.entryCommands(parsed).contains { $0.contains(coral.path) }
        // pi has no hooks: its tab hears pi's own status reports (OSC 7501) instead.
        case .pi, .shell:
            return false
        }
    }

    /// In every coral-hook that finds Coral Terminal's hosts: the signing requirement it checks them against, which came
    /// with one hook socket per host (T0.14, 8 Nov). An older one (Coral Island 0.1.5's) only tries `run/hook.sock`,
    /// which no host listens on now, so its hooks never arrive and this app's must go in.
    static let reachesTerminal = "app.usecoral.Terminal.pty-host"

    /// Every `*.json` in Copilot's hooks folder.
    private static func copilotHooksFiles(home: URL) -> [URL] {
        let folder = home.appending(path: ".copilot/hooks", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// What one agent Coral starts gets, or nil for none: they're off, the files couldn't be written, or Codex's
    /// trust couldn't be had. When Coral Island's global `coral-hook` covers `kind`, duplicate `coral-hook` entries
    /// stay out (`includeCoralHook == false`) while the guard, step brief, `coral-terminal mcp`, and `coral-memory`
    /// stay attached (`MEM3.1`).
    func launch(kind: AgentKind, executable: URL?) async -> Launch? {
        guard kind != .shell, isOn, (try? install()) != nil else { return nil }
        let includeCoral = !Self.coralIslandHooks(kind)
        switch kind {
        case .codex:
            let overrides = codexOverrides(includeCoralHook: includeCoral)
            guard let executable,
                  let trust = await CodexHookTrust.resolve(codex: executable, overrides: overrides, guard: guardFiles),
                  let arguments = codexArguments(overrides: overrides, trust: trust) else { return nil }
            let siblingOverrides = codexOverrides(includeCoralHook: !includeCoral)
            let siblingTrust = await CodexHookTrust.resolve(codex: executable, overrides: siblingOverrides, guard: guardFiles)
            // A Codex updated since the app started: typed ones get the new trust too, without dropping either variant.
            if includeCoral {
                try? writeLaunchFiles(
                    codex: (executable, trust),
                    islandCodex: siblingTrust.map { (executable, $0) }
                )
            } else {
                try? writeLaunchFiles(
                    codex: siblingTrust.map { (executable, $0) },
                    islandCodex: (executable, trust)
                )
            }
            return Launch(hooks: self, codexArguments: arguments, toolArguments: codexToolArguments, includeCoralHook: includeCoral)
        case .claudeCode:
            if writesClaudeMCPConfig, !hasMCPConfig { try? writeMCPConfig() }
            return Launch(hooks: self, codexArguments: nil, toolArguments: claudeToolArguments, includeCoralHook: includeCoral)
        case .copilot:
            #if CORAL_MEMORY
            if registersMemoryMCP(.copilot), !hasCopilotMemoryMCPConfig { try? writeCopilotMemoryMCPConfig() }
            return Launch(hooks: self, codexArguments: nil, toolArguments: copilotToolArguments, includeCoralHook: includeCoral)
            #else
            return Launch(hooks: self, codexArguments: nil, includeCoralHook: includeCoral)
            #endif
        case .pi:
            return Launch(hooks: self, codexArguments: nil, toolArguments: piAllToolArguments, includeCoralHook: true)
        case .openCode:
            return Launch(hooks: self, codexArguments: nil, includeCoralHook: includeCoral)
        case .antigravity, .shell:
            return includeCoral ? Launch(hooks: self, codexArguments: nil, includeCoralHook: true) : nil
        }
    }

    /// The hooks for one start, as `PermissionLaunch.adding` puts them in.
    struct Launch: Sendable {
        let hooks: AgentHooks
        /// Codex's `-c` arguments with their trust.
        let codexArguments: [String]?
        /// AS1 / MEM3: Coral's MCP or extension flags for Claude Code, Codex, Copilot or pi.
        var toolArguments: [String] = []
        /// False when Coral Island's global `coral-hook` already runs for this agent (`coralIslandHooks`).
        var includeCoralHook: Bool = true
    }
}

extension AgentHooks {
    /// Posted when Settings turns them on or off, so each window looks again (`WorkspaceUI.hooklessKinds`).
    static let changed = Notification.Name("CoralTerminalAgentHooksChanged")

    /// `refresh` for this app and the Codex Coral found, after the first look for agents. At launch and on Turn on.
    @MainActor
    static func refreshForThisMac() async {
        let catalog = AgentCatalog.shared
        if !catalog.hasLoaded { await catalog.refreshNow() }
        await AgentHooks.default.refresh(codex: catalog.installed(.codex)?.executable)
    }
}
