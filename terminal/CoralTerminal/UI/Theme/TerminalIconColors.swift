import SwiftUI

extension Palette {
    /// Coral Terminal's own icon (`TerminalIconMark`) and the first run's intro. The icon's black tile and white dots
    /// are the same in Light and Dark, as in the Dock; only the intro's loose dot-text follows the appearance.
    enum TerminalIcon {
        static let tile = Color(rgb: RGB(hex: 0x000000))
        static let dot = Color(rgb: RGB(hex: 0xFFFFFF))
        /// The intro's dot-text and loose dots in Light, before the tile grows behind them.
        static let lightInk = Color(rgb: RGB(hex: 0x1A1A1C))
    }
}
