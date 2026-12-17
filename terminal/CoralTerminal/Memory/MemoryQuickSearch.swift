#if CORAL_MEMORY
import Foundation
import Observation

/// Live debounced search across Coral Memory notes (`MemoryStore` FTS5) and past sessions (`SessionIndex` FTS5)
/// for Terminal's `⌘K` and `⇧⌘F` search panel (`MEM5.2`).
/// When Memory is off or unconsented, spawns zero processes and touches zero bytes on disk.
@MainActor
@Observable
final class MemoryQuickSearch {
    struct NoteHit: Identifiable, Equatable, Hashable, Sendable {
        var id: String
        var path: String
        var cleanLine: String
        var projectLabel: String
    }

    struct PastSessionHit: Identifiable, Equatable, Hashable, Sendable {
        var id: String
        var agent: String
        var folder: String
        var projectLabel: String
        var summary: String
        var when: String
    }

    var root: URL
    var binary: URL?
    private(set) var matchedQuery: String = ""
    private(set) var notes: [NoteHit] = []
    private(set) var sessions: [PastSessionHit] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    init(root: URL = MemoryExtension.defaultRootURL(), binary: URL? = nil) {
        self.root = root
        self.binary = binary
    }

    func clear() {
        task?.cancel()
        task = nil
        generation &+= 1
        matchedQuery = ""
        notes = []
        sessions = []
    }

    func scheduleSearch(for rawQuery: String) {
        task?.cancel()
        task = nil
        generation &+= 1
        let gen = generation
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, shouldSearch else {
            matchedQuery = ""
            notes = []
            sessions = []
            return
        }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, self.generation == gen else { return }
            await self.performSearch(for: trimmed, expectedGeneration: gen)
        }
    }

    func performSearch(for rawQuery: String) async {
        task?.cancel()
        task = nil
        generation &+= 1
        let gen = generation
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, shouldSearch else {
            matchedQuery = ""
            notes = []
            sessions = []
            return
        }
        await performSearch(for: trimmed, expectedGeneration: gen)
    }

    private var shouldSearch: Bool {
        let isDefaultRoot = root.standardizedFileURL.path == MemoryExtension.defaultRootURL().standardizedFileURL.path
        if isDefaultRoot, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            return AgentHooks.memoryState.isActive
        }
        return MemoryExtension.readState(at: root).isActive
    }

    private func performSearch(for trimmed: String, expectedGeneration gen: UInt64) async {
        let previous = inFlightTask
        let work = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.generation == gen else { return }
            await self.runSearchQuery(for: trimmed, expectedGeneration: gen)
        }
        inFlightTask = work
        await work.value
    }

    private func runSearchQuery(for trimmed: String, expectedGeneration gen: UInt64) async {
        let res = await MemoryExtension.runControl(
            ["search", "--query", trimmed, "--scope", "all", "--limit", "6"],
            root: root,
            binary: binary,
            timeout: 8
        )
        guard gen == generation else { return }
        guard case .success(let data) = res,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            matchedQuery = ""
            notes = []
            sessions = []
            return
        }

        var parsedNotes: [NoteHit] = []
        for (idx, item) in ((obj["notes"] as? [[String: Any]]) ?? []).enumerated() {
            guard let path = item["path"] as? String,
                  let line = item["line"] as? String else { continue }
            var rawClean = ((item["cleanLine"] as? String) ?? line).trimmingCharacters(in: .whitespaces)
            if rawClean.hasPrefix("- ") || rawClean.hasPrefix("* ") {
                rawClean = String(rawClean.dropFirst(2))
            }
            let clean = MemoryPageModel.stripMetadataForDisplay(rawClean)
            guard !clean.isEmpty else { continue }
            parsedNotes.append(NoteHit(
                id: "\(idx):\(path):\(line)",
                path: path,
                cleanLine: clean,
                projectLabel: Self.projectLabel(forNotePath: path)
            ))
        }

        var parsedSessions: [PastSessionHit] = []
        for item in ((obj["sessions"] as? [[String: Any]]) ?? []) {
            guard let id = item["id"] as? String else { continue }
            let agent = Self.agentDisplayName((item["agent"] as? String) ?? "")
            let folder = (item["folder"] as? String) ?? ""
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let goal = (item["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let nowText = (item["now"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = [title, goal, nowText]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? "Session \(id.prefix(8))"
            let ts = (item["lastActiveAt"] as? Double) ?? 0
            let date = Date(timeIntervalSince1970: ts)
            let when = ts > 0
                ? date.formatted(.dateTime.month(.abbreviated).day())
                : "past"
            let proj = folder.isEmpty ? "Home" : URL(fileURLWithPath: folder).lastPathComponent
            parsedSessions.append(PastSessionHit(
                id: id,
                agent: agent,
                folder: folder,
                projectLabel: proj,
                summary: summary,
                when: when
            ))
        }

        matchedQuery = trimmed
        notes = parsedNotes
        sessions = parsedSessions
    }

    private static func projectLabel(forNotePath path: String) -> String {
        if path == "USER.md" { return "Every project \u{00B7} USER.md" }
        let parts = path.split(separator: "/")
        if parts.count >= 3, parts[0] == "projects" {
            let slug = String(parts[1])
            let file = parts.dropFirst(2).joined(separator: "/")
            return "\(slug) \u{00B7} \(file)"
        }
        return path
    }

    private static func agentDisplayName(_ raw: String) -> String {
        switch raw {
        case "claudeCode", "claude": "Claude Code"
        case "codex": "Codex"
        case "copilot": "Copilot"
        case "openCode", "opencode": "OpenCode"
        case "antigravity", "agy": "Antigravity"
        case "pi": "pi"
        default: raw.isEmpty ? "Agent" : raw
        }
    }
}
#endif
