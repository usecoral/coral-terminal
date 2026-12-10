import Foundation

/// The words of usage, shared by Coral's island and Coral Terminal's top bar: what's left, when it resets, when it runs
/// out, and how fresh it is.
public enum UsageFormat {
    /// "62% left"
    public static func percentText(_ percentLeft: Int) -> String { "\(percentLeft)% left" }

    /// When a limit resets, for the Usage tab: "in 2h 14m" within a day, else the weekday and time in the user's
    /// locale ("Thu 9:00", "Thu 9:00 AM"). Nil without a reset time or once it has passed.
    public static func resetText(_ resetsAt: Date?, now: Date, calendar: Calendar = .current,
                                 locale: Locale = .current) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let seconds = resetsAt.timeIntervalSince(now)
        guard seconds >= 24 * 3600 else {
            let minutes = max(1, Int((seconds / 60).rounded()))
            let h = minutes / 60, m = minutes % 60
            return "in " + (h == 0 ? "\(m)m" : m == 0 ? "\(h)h" : "\(h)h \(m)m")
        }
        return format(resetsAt, template: "EEEjmm", calendar: calendar, locale: locale)
    }

    /// The line under a limit: "Runs out in ~40m" / "Runs out in ~11h" within a day, else "Runs out Mon 23:00" (weekday
    /// and time in the user's locale, like `resetText`); "Lasts to reset" when it doesn't run out.
    public static func projectionText(_ projection: UsageProjection, now: Date, calendar: Calendar = .current,
                                      locale: Locale = .current) -> String {
        guard projection.runsOut else { return "Lasts to reset" }
        let seconds = max(0, projection.emptyAt.timeIntervalSince(now))
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "Runs out in ~\(minutes)m" }
        if seconds < 24 * 3600 { return "Runs out in ~\(max(1, Int((seconds / 3600).rounded())))h" }
        return "Runs out " + format(projection.emptyAt, template: "EEEjmm", calendar: calendar, locale: locale)
    }

    /// The pill's right ear: "resets Thu" a day or more away, else "resets in 2h" ("resets in 14m" under an hour).
    /// Nil without a reset time or once it has passed.
    public static func pillReset(_ resetsAt: Date?, now: Date, calendar: Calendar = .current,
                                 locale: Locale = .current) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let seconds = resetsAt.timeIntervalSince(now)
        if seconds >= 24 * 3600 { return "resets " + format(resetsAt, template: "EEE", calendar: calendar, locale: locale) }
        if seconds >= 3600 { return "resets in \(Int((seconds / 3600).rounded()))h" }
        return "resets in \(max(1, Int((seconds / 60).rounded())))m"
    }

    /// "Updated just now", "Updated 3 min ago", "Updated 2 h ago". Nil before the first fresh read.
    public static func updatedText(_ updatedAt: Date?, now: Date) -> String? {
        guard let updatedAt else { return nil }
        let s = max(0, Int(now.timeIntervalSince(updatedAt)))
        if s < 60 { return "Updated just now" }
        if s < 3600 { return "Updated \(s / 60) min ago" }
        if s < 86_400 { return "Updated \(s / 3600) h ago" }
        return "Updated \(s / 86_400) d ago"
    }

    private static func format(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }
}
