import Foundation
import Observation

/// The model each agent last started with, per project folder and overall, and which agent started last, so
/// quick starts and the composer reuse them. Small and not secret: UserDefaults, one JSON value under
/// "lastStarts".
@MainActor @Observable
final class LastStarts {
    static let shared = LastStarts()

    /// What one agent kind last started with. `model` nil is Default.
    struct Pick: Codable, Equatable, Sendable {
        var model: String?
    }

    /// Everything saved: the overall picks, and each project folder's, keyed by `AgentKind.rawValue`.
    struct Saved: Codable, Equatable, Sendable {
        var overall: [String: Pick] = [:]
        var projects: [String: [String: Pick]] = [:]
    }

    static let key = "lastStarts"
    /// The most project folders kept; past it the ones started longest ago go.
    static let projectLimit = 200

    private(set) var saved: Saved
    /// The agent kind started most recently, anywhere: the composer opens on it.
    private(set) var lastKind: AgentKind?
    @ObservationIgnored private let defaults: UserDefaults
    /// Project folders, the one started in last at the end, so the oldest go first past the limit.
    @ObservationIgnored private var order: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        saved = loaded?.saved ?? Saved()
        order = (loaded?.order ?? []).filter { loaded?.saved.projects[$0] != nil }
        lastKind = loaded?.lastKind.flatMap(AgentKind.init(rawValue:))
    }

    /// model nil = Default. projectFolder nil (a sample project): only the overall pick changes. `started` false: a
    /// model picked for new chats, so the composer still opens on the agent started last.
    func record(kind: AgentKind, model: String?, started: Bool = true, projectFolder: String?) {
        guard kind != .shell else { return }
        var next = saved
        next.overall[kind.rawValue] = Pick(model: model)
        if let projectFolder {
            next.projects[projectFolder, default: [:]][kind.rawValue] = Pick(model: model)
            order.removeAll { $0 == projectFolder }
            order.append(projectFolder)
            while order.count > Self.projectLimit { next.projects[order.removeFirst()] = nil }
        }
        if next != saved { saved = next }
        if started, lastKind != kind { lastKind = kind }
        if let data = try? JSONEncoder().encode(Stored(saved: saved, order: order, lastKind: lastKind?.rawValue)) {
            defaults.set(data, forKey: Self.key)
        }
    }

    /// The pick for this project, else the overall one, else nil (never started). `here` says which.
    func pick(kind: AgentKind, projectFolder: String?) -> (model: String?, here: Bool)? {
        if let projectFolder, let here = saved.projects[projectFolder]?[kind.rawValue] { return (here.model, true) }
        return saved.overall[kind.rawValue].map { ($0.model, false) }
    }

    /// What goes in UserDefaults.
    private struct Stored: Codable {
        var saved: Saved
        var order: [String]
        /// Missing in values saved before it was kept.
        var lastKind: String?
    }
}
