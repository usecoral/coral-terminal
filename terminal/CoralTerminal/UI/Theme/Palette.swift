import Foundation

/// Colors that belong to things rather than to the look: project tiles and group tints (and the agents' logos, in
/// `PaletteLogo.swift`). They are the same in every token set, so a project keeps its color. Plain `RGB`s, no
/// SwiftUI, so the model's value types can use them.
enum Palette {
    /// New projects take these in turn.
    static let projects: [RGB] = [RGB(hex: 0xE5584A), RGB(hex: 0x2F6FD6), RGB(hex: 0x2E9E5B),
                                  RGB(hex: 0xAF52DE), RGB(hex: 0xFF9500), RGB(hex: 0x30B0C7)]

    /// Home's: neutral, as it is no project of the person's own.
    static let home = RGB(hex: 0x6E7079)

    /// A History row's kind (V1.2, Figma H2): its letter's tile.
    static func history(_ kind: PartHistory.Kind) -> RGB {
        switch kind {
        case .layout: group(.blue)!
        case .mod: group(.purple)!
        case .theme: group(.orange)!
        case .background: group(.teal)!
        case .font: group(.green)!
        case .keys: group(.pink)!
        case .coral: projects[0]
        case .several: home
        }
    }

    /// A group's color; none for `.none`.
    static func group(_ tint: GroupTint) -> RGB? {
        switch tint {
        case .none: nil
        case .purple: RGB(hex: 0xAF52DE)
        case .green: RGB(hex: 0x34C759)
        case .orange: RGB(hex: 0xFF9500)
        case .blue: RGB(hex: 0x0A84FF)
        case .pink: RGB(hex: 0xFF2D55)
        case .teal: RGB(hex: 0x30B0C7)
        case .red: RGB(hex: 0xFF3B30)
        }
    }
}
