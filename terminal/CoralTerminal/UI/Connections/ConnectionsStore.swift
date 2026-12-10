import Foundation
import Observation

/// One window's Connections checks (T6.5): the last report for each project, which checks run, and the
/// user's yes to reading this Mac (C4). The page, the top bar count and the inspector's "Can reach" read it.
@MainActor
@Observable
final class ConnectionsStore {
    enum Phase: Equatable { case idle, checking }

    /// Where the yes to C4 is kept.
    static let consentKey = "CoralTerminalConnectionsConsent"

    private(set) var source: any ConnectionsSource
    /// The user said yes to C4.
    private(set) var consented: Bool
    /// Each project's last finished check, by its expanded path.
    private var reports: [String: ConnectionsReport] = [:]
    /// Paths with a check running.
    private var running: Set<String> = []
    /// Bumped by `setSource`, so a check started on the old source drops its result.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let defaults: UserDefaults

    init(source: any ConnectionsSource, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        consented = defaults.bool(forKey: Self.consentKey)
    }

    /// The app's store, shared by every window on the app's defaults.
    static let app: ConnectionsStore = {
        let store = ConnectionsStore(source: defaultSource())
        #if DEBUG
        // `-SampleConnectionsAsk 1`: the first-time ask shows this run, the stored yes untouched.
        if LaunchArgument.integer("SampleConnectionsAsk") == 1 { store.askAgainThisRun() }
        #endif
        return store
    }()

    /// The source the app starts with: this Mac, or in Debug the sample with `-SampleConnections 1`.
    static func defaultSource() -> any ConnectionsSource {
        #if DEBUG
        if LaunchArgument.integer("SampleConnections") == 1 { return SampleConnections() }
        #endif
        return ConnectionsReader()
    }

    /// The user said yes to C4, or the source needs none.
    var mayCheck: Bool { !source.needsConsent || consented }

    /// Keeps the yes. The caller starts the check.
    func consent() {
        consented = true
        defaults.set(true, forKey: Self.consentKey)
    }

    /// The last finished check for a project path (absolute, `~` expanded), if any.
    func report(for path: String) -> ConnectionsReport? { reports[Self.expand(path)] }

    func phase(for path: String) -> Phase { running.contains(Self.expand(path)) ? .checking : .idle }

    /// Starts a check unless one runs for that path or it isn't allowed. `force`: even when a report exists
    /// (Check again). The last report stays while the new one runs.
    func check(_ path: String, force: Bool = false) {
        let path = Self.expand(path)
        guard mayCheck, !running.contains(path), force || reports[path] == nil else { return }
        running.insert(path)
        let source = source
        let generation = generation
        let started = Date()
        Task { [weak self] in
            // The source is nonisolated: the read runs off the main actor.
            let items = await source.check(projectPath: path)
            guard let self, self.generation == generation else { return }
            self.running.remove(path)
            self.reports[path] = ConnectionsReport(items: items, checkedAt: Date(), startedAt: started)
        }
    }

    /// Debug: switches between the sample and this Mac. Every report goes, and running checks are dropped.
    func setSource(_ source: any ConnectionsSource) {
        self.source = source
        generation += 1
        reports = [:]
        running = []
    }

    /// Debug (`-SampleConnectionsAsk 1`): C4 shows again for this run, without touching the stored yes.
    func askAgainThisRun() {
        consented = false
    }

    /// "~/x" to the home folder plus "/x"; other paths as they are.
    static func expand(_ path: String) -> String {
        if path == "~" { return NSHomeDirectory() }
        guard path.hasPrefix("~/") else { return path }
        return NSHomeDirectory() + path.dropFirst(1)
    }
}
