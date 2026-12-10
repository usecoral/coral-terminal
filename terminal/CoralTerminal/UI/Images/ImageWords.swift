import Foundation

/// What Coral says about a pasted image (T5.7): on the terminal's card, in Quick Look's title and to VoiceOver.
/// Pure: the locale and time zone are given, so the words are tested.
enum ImageWords {
    /// "Image #1", or "Image" while the agent's number isn't known.
    nonisolated static func name(_ image: PastedImage) -> String {
        image.number.map { "Image #\($0)" } ?? "Image"
    }

    /// The card's head: "Image #1 · 1170 × 2532 · pasted 9:38".
    nonisolated static func header(_ image: PastedImage, locale: Locale = .current,
                                   timeZone: TimeZone = .current) -> String {
        let size = "\(Int(image.pixelSize.width)) × \(Int(image.pixelSize.height))"
        return "\(name(image)) · \(size) · pasted \(time(image.pastedAt, locale: locale, timeZone: timeZone))"
    }

    /// For VoiceOver: "Image 2, pasted 9:38, 1170 by 2532". No "#", which is read as "number" or "pound".
    nonisolated static func spoken(_ image: PastedImage, locale: Locale = .current,
                                   timeZone: TimeZone = .current) -> String {
        let name = image.number.map { "Image \($0)" } ?? "Image"
        let size = "\(Int(image.pixelSize.width)) by \(Int(image.pixelSize.height))"
        return "\(name), pasted \(time(image.pastedAt, locale: locale, timeZone: timeZone)), \(size)"
    }

    /// The time of day, short, as the person's region writes it: "9:38", "9:38 AM".
    nonisolated static func time(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = locale
        style.timeZone = timeZone
        return date.formatted(style)
    }
}
