import Foundation

/// What Settings pages read about the data Coral Terminal keeps on this Mac (P0.1, `docs/36` §5), without naming
/// the database. `TerminalSettings` is the one implementation; changes go through `PrivacyActions`.
@MainActor
protocol StoredReading: AnyObject {
    /// Tabs in Recently closed, nil when the database can't be read.
    func closedTabCount() -> Int?
    /// Commands kept for suggestions (T1.9), nil when the database can't be read.
    func shellCommandCount() -> Int?
    /// When the newest daily or event snapshot of the app's file was made. Nil when there is none, or when this
    /// isn't the app's file (the in-memory stand-in, tests), so nothing reads the real folder for it.
    func newestSnapshot() -> Date?
    /// AS4: the projects whose yes for agents starting agents is kept, oldest first, each named as the database has
    /// it (nil for a project no longer in Coral).
    func agentStartGrants() -> [(project: String, name: String?, granted: Date)]
    /// LP13: the projects that let their agents use the preview, the same way.
    func previewGrants() -> [(project: String, name: String?, granted: Date)]
    #if MISSIONS
    /// MS3.8: the splits the person undid twice (Settings › Missions › What Coral learned), each with its project's name.
    func missionTasteRules() -> [(rule: MissionTaste.Rule, name: String?)]
    /// 4.0: the projects whose role files Settings › Missions › Roles reads, in sidebar order.
    func missionProjects() -> [(id: String, name: String, folder: String)]
    #endif
}

extension TerminalSettings: StoredReading {
    func closedTabCount() -> Int? { try? database?.closedTabCount() }

    func shellCommandCount() -> Int? { try? database?.shellCommandCount() }

    func agentStartGrants() -> [(project: String, name: String?, granted: Date)] {
        guard let database else { return [] }
        let names = Dictionary(((try? database.projects()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return database.grants().filter { $0.power == TerminalDatabase.agentStartsPower }
            .map { (project: $0.project, name: names[$0.project], granted: $0.granted) }
    }

    func previewGrants() -> [(project: String, name: String?, granted: Date)] {
        guard let database else { return [] }
        let names = Dictionary(((try? database.projects()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return database.grants().filter { $0.power == AgentActs.previewPower }
            .map { (project: $0.project, name: names[$0.project], granted: $0.granted) }
    }

    #if MISSIONS
    func missionTasteRules() -> [(rule: MissionTaste.Rule, name: String?)] {
        guard let database else { return [] }
        let names = Dictionary(((try? database.projects()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return ((try? database.tasteRules()) ?? []).map { (rule: $0, name: names[$0.project]) }
    }

    func missionProjects() -> [(id: String, name: String, folder: String)] {
        ((try? database?.projects()) ?? []).sorted { $0.position < $1.position }
            .map { (id: $0.id, name: $0.name, folder: $0.folder) }
    }
    #endif

    func newestSnapshot() -> Date? {
        let file = PrivacyActions.appFile
        guard database?.writer.path == file.path else { return nil }
        return TerminalDatabase.newestSnapshot(for: file)
    }
}
