import Foundation
import Observation

/// The agents on this Mac and the models each offers, for the start card. Read in the background; a refresh
/// sooner than 10 minutes after the last one is skipped unless forced.
@MainActor @Observable
final class AgentCatalog {
    /// Seams so tests and the sample never run a real CLI.
    struct Readers: Sendable {
        var find: @Sendable () async -> [InstalledAgent]
        /// Each kind's list; a kind missing from the result failed or offers nothing.
        var models: @Sendable (_ installed: [InstalledAgent]) async -> [AgentKind: ModelList]

        /// This Mac: the agents found in the user's real home and on the login PATH, and each one's own list,
        /// read concurrently.
        static let live = Readers(
            find: {
                let home = FileManager.default.homeDirectoryForCurrentUser
                let found = await InstalledAgents.find(home: home, loginPATH: await InstalledAgents.loginPATH())
                PiFolders.setLoginEnvironment(await InstalledAgents.loginEnvironment())
                return found
            },
            models: { installed in
                let home = FileManager.default.homeDirectoryForCurrentUser
                let environment = ProcessInfo.processInfo.environment
                return await withTaskGroup(of: ModelList?.self) { group in
                    for agent in installed {
                        switch agent.kind {
                        case .claudeCode:
                            group.addTask {
                                await AgentModelLists.readClaude(executable: agent.executable,
                                                                 loginPATH: await InstalledAgents.loginPATH())
                            }
                        case .codex:
                            group.addTask { AgentModelLists.readCodex(home: home, environment: environment) }
                        case .openCode:
                            group.addTask {
                                await AgentModelLists.readOpenCode(executable: agent.executable, home: home,
                                                                   environment: environment)
                            }
                        case .antigravity:
                            group.addTask { await AgentModelLists.readAntigravity(executable: agent.executable, home: home) }
                        case .pi:
                            group.addTask {
                                await AgentModelLists.readPi(executable: agent.executable,
                                                             loginPATH: await InstalledAgents.loginPATH(),
                                                             environment: PiFolders.environment())
                            }
                        case .copilot, .shell:
                            break
                        }
                    }
                    var out: [AgentKind: ModelList] = [:]
                    for await list in group { if let list { out[list.kind] = list } }
                    return out
                }
            })

        /// Claude Code, Codex and OpenCode with short lists; Copilot missing. Nothing runs.
        static let sample = Readers(
            find: { AgentCatalog.sampleAgents },
            models: { installed in
                let kinds = Set(installed.map(\.kind))
                return AgentCatalog.sampleModels.filter { kinds.contains($0.key) }
            })
    }

    /// Debug builds launched with `-SampleAgents 1` use the sample, else this Mac.
    static let shared = AgentCatalog(readers: launchesSample ? .sample : .live)

    /// True only in debug builds started with `-SampleAgents 1`.
    static var launchesSample: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleAgents") == 1
        #else
        false
        #endif
    }

    /// A refresh sooner than this after the last one is skipped, unless forced.
    static let refreshInterval: TimeInterval = 10 * 60

    /// In `InstalledAgents.kinds` order.
    private(set) var installed: [InstalledAgent] = []
    private(set) var models: [AgentKind: ModelList] = [:]
    /// True once the first refresh has ended.
    private(set) var hasLoaded = false

    @ObservationIgnored private let readers: Readers
    @ObservationIgnored private var lastRefresh: Date?
    /// Counts refreshes, so one that ends after a newer one began can't overwrite it.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(readers: Readers) {
        self.readers = readers
    }

    /// Kinds Coral can start that aren't on this Mac, in menu order.
    var missing: [AgentKind] {
        InstalledAgents.kinds.filter { kind in !installed.contains { $0.kind == kind } }
    }

    func installed(_ kind: AgentKind) -> InstalledAgent? {
        installed.first { $0.kind == kind }
    }

    /// Re-reads the agents and their models unless the last refresh began under 10 minutes ago (`force` skips
    /// that). A failed model read keeps that kind's previous list. When refreshes overlap, the newer one wins.
    func refresh(force: Bool = false) {
        let now = Date()
        if !force, let lastRefresh, now.timeIntervalSince(lastRefresh) < Self.refreshInterval { return }
        lastRefresh = now
        generation += 1
        let current = generation
        let readers = readers
        refreshTask = Task { [weak self] in
            let found = await readers.find()
            let lists = await readers.models(found)
            guard let self, self.generation == current else { return }
            self.apply(found, lists)
        }
    }

    /// `refresh(force: true)`, awaited: for tests and for Try again, which looks for the executable again.
    func refreshNow() async {
        refresh(force: true)
        await refreshTask?.value
    }

    private func apply(_ found: [InstalledAgent], _ lists: [AgentKind: ModelList]) {
        var byKind: [AgentKind: InstalledAgent] = [:]
        for agent in found where agent.kind != .shell && byKind[agent.kind] == nil { byKind[agent.kind] = agent }
        let next = InstalledAgents.kinds.compactMap { byKind[$0] }
        var nextModels: [AgentKind: ModelList] = [:]
        for agent in next {
            if let list = lists[agent.kind] ?? models[agent.kind] { nextModels[agent.kind] = list }
        }
        if next != installed { installed = next }
        if nextModels != models { models = nextModels }
        hasLoaded = true
    }

    // MARK: Sample

    nonisolated static let sampleAgents = [
        InstalledAgent(kind: .claudeCode, executable: URL(fileURLWithPath: "/Users/x/.local/bin/claude"),
                       version: "2.1.311"),
        InstalledAgent(kind: .codex, executable: URL(fileURLWithPath: "/opt/homebrew/bin/codex"), version: "0.162.0"),
        InstalledAgent(kind: .openCode, executable: URL(fileURLWithPath: "/Users/x/.opencode/bin/opencode"),
                       version: "1.2.4"),
    ]

    nonisolated static let sampleModels: [AgentKind: ModelList] = [
        .claudeCode: ModelList(kind: .claudeCode, defaultName: "Opus", options: [
            ModelOption(id: "opus", name: "Opus", detail: "For complex work"),
            ModelOption(id: "sonnet", name: "Sonnet", detail: "Fast, for everyday tasks"),
            ModelOption(id: "haiku", name: "Haiku", detail: "Fastest, for quick answers"),
        ]),
        .codex: ModelList(kind: .codex, defaultName: "GPT-6", options: [
            ModelOption(id: "gpt-6", name: "GPT-6", detail: "Frontier coding model"),
            ModelOption(id: "gpt-6-mini", name: "GPT-6 Mini", detail: "Smaller and faster"),
        ]),
        .openCode: ModelList(kind: .openCode, defaultName: nil, options: [
            ModelOption(id: "anthropic/claude-sonnet-5", name: "claude-sonnet-5", detail: "anthropic"),
            ModelOption(id: "openai/gpt-6", name: "gpt-6", detail: "openai", more: true),
        ]),
    ]
}
