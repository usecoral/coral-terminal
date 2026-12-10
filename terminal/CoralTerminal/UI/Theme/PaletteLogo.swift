import AppKit
import SwiftUI

extension Palette {
    /// The agents' icon colors (Figma "Agent marks · T2.7 · options", B).
    enum Logo {
        /// Claude's orange, as claude.ai shows its mark. The other agents' icons are black or white with the
        /// theme (their makers allow no other color), so they take the text color.
        static let claude = Color(rgb: RGB(hex: 0xD97757))
        /// Antigravity's own colors (`AntigravityLogo`: its blue and the hues of its wheel), as `0xRRGGBB` in sRGB.
        static func antigravity(_ rgb: UInt32) -> Color {
            Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
        }
    }
}

#if DEBUG
extension Palette {
    /// The small picture of `-SampleShare`'s sheet (`ShareSample`): a violet wash, one pixel at `x`, `y` of 68×44.
    static func samplePicture(x: Int, y: Int) -> NSColor {
        NSColor(calibratedRed: 0.35 + Double(x) / 200, green: 0.3, blue: 0.55 + Double(y) / 150, alpha: 1)
    }
}
#endif
