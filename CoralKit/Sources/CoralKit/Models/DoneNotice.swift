import Foundation

/// Mac → phone, only inside an Apple push: an agent finished its turn while the user was away from the Mac.
/// One per finished turn; `finishedAt` tells the turns of one agent apart.
public struct DoneNotice: Codable, Equatable, Sendable {
    public var sessionID: String
    public var finishedAt: Date
    /// The agent's task, as its row shows it.
    public var title: String
    /// "Claude Code · coral".
    public var subtitle: String
    /// Why the turn failed, what it did (the brief's done line or the agent's own summary), or "Finished".
    public var body: String
    /// Asks of a watched prompt still not done (M7 §1): the notification then offers Send it back. Nil or 0 for none,
    /// and from a Mac that doesn't send it.
    public var openAsks: Int?
    /// `AgentWatchSummary.startedAt` of that watch, for the Send it back answer.
    public var watchStartedAt: Date?

    /// Each text is cut to this many characters; `trimmed(toFit:)` then fits the whole to the push budget.
    public static let textLimit = 200

    public init(sessionID: String, finishedAt: Date, title: String, subtitle: String, body: String,
                openAsks: Int? = nil, watchStartedAt: Date? = nil) {
        func clip(_ s: String) -> String { s.count > Self.textLimit ? String(s.prefix(Self.textLimit - 1)) + "…" : s }
        self.sessionID = sessionID
        self.finishedAt = finishedAt
        self.title = clip(title)
        self.subtitle = clip(subtitle)
        self.body = clip(body)
        self.openAsks = openAsks
        self.watchStartedAt = watchStartedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        finishedAt = try c.value(.finishedAt, or: Date())
        title = try c.value(.title, or: "")
        subtitle = try c.value(.subtitle, or: "")
        body = try c.value(.body, or: "Finished")
        openAsks = try c.decodeIfPresent(Int.self, forKey: .openAsks)
        watchStartedAt = try c.decodeIfPresent(Date.self, forKey: .watchStartedAt)
    }

    /// A copy whose JSON is at most `bytes`: the body is cut first, then the subtitle, then the title, each to the
    /// longest whole-character prefix that fits, ending in "…". Nil if even empty texts don't fit.
    public func trimmed(toFit bytes: Int) -> DoneNotice? {
        var copy = self
        guard copy.size > bytes else { return copy }
        for field in [\DoneNotice.body, \.subtitle, \.title] {
            let whole = Array(self[keyPath: field])
            func cut(_ n: Int) -> String {
                String(whole.prefix(n)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            }
            // The longest prefix that fits, by binary search over 0..<whole.count.
            var fits = -1
            var low = 0
            var high = whole.count - 1
            while low <= high {
                let mid = (low + high) / 2
                copy[keyPath: field] = cut(mid)
                if copy.size <= bytes {
                    fits = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            if fits >= 0 {
                copy[keyPath: field] = cut(fits)
                return copy
            }
            copy[keyPath: field] = ""
            if copy.size <= bytes { return copy }
        }
        return nil
    }

    private var size: Int { (try? Wire.encoder().encode(self).count) ?? .max }
}
