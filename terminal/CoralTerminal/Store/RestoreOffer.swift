import Foundation

/// "Restore agents?" (T4.2, screen 7): after the Mac restarted, the tabs whose shells and agents the restart ended,
/// offered back with a checkbox each. It stands until it is answered: a quit with the sheet open shows it again next
/// launch. A force quit or a crash ends nothing (the session host keeps every tab), so it never offers.
struct RestoreOffer: Codable, Equatable, Sendable {
    /// When the Mac started again.
    var restartAt: Date
    /// When it went down, from the login records; nil after a power loss or a panic.
    var downAt: Date?
    /// The tabs offered, in sidebar order (projects as listed, then each project's tabs).
    var tabs: [String]

    /// The moment the restart cut the agents off: the shutdown when it is known, else the boot.
    var cutAt: Date { downAt ?? restartAt }

    /// What this launch offers. `pending`: an offer shown before and not answered yet; it stands for the tabs still
    /// there and not running. Otherwise only a launch after a restart (`boot` later than the last launch) offers, and
    /// only tabs no host still runs: none survive a restart, so `alive` only guards a host that somehow did. The very
    /// first launch (no `lastLaunch`) offers nothing.
    static func decide(rows: WorkspaceRows, alive: Set<UUID>, boot: Date?, downAt: Date?, lastLaunch: Date?,
                       pending: RestoreOffer?) -> RestoreOffer? {
        let order = sidebarOrder(rows, alive: alive)
        if let pending {
            let still = Set(order)
            let tabs = pending.tabs.filter(still.contains)
            return tabs.isEmpty ? nil : RestoreOffer(restartAt: pending.restartAt, downAt: pending.downAt, tabs: tabs)
        }
        guard let boot, let lastLaunch, boot > lastLaunch, !order.isEmpty else { return nil }
        return RestoreOffer(restartAt: boot, downAt: downAt.flatMap { $0 < boot ? $0 : nil }, tabs: order)
    }

    /// Every saved tab of a known project that no host runs, projects in their order, tabs in theirs.
    static func sidebarOrder(_ rows: WorkspaceRows, alive: Set<UUID>) -> [String] {
        let projectOrder = Dictionary(rows.projects.enumerated().map { ($0.element.id, $0.offset) },
                                      uniquingKeysWith: { a, _ in a })
        var running: Set<String> = []
        for pane in rows.panes {
            if let session = pane.hostSession.flatMap(UUID.init(uuidString:)), alive.contains(session) {
                running.insert(pane.tabID)
            }
        }
        return rows.tabs
            .filter { projectOrder[$0.projectID] != nil && !running.contains($0.id) }
            .sorted { a, b in
                let pa = projectOrder[a.projectID]!, pb = projectOrder[b.projectID]!
                return pa != pb ? pa < pb : a.position < b.position
            }
            .map(\.id)
    }
}

/// Where a launch keeps what decides the offer: when the app last launched, the offer still waiting, and whether the
/// last run ended on its own (a force quit or crash didn't).
struct RestoreMemory {
    let defaults: UserDefaults

    static let lastLaunchKey = "CoralTerminalLastLaunch"
    static let pendingKey = "CoralTerminalRestorePending"
    static let runningKey = "CoralTerminalRunning"

    var lastLaunch: Date? { defaults.object(forKey: Self.lastLaunchKey) as? Date }

    var pending: RestoreOffer? {
        defaults.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(RestoreOffer.self, from: $0) }
    }

    /// True when the last run set it and never got to clear it: it ended without quitting (a force quit, a crash).
    var lastRunEndedUnexpectedly: Bool { defaults.bool(forKey: Self.runningKey) }

    /// This launch: noted before the offer is shown, so the next launch sees no restart unless there is another.
    func launched(at now: Date = Date(), offer: RestoreOffer?) {
        defaults.set(now, forKey: Self.lastLaunchKey)
        setPending(offer)
        defaults.set(true, forKey: Self.runningKey)
    }

    func setPending(_ offer: RestoreOffer?) {
        if let offer, let data = try? JSONEncoder().encode(offer) {
            defaults.set(data, forKey: Self.pendingKey)
        } else {
            defaults.removeObject(forKey: Self.pendingKey)
        }
    }

    /// The app quits on its own.
    func quitting() { defaults.set(false, forKey: Self.runningKey) }
}
