#if CORAL_MEMORY
import CoralKit
import Darwin
import Foundation
import os
import Security
import TerminalKit

/// MEM3: thin separable bridge from Coral Terminal to the standalone `coral-memory` executable.
/// When Memory is off (or `coral-memory` is absent), Terminal attaches no hooks, registers no MCP server,
/// runs no background processes, and writes 0 bytes to disk.
enum MemoryExtension {
    static let changed = Notification.Name("CoralTerminalMemoryChanged")

    /// Mirrors `CoralMemoryCore.MemoryConfig` fields needed by Terminal's hook/MCP launcher seam and Settings UI.
    struct State: Equatable, Sendable {
        var enabled: Bool = false
        var wantsLearn: Bool = false
        var wantsInject: Bool = false
        var pickedAgents: Set<AgentKind> = []
        var antigravityGlobal: Bool = false
        var excludedProjects: Set<String> = []
        var consentAnswered: Bool = false
        var retentionDays: Int = 180

        static let off = State()

        var isActive: Bool { enabled && consentAnswered }
        var learns: Bool { isActive && wantsLearn }
        var injects: Bool { isActive && wantsInject }

        /// True when Memory attaches `SessionStart` (or learning) hooks to `kind`.
        func attaches(to kind: AgentKind) -> Bool {
            guard isActive, kind != .shell else { return false }
            return (wantsLearn || wantsInject) && pickedAgents.contains(kind)
        }

        /// True when Memory attaches turn/compaction/session-end learning hooks to `kind`.
        func learns(from kind: AgentKind) -> Bool {
            guard isActive, wantsLearn, kind != .shell else { return false }
            return pickedAgents.contains(kind)
        }

        /// True when Memory injects context and exposes `coral-memory mcp` read tools to `kind`.
        func injects(into kind: AgentKind) -> Bool {
            guard isActive, wantsInject, kind != .shell else { return false }
            return pickedAgents.contains(kind)
        }
    }

    enum ControlError: Error, Equatable, Sendable, LocalizedError {
        case binaryUnavailable
        case spawnFailed
        case timedOut
        case nonZeroExit(status: Int32, message: String)

        var errorDescription: String? {
            switch self {
            case .binaryUnavailable:
                return "Coral Memory helper is not installed in this build."
            case .spawnFailed:
                return "Coral couldn't start coral-memory."
            case .timedOut:
                return "coral-memory timed out."
            case .nonZeroExit(_, let message):
                return message.isEmpty ? "coral-memory failed." : message
            }
        }
    }

    /// Offered agents in Settings display order, matching `MemoryConfig.offeredAgents`.
    static let offeredAgents: [AgentKind] = [.claudeCode, .codex, .copilot, .openCode, .antigravity, .pi]

    /// Default Memory storage root: isolated to `Coral Terminal Dev/<tag>/Memory` in tagged dev builds,
    /// and `~/Library/Application Support/Coral/Memory` in untagged builds.
    static func defaultRootURL(
        devTag: String? = AgentGuard.devTag,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let support = home.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        if let tag = devTag, DevBuild.isValidTag(tag) {
            return support
                .appending(path: "Coral Terminal Dev", directoryHint: .isDirectory)
                .appending(path: tag, directoryHint: .isDirectory)
                .appending(path: "Memory", directoryHint: .isDirectory)
        }
        return support
            .appending(path: "Coral", directoryHint: .isDirectory)
            .appending(path: "Memory", directoryHint: .isDirectory)
    }

    /// Bundled `Contents/Helpers/coral-memory` path.
    static var bundledBinaryURL: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/coral-memory", directoryHint: .notDirectory)
    }

    /// Secondary `<appSupportFolder>/bin/coral-memory` path (ready for a future downloaded extension pack).
    static var installedBinaryURL: URL {
        AgentGuard.appSupportFolder.appending(path: "bin/coral-memory", directoryHint: .notDirectory)
    }

    /// Verified runnable `coral-memory` binary URL, or nil when absent or unsafe.
    static func locateBinary(
        bundled: URL = bundledBinaryURL,
        installed: URL = installedBinaryURL
    ) -> URL? {
        if let verified = AgentAsk.runnable(bundled.path), AgentHooks.isSafe(verified) {
            return URL(fileURLWithPath: verified, isDirectory: false)
        }
        if isOwnedNonSymlink(installed.deletingLastPathComponent(), expectedType: S_IFDIR),
           isOwnedNonSymlink(installed, expectedType: S_IFREG),
           verifyInstalledSignature(installed),
           let verified = AgentAsk.runnable(installed.path),
           AgentHooks.isSafe(verified) {
            return URL(fileURLWithPath: verified, isDirectory: false)
        }
        return nil
    }

    private static func isOwnedNonSymlink(_ url: URL, expectedType: mode_t) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == expectedType else { return false }
        guard st.st_uid == getuid() || st.st_uid == 0 else { return false }
        return (st.st_mode & (S_IWGRP | S_IWOTH)) == 0
    }

    private static func verifyInstalledSignature(_ url: URL) -> Bool {
        #if DEBUG
        _ = url
        return true
        #else
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var requirement: SecRequirement?
        let reqText = #"anchor apple generic and certificate leaf[subject.OU] = "L5LZ6NU65K""# as CFString
        guard SecRequirementCreateWithString(reqText, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
        #endif
    }

    /// Reads `<root>/config.json` strictly read-only without creating `<root>` or spawning any process.
    /// Missing, symlinked, world/group-writable, or malformed files return `.off`.
    static func readState(at root: URL = defaultRootURL()) -> State {
        let dirFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return .off }
        defer { close(dirFD) }

        var rootStat = stat()
        guard fstat(dirFD, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR,
              (rootStat.st_uid == getuid() || rootStat.st_uid == 0),
              (rootStat.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            return .off
        }

        let fd = openat(dirFD, "config.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .off }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_uid == getuid() || st.st_uid == 0),
              (st.st_mode & (S_IWGRP | S_IWOTH)) == 0,
              st.st_size > 0,
              st.st_size <= 4 * 1024 * 1024 else {
            return .off
        }

        let count = Int(st.st_size)
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = buffer.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress!.advanced(by: offset), count - offset)
            }
            if n > 0 {
                offset += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .off
            }
        }
        guard offset > 0,
              let json = (try? JSONSerialization.jsonObject(with: Data(buffer.prefix(offset)))) as? [String: Any] else {
            return .off
        }
        return parseState(json)
    }

    static func parseState(_ json: [String: Any]) -> State {
        var state = State()
        state.enabled = (json["enabled"] as? Bool) ?? false
        state.wantsLearn = (json["wantsLearn"] as? Bool) ?? false
        state.wantsInject = (json["wantsInject"] as? Bool) ?? false
        if let rawAgents = json["pickedAgents"] as? [String] {
            let valid = Set(rawAgents.compactMap(AgentKind.init(rawValue:))).intersection(Set(offeredAgents))
            state.pickedAgents = valid
        }
        state.antigravityGlobal = (json["antigravityGlobal"] as? Bool) ?? false
        if let rawExcluded = json["excludedProjects"] as? [String] {
            state.excludedProjects = Set(rawExcluded.filter { !$0.isEmpty })
        }
        state.consentAnswered = (json["consentAnswered"] as? Bool) ?? false
        if let days = json["retentionDays"] as? Int, [30, 90, 180, 365].contains(days) {
            state.retentionDays = days
        }
        return state
    }

    /// Reads the current `config.json` state at launch (without refreshing hooks twice; launch runs `refreshForThisMac` next).
    @MainActor
    static func syncAtLaunch(root: URL = defaultRootURL()) {
        AgentHooks.setMemoryState(readState(at: root), refresh: false)
    }

    /// Canonicalizes a project or working-directory path to match `CoralMemoryCore.MemoryPaths.canonicalProjectPath`:
    /// expands `~`, resolves symlinks, walks up to the git repo or worktree main root, resolves symlinks again,
    /// and strips trailing slashes.
    static func canonicalProjectPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let absPath = expanded.hasPrefix("/")
            ? expanded
            : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
        let symlinkResolved = URL(fileURLWithPath: absPath).resolvingSymlinksInPath().standardizedFileURL.path
        let repoResolved = ProjectRoot.resolve(for: symlinkResolved)
        var finalPath = URL(fileURLWithPath: repoResolved).resolvingSymlinksInPath().standardizedFileURL.path
        while finalPath.count > 1, finalPath.hasSuffix("/") {
            finalPath.removeLast()
        }
        return finalPath
    }

    /// Reloads `config.json`, updates `AgentHooks.memoryState` (when operating on the active root outside XCTest),
    /// refreshes launcher/hook files, and notifies observers.
    @MainActor
    static func reloadAndRefresh(root: URL = defaultRootURL()) async -> State {
        let state = readState(at: root)
        let isActiveRoot = root.standardizedFileURL.path == defaultRootURL().standardizedFileURL.path
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isActiveRoot && !isRunningTests {
            let changedState = AgentHooks.setMemoryState(state, refresh: false)
            if changedState {
                await AgentHooks.refreshForThisMac()
            } else if !state.attaches(to: .antigravity) {
                try? AgentHooks.default.removeAntigravityMemory()
            }
        }
        NotificationCenter.default.post(name: changed, object: root)
        return state
    }

    /// Minimal scrubbed environment for invoking `coral-memory ctl` or `coral-memory hook`.
    static func commandEnvironment(
        devTag: String? = AgentGuard.devTag,
        extra: [String: String] = [:]
    ) -> [String: String] {
        var env = ConnectionsReader.cliEnvironment()
        let inherited = ProcessInfo.processInfo.environment
        for key in [
            "CLAUDE_CONFIG_DIR",
            "CODEX_HOME",
            "COPILOT_HOME",
            "PI_CODING_AGENT_DIR",
            "PI_CODING_AGENT_SESSION_DIR",
            "XDG_DATA_HOME",
            "CLAUDE_CODE_USE_BEDROCK",
            "CLAUDE_CODE_USE_VERTEX",
            "CLAUDE_CODE_USE_FOUNDRY",
            "ANTHROPIC_VERTEX_PROJECT_ID",
            "CLOUD_ML_REGION",
            "AWS_REGION",
            "AWS_DEFAULT_REGION",
            "AWS_PROFILE",
            "GOOGLE_CLOUD_PROJECT",
            "GOOGLE_CLOUD_QUOTA_PROJECT",
        ] {
            if let value = inherited[key], !value.isEmpty {
                env[key] = value
            }
        }
        if let tag = devTag, DevBuild.isValidTag(tag) {
            env["CORAL_DEV_TAG"] = tag
        }
        for (k, v) in extra {
            env[k] = v
        }
        return env
    }

    private static let mutatingControlSubcommands: Set<String> = [
        "set-config", "delete-all", "forget-project",
    ]

    /// Runs `coral-memory ctl <args>` off the main actor and returns raw JSON stdout on exit 0.
    static func runControl(
        _ args: [String],
        stdin: Data? = nil,
        root: URL = defaultRootURL(),
        binary: URL? = nil,
        timeout: Double = 30
    ) async -> Result<Data, ControlError> {
        guard let resolvedBinary = binary ?? locateBinary(),
              let executable = AgentAsk.runnable(resolvedBinary.path) else {
            return .failure(.binaryUnavailable)
        }
        // Always append `--root` at the end (`MemoryControlService` reads the last `--root` flag), preventing
        // user-supplied option values such as `--query --root=...` from suppressing `--root` binding.
        let fullArgs = [executable, "ctl"] + args + ["--root", root.path]
        let env = commandEnvironment()
        let output: CommandSpawn.Output? = await Task.detached(priority: .userInitiated) {
            var limits = CommandSpawn.Limits()
            limits.seconds = timeout
            limits.outputBytes = 4 * 1024 * 1024
            limits.errorBytes = 64 * 1024
            return CommandSpawn.run(
                executable: executable,
                argv: fullArgs,
                directory: "/",
                environment: env,
                input: stdin ?? Data(),
                limits: limits
            )
        }.value

        guard let output else { return .failure(.spawnFailed) }
        switch output.end {
        case .timedOut:
            return .failure(.timedOut)
        case .cancelled, .signaled, .tooLarge:
            return .failure(.spawnFailed)
        case .exited(let status):
            if let sub = args.first, mutatingControlSubcommands.contains(sub), status == 0 {
                _ = await reloadAndRefresh(root: root)
            }
            guard status == 0 else {
                let errText = extractControlError(stdout: output.stdout, stderr: output.stderr)
                return .failure(.nonZeroExit(status: status, message: errText))
            }
            return .success(output.stdout)
        }
    }

    private static func extractControlError(stdout: Data, stderr: Data) -> String {
        if let obj = (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any],
           let err = obj["error"] as? String, !err.isEmpty {
            return err
        }
        return String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Antigravity (`agy`) has no native `SessionEnd` hook; when an `agy` tab exits (`e.state == .gone`),
    /// flush its conversation asynchronously through `coral-memory hook --agent antigravity --event SessionEnd`.
    static func flushAntigravitySessionEnd(
        conversationID: String?,
        cwd: String?,
        tab: String,
        root: URL = defaultRootURL(),
        binary: URL? = nil
    ) {
        guard let conversationID, AgentSessionEvent.isValidID(conversationID) else { return }
        guard AgentHooks.memoryState.learns(from: .antigravity) else { return }
        guard let resolvedBinary = binary ?? locateBinary(),
              let executable = AgentAsk.runnable(resolvedBinary.path) else { return }

        var payload: [String: Any] = [
            "hookEventName": "SessionEnd",
            "conversationId": conversationID,
        ]
        if let cwd, !cwd.isEmpty {
            payload["cwd"] = cwd
        }
        guard let input = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let argv = [executable, "hook", "--agent", "antigravity", "--event", "SessionEnd", "--root", root.path]
        let env = commandEnvironment(extra: ["CORAL_TERMINAL_TAB": tab])

        Task.detached(priority: .utility) {
            var limits = CommandSpawn.Limits()
            limits.seconds = 5
            limits.outputBytes = 64 * 1024
            limits.errorBytes = 16 * 1024
            _ = CommandSpawn.run(
                executable: executable,
                argv: argv,
                directory: "/",
                environment: env,
                input: input,
                limits: limits
            )
        }
    }
}
#endif
