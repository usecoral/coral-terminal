import CoralParts
import Foundation

/// Snooze (AS9, Figma SZ1): put a tab away until a time. The times are fixed in v1, in the Mac's own time zone.
enum SnoozePreset: String, CaseIterable, Sendable {
    case hour, tonight, tomorrow, nextWeek, usageReset, indefinitely, custom

    var title: String {
        switch self {
        case .hour: "1 hour"
        case .tonight: "Tonight"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next week"
        case .usageReset: "Until usage resets"
        case .indefinitely: "Until I wake it"
        case .custom: "Custom…"
        }
    }

    /// When the preset wakes the tab, from `now`. Nil: the preset isn't offered now (Tonight after 5 PM, a usage reset
    /// with no limit at 0) or picks its own time (Custom).
    func date(now: Date, calendar: Calendar = .current, usageReset: Date? = nil) -> Date? {
        switch self {
        case .hour:
            return now.addingTimeInterval(3600)
        case .tonight:
            // An hour before is too close to be worth it: the row goes at 5 PM.
            guard calendar.component(.hour, from: now) < 17 else { return nil }
            return calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now)
        case .tomorrow:
            guard let next = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: next)
        case .nextWeek:
            // The next Monday after today, at 9:00 (on a Monday, the one a week on).
            let start = calendar.startOfDay(for: now)
            guard let monday = calendar.nextDate(after: start, matching: DateComponents(weekday: 2),
                                                 matchingPolicy: .nextTime) else { return nil }
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: monday)
        case .usageReset:
            guard let usageReset, usageReset > now else { return nil }
            return usageReset
        case .indefinitely:
            return .distantFuture
        case .custom:
            return nil
        }
    }

    /// The menu's rows now: each preset with its time (nil for Custom), the ones not offered left out.
    static func offered(now: Date, calendar: Calendar = .current, usageReset: Date? = nil) -> [(preset: SnoozePreset, date: Date?)] {
        allCases.compactMap { preset in
            if preset == .custom { return (preset, nil) }
            return preset.date(now: now, calendar: calendar, usageReset: usageReset).map { (preset, $0) }
        }
    }
}

/// Why a snoozed tab came back on its own: its time came, its agent needs you, or another agent sent it a message.
/// The row keeps an alarm clock for it until the tab is opened. Never saved.
enum SnoozeWake: Equatable, Sendable {
    case time, needsYou, message

    /// VoiceOver's words for the row's clock.
    var spoken: String {
        switch self {
        case .time: "Woke"
        case .needsYou: "Woke: needs you"
        case .message: "Woke: a message came"
        }
    }
}

/// Why a tab put itself away (AP2): the fold row's second line says it until the tab comes back. Never saved.
enum AutoAwayReason: Equatable, Sendable {
    case idle(days: Int)
    case prMerged

    var text: String {
        switch self {
        case .idle(let days): days == 1 ? "idle 1 day" : "idle \(days) days"
        case .prMerged: "PR merged"
        }
    }

    /// As saved in `tab.put_away_reason`: "idle:7", "pr".
    var saved: String {
        switch self {
        case .idle(let days): "idle:\(days)"
        case .prMerged: "pr"
        }
    }

    init?(saved: String) {
        if saved == "pr" { self = .prMerged; return }
        guard saved.hasPrefix("idle:"), let days = Int(saved.dropFirst(5)), days > 0 else { return nil }
        self = .idle(days: days)
    }
}

/// How a snooze's time reads: the fold row's countdown, the menu's time, the toast's and VoiceOver's words.
enum SnoozeText {
    /// "45m", "14h", "2d", "∞": under an hour in minutes, under a day in hours, else in days, each rounded up (T3's).
    static func left(until: Date, now: Date) -> String {
        if until == .distantFuture { return "∞" }
        let seconds = max(0, until.timeIntervalSince(now))
        if seconds < 3600 { return "\(max(1, Int((seconds / 60).rounded(.up))))m" }
        if seconds < 86_400 { return "\(Int((seconds / 3600).rounded(.up)))h" }
        return "\(Int((seconds / 86_400).rounded(.up)))d"
    }

    /// "45 minutes", "14 hours", "2 days": `left` as VoiceOver says it.
    static func spokenLeft(until: Date, now: Date) -> String {
        let short = left(until: until, now: now)
        guard let n = Int(short.dropLast()) else { return "" }
        let unit = switch short.last {
        case "m": n == 1 ? "minute" : "minutes"
        case "h": n == 1 ? "hour" : "hours"
        default: n == 1 ? "day" : "days"
        }
        return "\(n) \(unit)"
    }

    /// "9:00 AM" today, "Mon 9:00 AM" within a week, "Dec 24, 9:00 AM" later; "you wake it" for no time.
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if date == .distantFuture { return "you wake it" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
        }
        return date.formatted(.dateTime.month(.abbreviated).day()) + ", " + time
    }

    /// The toast: "Fix the badge snoozed until 9:00 AM", "Fix the badge snoozed until you wake it".
    static func toast(_ name: String, until: Date, now: Date, calendar: Calendar = .current) -> String {
        "\(name) snoozed until \(when(until, now: now, calendar: calendar))"
    }

    /// An ISO 8601 time with its zone, with or without fractional seconds (JavaScript's `toISOString`). Nil otherwise.
    static func isoDate(_ text: String) -> Date? {
        (try? Date(text, strategy: isoPlain)) ?? (try? Date(text, strategy: isoFractional))
    }

    private static let isoPlain = Date.ISO8601FormatStyle()
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// VoiceOver: "Snoozed until 9:00 AM, 14 hours left", "Snoozed until you wake it".
    static func spoken(until: Date, now: Date, calendar: Calendar = .current) -> String {
        if until == .distantFuture { return "Snoozed until you wake it" }
        return "Snoozed until \(when(until, now: now, calendar: calendar)), \(spokenLeft(until: until, now: now)) left"
    }
}

/// What the auto put away rules read of a tab's PR: its mark's state, if a mod marks it (`TabMarks`).
enum PRState: Equatable, Sendable {
    case open, merged

    /// The mod whose marks are pull requests: Coral's own GitHub mod.
    static let prMod = "github"

    /// A mark as a PR: only the GitHub mod's, Coral's own, whose label names a pull request ("#42"). Any other mod's
    /// mark (a test run, a deploy) says nothing of a PR. Nil when it isn't one.
    static func of(mod: String, bundled: Bool, state: ModMarks.State, label: String) -> PRState? {
        guard mod == prMod, bundled, StartedRows.marksPR(label) else { return nil }
        return state == .merged ? .merged : .open
    }
}

/// A tab's PR as the rules read it: which one (its mark's label, "#42") and its state. Only the same PR going from open
/// to merged is a change; another label is a new PR.
struct PRMark: Equatable, Sendable {
    let label: String
    let state: PRState

    /// The GitHub mod's own mark as a PR (`PRState.of`); nil for any other mark.
    static func of(mod: String, bundled: Bool, state: ModMarks.State, label: String) -> PRMark? {
        PRState.of(mod: mod, bundled: bundled, state: state, label: label).map { PRMark(label: label, state: $0) }
    }

    /// One PR, "#1", open or merged: what tests and the sample need.
    static let open = PRMark(label: "#1", state: .open)
    static let merged = PRMark(label: "#1", state: .merged)
}

/// The auto put away rules, from Settings › General › Tabs (AP1).
struct AutoAwayRules: Equatable, Sendable {
    /// Put away tabs idle this many days; nil never.
    var idleDays: Int?
    var whenPRMerges: Bool
    var keepOpenPR: Bool
}
