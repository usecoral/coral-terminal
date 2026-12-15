import AppKit
import SwiftUI

/// The preview's and Screenshot's own colors (T5.21), kept with the theme so views never write one in place.
/// Their cards are always dark (`Theme.toast`), so their lines and fills are white at an opacity; the phone is drawn
/// as a phone is, whatever the theme; and what is drawn on a picture is one red that reads on light and dark pages.
enum PreviewPalette {
    // MARK: Dark cards (the ask, the draw bar, the clip, the pill)

    /// White at `opacity`, for lines and fills on a dark card.
    static func onCard(_ opacity: Double) -> Color { Color.white.opacity(opacity) }

    // MARK: The phone (LP11)

    static let phoneBody = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let phoneEdge = Color.white.opacity(0.14)
    static let phoneShadow = Color.black.opacity(0.45)
    static let phoneSpeaker = Color.white.opacity(0.18)
    static let phoneButton = Color.white.opacity(0.22)
    /// The screen behind the page, and the status bar's words on it.
    static let phoneScreen = Color.white
    static let phoneInk = Color.black
    static let phoneCamera = Color.black
    static let phoneHomeBar = Color(white: 0.1)

    // MARK: Pictures

    /// What every tool draws with on a picture: reads on light and dark pages.
    static let ink = NSColor(srgbRed: 0.96, green: 0.26, blue: 0.24, alpha: 1)
    /// The halo behind words drawn on a picture.
    static let inkHalo = NSColor.white.withAlphaComponent(0.9)
    /// A clip's frame around a picture that doesn't fill it.
    static let letterbox = CGColor(gray: 0, alpha: 1)

    // MARK: Screenshot's overlay (LP8), drawn over any app

    static let overlayDim = NSColor.black.withAlphaComponent(0.35)
    static let overlayWindow = NSColor.controlAccentColor.withAlphaComponent(0.22)
    static let overlayLine = NSColor.white
    static let overlayText = NSColor.white
    static let overlayTextSoft = NSColor.white.withAlphaComponent(0.62)
    static let overlayTextHint = NSColor.white.withAlphaComponent(0.7)
    static let overlayChip = NSColor(white: 0.08, alpha: 0.85)
    static let overlayCard = NSColor(white: 0.1, alpha: 0.88)
    static let overlayCardEdge = NSColor.white.withAlphaComponent(0.12)
    static let overlayKey = NSColor.white.withAlphaComponent(0.14)

    // MARK: Renders only (`-SamplePreviewDraw`)

    static let samplePage = Color.white
    static let sampleButton = Color(red: 0.31, green: 0.27, blue: 0.9)
    static let samplePicture = NSColor.white
}
