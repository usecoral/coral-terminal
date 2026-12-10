import Foundation
import Observation

/// The pull request a started tab's agent opened (docs/41 §4, "PR pill, live"): read from the tail of its own
/// transcript when its turn ends, with no network and no new consent. Cached per tab; tab ids are unique, so one
/// shared cache serves every window.
@MainActor
@Observable
final class StartedPR {
    static let shared = StartedPR()

    /// The number found, by tab id.
    private(set) var numbers: [String: Int] = [:]
    /// The file and its size when last read, so an unchanged file isn't read again.
    @ObservationIgnored private var read: [String: (path: String, size: Int)] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    /// Only the end of a transcript is read: a `gh pr create` result sits near the turn's end.
    nonisolated static let tailBytes = 256 << 10

    func number(for tab: String) -> Int? { numbers[tab] }

    /// Samples and tests: set or clear a tab's number by hand.
    func set(_ number: Int?, for tab: String) {
        if numbers[tab] != number { numbers[tab] = number }
    }

    /// The tab closed.
    func forget(_ tab: String) {
        numbers[tab] = nil
        read[tab] = nil
    }

    /// The tab's turn ended (or it showed while at rest): its transcript's tail is read off the main thread. A number
    /// found stays until a later read finds another.
    func turnEnded(_ tab: String, path: String?) {
        guard let path, !reading.contains(tab) else { return }
        reading.insert(tab)
        let last = read[tab]
        Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .utility) { () -> (size: Int, number: Int?)? in
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                guard let size = (attributes?[.size] as? NSNumber)?.intValue else { return nil }
                if let last, last.path == path, last.size == size { return (size, nil) }
                return (size, Self.number(inTailOf: path))
            }.value
            guard let self else { return }
            self.reading.remove(tab)
            guard let found else { return }
            self.read[tab] = (path, found.size)
            if let number = found.number { self.set(number, for: tab) }
        }
    }

    /// The last GitHub pull request number in the last `limit` bytes of the file at `path`.
    nonisolated static func number(inTailOf path: String, limit: Int = tailBytes) -> Int? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(limit) ? end - UInt64(limit) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        return PRLink.last(in: String(decoding: data, as: UTF8.self))?.number
    }
}

/// What the window remembers about started tabs while it runs: when it first saw each one start (for the hover
/// card's "4 min ago" and the row's slide-in), and its lead's name, so a tab whose lead closed can still say who
/// started it. Tabs that were there when the window first looked have no time: their start wasn't seen.
@MainActor
@Observable
final class StartedLog {
    static let shared = StartedLog()

    private(set) var seen: [String: Date] = [:]
    @ObservationIgnored private(set) var leadNames: [String: String] = [:]
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var looked = false

    /// How long a new row keeps its blue tint.
    static let fresh: TimeInterval = 1.5

    /// Every tab in the window, after each change.
    func note(_ tabs: [TabItem], now: Date = Date()) {
        let ids = Set(tabs.map(\.id))
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for tab in tabs where tab.startedBy != nil {
            if let lead = tab.startedBy.flatMap({ byID[$0] }) { leadNames[tab.id] = lead.agentName }
            if looked, !known.contains(tab.id), seen[tab.id] == nil { seen[tab.id] = now }
        }
        known.formUnion(ids)
        looked = true
    }

    /// The tab started within the last `fresh` seconds, or is drawn for the first time before `note` heard of it (a
    /// row's insert is drawn before the change that adds it is noted).
    func isFresh(_ tab: String, startedBy: String?, now: Date = Date()) -> Bool {
        guard startedBy != nil else { return false }
        guard let at = seen[tab] else { return looked && !known.contains(tab) }
        return now.timeIntervalSince(at) < Self.fresh
    }
}
