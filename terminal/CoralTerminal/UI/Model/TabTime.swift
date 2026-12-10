import Foundation

/// R.5: the small time at the end of an agent's row, from when what it counts began (`TabItem.since`). A working
/// agent's is how long its turn has run, a waiting one's how long it has waited for you, and a done one's when it
/// finished, which is a moment and so says "ago". Pure, so tests check it.
enum TabTime {
    /// "now" under a minute, then "9m", "2h", "3d"; a done agent's adds "ago" ("35m ago").
    static func text(_ status: AgentStatus, since: Date, now: Date) -> String {
        let short = short(now.timeIntervalSince(since))
        return status == .done && short != "now" ? "\(short) ago" : short
    }

    /// VoiceOver's words for it, after the row's own "working", "needs you" or "done": "for 9 minutes",
    /// "35 minutes ago".
    static func spoken(_ status: AgentStatus, since: Date, now: Date) -> String {
        let (count, unit) = whole(now.timeIntervalSince(since))
        guard let unit else { return status == .done ? "just now" : "for under a minute" }
        let length = "\(count) \(unit)\(count == 1 ? "" : "s")"
        return status == .done ? "\(length) ago" : "for \(length)"
    }

    /// When those words next change: the next whole minute, hour or day after `since`, later than `now`.
    static func nextChange(since: Date, now: Date) -> Date {
        let seconds = clamped(now.timeIntervalSince(since))
        let step: TimeInterval = seconds < 3600 ? 60 : seconds < 86_400 ? 3600 : 86_400
        return since.addingTimeInterval(((seconds / step).rounded(.down) + 1) * step)
    }

    /// Whole minutes from `since` to `now`, for putting the most recent first.
    static func minutes(since: Date, now: Date) -> Int {
        Int(clamped(now.timeIntervalSince(since)) / 60)
    }

    /// "now", "12m", "2h", "3d".
    static func short(_ seconds: TimeInterval) -> String {
        let (count, unit) = whole(seconds)
        return unit.map { "\(count)\($0.prefix(1))" } ?? "now"
    }

    /// Whole minutes up to an hour, whole hours up to a day, then whole days; no unit under a minute.
    private static func whole(_ seconds: TimeInterval) -> (Int, String?) {
        let seconds = clamped(seconds)
        switch seconds {
        case ..<60: return (0, nil)
        case ..<3600: return (Int(seconds / 60), "minute")
        case ..<86_400: return (Int(seconds / 3600), "hour")
        default: return (Int(seconds / 86_400), "day")
        }
    }

    /// Never negative (a moment ahead of the clock counts as now), never past what an `Int` of days can hold.
    private static func clamped(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return 0 }
        return min(max(0, seconds), 86_400 * 100_000)
    }
}
