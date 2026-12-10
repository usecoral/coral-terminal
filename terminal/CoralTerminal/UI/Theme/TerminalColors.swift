import AppKit
import SwiftUI

/// The terminal's colors, one set per appearance of Coral's own theme (one theme everywhere: Light gets a light
/// terminal, Dark a charcoal one). Written into the engine's settings file, so Ghostty draws with them; the pane behind
/// the grid uses the same background, so its edges never flash.
struct TerminalColors: Hashable, Sendable {
    let background: UInt32
    let foreground: UInt32
    let cursor: UInt32
    let selection: UInt32
    /// ANSI 0 to 15.
    let palette: [UInt32]

    /// Charcoal: Coral's own Dark since 2026-11-15, a soft near-black with warm white words, as people liked it in
    /// Warp's Phenomenon. The colors are Coral's own, each at least 4.5 to 1 on the background but the two blacks.
    static let dark = TerminalColors(
        background: 0x121212, foreground: 0xFAF9F6, cursor: 0xFAF9F6, selection: 0x3D3D3B,
        palette: [0x2C2C2B, 0xFF6B61, 0x6BD88A, 0xF5C451, 0x6FA8FF, 0xCC8CF4, 0x5AD6DE, 0xCFCFCA,
                  0x73736F, 0xFF8A80, 0x8AE6A6, 0xFFDA80, 0x93BDFF, 0xDCAAF8, 0x84E2E8, 0xFFFFFF])

    /// Black: the true black Dark Coral had before Charcoal, kept as Coral's second theme ("Black").
    static let black = TerminalColors(
        background: 0x000000, foreground: 0xEDEDEF, cursor: 0xEDEDEF, selection: 0x3A3A42,
        palette: [0x2E2E33, 0xFF5F57, 0x5AD27A, 0xF5C451, 0x5C9DFF, 0xC882F2, 0x4FD1D9, 0xC9C9CF,
                  0x6B6B73, 0xFF7B72, 0x7EE29A, 0xFFD978, 0x82B4FF, 0xD9A3F7, 0x7ADFE6, 0xFFFFFF])

    static let light = TerminalColors(
        background: 0xFFFFFF, foreground: 0x1D1D20, cursor: 0x1D1D20, selection: 0xD6E4FA,
        palette: [0x1D1D20, 0xC8312B, 0x1F7A35, 0x946000, 0x0B5FD3, 0x8A3FBF, 0x0E7480, 0x6E6E76,
                  0x6B6B73, 0xDA3B33, 0x268F42, 0xA86E00, 0x2F7AE5, 0x9E52D2, 0x15899A, 0x9A98A0])

    static func current(_ appearance: NSAppearance) -> TerminalColors {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    }

    /// The engine lines for these colors.
    var engineLines: [String] {
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        var lines = ["background = \(hex(background))", "foreground = \(hex(foreground))",
                     "cursor-color = \(hex(cursor))", "selection-background = \(hex(selection))",
                     "selection-foreground = \(hex(foreground))"]
        for (index, color) in palette.enumerated() { lines.append("palette = \(index)=\(hex(color))") }
        // Web addresses read as links all the time, in the theme's blue (Coral's patch 0008), as in Warp.
        if palette.count > 4 { lines.append("link-url-color = \(hex(palette[4]))") }
        return lines
    }

    /// One of these colors for SwiftUI: the tiles that draw a theme as a small terminal (`ThemeThumb`).
    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
