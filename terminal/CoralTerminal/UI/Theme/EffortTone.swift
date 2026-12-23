import SwiftUI

/// The effort word's colors and its line's (Figma EF1 to EF4), mixed as the word moves between levels: grey at the
/// least, coral as it grows, hot pink at the top.
struct EffortTone {
    private var r, g, b: Double

    private init(_ hex: UInt32) {
        let c = RGB(hex: hex)
        (r, g, b) = (c.r, c.g, c.b)
    }

    /// This one, `t` of the way to `other`.
    func to(_ other: EffortTone, _ t: Double) -> EffortTone {
        var tone = self
        tone.r += (other.r - r) * t
        tone.g += (other.g - g) * t
        tone.b += (other.b - b) * t
        return tone
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    // The word: reads on the message box in Light and Dark.
    static func least(_ dark: Bool) -> EffortTone { .init(dark ? 0x9A9AA3 : 0x706E77) }
    static func warm(_ dark: Bool) -> EffortTone { .init(dark ? 0xFF8F84 : 0xC2382C) }
    static func top(_ dark: Bool) -> EffortTone { .init(dark ? 0xFF78B5 : 0xCF1466) }

    // The line under it.
    static func track(_ dark: Bool) -> EffortTone { .init(dark ? 0x3A3A40 : 0xDCDCE0) }
    static let lineStart = EffortTone(0xFF6F61)
    static let lineTop = EffortTone(0xFF2F86)
    /// What runs along the line at the top level.
    static let glint = Color.white.opacity(0.85)
}
