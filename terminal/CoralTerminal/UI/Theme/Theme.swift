import AppKit
import os
import SwiftUI

/// Colors of the v2 look (Figma "Coral Terminal · v2 look", direction A "Studio" with B3's glass chrome). Every
/// token has a dark and a light value and follows the window's appearance: one theme everywhere. Three token sets:
/// Light, Dark and Increase Contrast, which gives text, status words and edges stronger values in both (docs/36
/// §9.3). Views use tokens only: `ThemeTokensTests` refuses the usual ways of writing a raw color in `UI/` outside
/// `UI/Theme`.
///
/// A token made with `token(_:)` has a name a layout's look can say (L7, docs/36 §10.9, `LookSlot`): it shows the
/// look's color wherever the environment holds one, and Coral's own everywhere else. The ask cards have colors of
/// their own (`AskStyle`) and follow no look.
enum Theme {
    // MARK: Text

    static let textPrimary = Color(LookToken(own: Color(nsColor: textPrimaryNS), slot: .text))
    /// Strong secondary: tab titles that aren't selected, chip labels.
    static let textStrong = token(.textStrong, contrast: (0x1D1D20, 0xF4F4F5))
    static let textSecondary = token(.textMuted, contrast: textSecondaryContrast)
    static let textTertiary = Color(LookToken(own: Color(nsColor: textTertiaryNS), slot: .textFaint))
    /// The agent's replies in the Chat face: a touch softer than primary for long reading.
    static let reply = token(.text, light: (0x26262B, 1), dark: (0xE4E4E7, 1), contrast: ((0x111113, 1), (0xF4F4F5, 1)))

    // MARK: Accent and status

    /// Coral, the one accent: New agent, send.
    static let coral = token(.accent)
    /// Coral as text (New agent's label), darker in light for contrast.
    static let coralText = token(.accentText, contrast: (0xB3261E, 0xFFB0A8))
    /// The mark of what needs the person. No look gives it another color.
    static let needs = Color(rgb: RGB(hex: 0xFFB224))
    static let working = token(.working)
    static let done = token(.done)
    /// Green as words ("done"): the diff's own green, which a look's `done` doesn't change, is `diffAdded`.
    static let doneText = token(.doneText, contrast: (0x0F5A26, 0x5BE374))
    /// Amber as text ("Claude 1 · needs you"): #FFB224 reads on dark only.
    static let needsText = dynamic(light: 0xB45309, dark: 0xFFB224, contrast: (0x8A3C00, 0xFFC95C))
    static let diffAdded = dynamic(light: 0x1A7F37, dark: 0x32D74B, contrast: (0x0F5A26, 0x5BE374))
    static let diffRemoved = dynamic(light: 0xCF222E, dark: 0xFF6961, contrast: (0xA40E26, 0xFF8A84))
    /// A turn that stopped on an error.
    static let failure = token(.error, contrast: (0xA40E26, 0xFF8A84))

    // MARK: Changes view (U.6)

    /// Added and removed rows of a diff, and the stronger tint behind just the characters that changed.
    static let diffAddedFill = dynamic(light: (0x2DA44E, 0.10), dark: (0x2EA043, 0.15))
    static let diffAddedWord = dynamic(light: (0x2DA44E, 0.28), dark: (0x2EA043, 0.42))
    static let diffRemovedFill = dynamic(light: (0xCF222E, 0.08), dark: (0xF85149, 0.14))
    static let diffRemovedWord = dynamic(light: (0xCF222E, 0.22), dark: (0xF85149, 0.40))
    /// A hunk's header row and the live banner: a faint blue.
    static let diffHunkFill = dynamic(light: (0x0A84FF, 0.06), dark: (0x0A84FF, 0.10))
    /// Blue as text ("2 new", the live banner): #0A84FF is too light on white.
    static let workingText = token(.workingText, contrast: (0x0050A8, 0x8CC8FF))
    /// The files column: the chrome's color, faint over the canvas.
    static let paneSide = token(.chrome, light: (0xF1F0ED, 0.6), dark: (0x0E0E10, 0.45), keepsAlpha: true)
    /// A note waiting for the next message: a blue wash with a blue hairline.
    static let noteWash = dynamic(light: (0x0A84FF, 0.09), dark: (0x0A84FF, 0.18))
    static let noteHairline = dynamic(light: (0x0A84FF, 0.28), dark: (0x0A84FF, 0.40),
                                      contrast: ((0x0064D2, 0.70), (0x5AB0FF, 0.75)))
    /// The dot of a group with no color.
    static let neutralDot = dynamic(light: (0x000000, 0.19), dark: (0xFFFFFF, 0.25),
                                    contrast: ((0x000000, 0.45), (0xFFFFFF, 0.55)))

    // MARK: Surfaces

    /// The window chrome behind the sidebar and around the cards (solid; glass on macOS 26 tints toward it).
    static let chrome = Color(LookToken(own: Color(nsColor: chromeNS), slot: .chrome))
    /// The tint laid over the glass. Set so the chrome lands where Apple's own macOS 26 sidebar does over a white
    /// page and over a dark desktop (measured: about #3E4242 and #222828 in dark): the desktop's color still shows,
    /// but a bright window behind no longer turns the sidebar grey (Figma "Glass sidebar on bright desktops").
    static let chromeGlassTint = token(.chrome, light: (0xF7F6F4, 0.80), dark: (0x0F0F13, 0.42), keepsAlpha: true)
    /// Faint text on the chrome: counts, ⌘ keys, section names, a row's second line. On glass it is a step
    /// stronger than `textTertiary`, so it keeps about 3:1 over a white page behind the window.
    static let chromeTertiary = ChromeTertiary()
    static let textTertiaryOnGlass = token(.textFaint, light: (0x86848C, 1), dark: (0x8A8A93, 1), contrast: ((0x55545B, 1), (0xB4B4BC, 1)))
    /// The canvas and the inspector card.
    static let canvas = token(.canvas)
    static let canvasHairline = token(.hairline, contrast: edge, keepsAlpha: true)
    /// Split tabs (T1.2, Figma C1): the open side's border, a step above the canvas hairline (the other side also dims,
    /// so focus never shows by the border alone); the dim over the side that waits; the pair's box in the sidebar.
    static let splitFocus = dynamic(light: (0x000000, 0.22), dark: (0xFFFFFF, 0.26), contrast: edge)
    static let splitDim = token(.canvas, light: (0xFFFFFF, 0.28), dark: (0x161618, 0.36), keepsAlpha: true)
    static let splitPair = dynamic(light: (0x000000, 0.035), dark: (0xFFFFFF, 0.045))
    /// Floating cards: the composer, the start card.
    static let card = token(.surface)
    static let cardHairline = token(.hairline, light: (0x000000, 0.08), dark: (0xFFFFFF, 0.09), contrast: edge, keepsAlpha: true)
    static let startHairline = token(.hairline, light: (0x000000, 0.09), dark: (0xFFFFFF, 0.10), contrast: edge, keepsAlpha: true)
    static let cardShadow = dynamic(light: (0x000000, 0.12), dark: (0x000000, 0.45))
    /// The shadow of a node of a layout that asks for one (L6: `"shadow": "sm" | "md" | "lg"`). Under every piece of
    /// the window, as all of a layout's paint is.
    static let paintShadowSmall = dynamic(light: (0x000000, 0.14), dark: (0x000000, 0.36))
    static let paintShadowMedium = dynamic(light: (0x000000, 0.18), dark: (0x000000, 0.44))
    static let paintShadowLarge = dynamic(light: (0x000000, 0.22), dark: (0x000000, 0.50))
    /// The darkest any of the three is, in any appearance: what the contrast of Coral's own words is measured with.
    static let paintShadowDarkest = 0.50
    /// A sidebar row picked up and dragged (U.5): a card a step lighter than the chrome under it.
    static let liftedRow = token(.raised, light: (0xFFFFFF, 1), dark: (0x2A2A2E, 1))
    /// A sheet that a person's own piece of Coral opens inside its own area (P2.3, Figma T1 to T4): its card, the
    /// purple that says whose it is (name pill, confirming button), its field and picker, and the dim over that
    /// area alone. The window's dim is the trust layer's (`scrim`), never this.
    static let sheetCard = token(.raised)
    static let yoursPill = dynamic(light: (0x7C5CFF, 0.12), dark: (0x9E80FF, 0.14))
    static let yoursText = dynamic(light: 0x5B3FD6, dark: 0xBCA8FF, contrast: (0x45299E, 0xD6C9FF))
    static let yoursButton = dynamic(light: (0x6B46E5, 1), dark: (0x9E80FF, 0.32), contrast: ((0x4A2BB8, 1), (0x9E80FF, 0.5)))
    static let onYoursButton = Color.white
    /// Files dragged over a mod's node that takes them (K7.1, docs/39 section 6): Coral's outline and tint over the
    /// node, and the pill naming the mod. The pill is darker than the outline so its white words read at 4.5:1.
    static let dropTint = dynamic(light: (0x0A84FF, 0.10), dark: (0x0A84FF, 0.16))
    static let dropOutline = dynamic(light: (0x0A84FF, 1), dark: (0x0A84FF, 1), contrast: ((0x0058C2, 1), (0x5EADFF, 1)))
    static let dropPill = dynamic(light: (0x0066D6, 1), dark: (0x0066D6, 1), contrast: ((0x004BA8, 1), (0x004BA8, 1)))
    static let onDropPill = Color.white
    static let sheetField = dynamic(light: (0x000000, 0.04), dark: (0x000000, 0.25))
    static let segmentTrack = dynamic(light: (0x000000, 0.05), dark: (0x000000, 0.30))
    static let segmentPicked = dynamic(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.16))
    static let areaDim = dynamic(light: (0x1D1D20, 0.18), dark: (0x0A0A0D, 0.50))
    /// A canvas a person pans and zooms (Figma T5): its wash, its dots, and Coral's own zoom control on it.
    static let canvasWash = dynamic(light: (0x000000, 0.025), dark: (0xFFFFFF, 0.03))
    static let canvasDot = dynamic(light: (0x000000, 0.12), dark: (0xFFFFFF, 0.09))
    static let canvasControl = token(.raised, light: (0xFFFFFF, 1), dark: (0x26262B, 1))
    static let startShadow = dynamic(light: (0x000000, 0.12), dark: (0x000000, 0.50))
    /// The 1pt light along a card's top edge (dark only).
    static let cardHighlight = dynamic(light: (0xFFFFFF, 0), dark: (0xFFFFFF, 0.06))
    /// The hover card: canvas fill on a deeper shadow.
    static let popoverHairline = token(.hairline, light: (0x000000, 0.08), dark: (0xFFFFFF, 0.09), contrast: edge, keepsAlpha: true)
    static let popoverShadow = dynamic(light: (0x000000, 0.14), dark: (0x000000, 0.50))
    static let toast = dynamic(light: 0x1D1D20, dark: 0x2A2A2E)
    static let toastShadow = Color.black.opacity(0.22)
    /// Under a pane that floats over the window (a mission's plan).
    static let paneShadow = Color.black.opacity(0.28)
    static let onToast = Color.white
    /// Coral on the toast's dark fill (its Undo).
    static let coralOnToast = Color(rgb: RGB(hex: 0xFF8F84))

    // MARK: Selected state (rows, segments, rail squares)

    static let selectedTop = dynamic(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.09))
    static let selectedBottom = dynamic(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.05))
    static let selectedHairline = dynamic(light: (0x000000, 0.06), dark: (0xFFFFFF, 0.09), contrast: edge)
    static let selectedShadow = dynamic(light: (0x000000, 0.08), dark: (0x000000, 0))

    // MARK: Buttons

    /// The primary button (Deny).
    static let primary = dynamic(light: 0x1D1D20, dark: 0xEDEDEF)
    static let onPrimary = dynamic(light: 0xFFFFFF, dark: 0x111113)
    static let keycapOnPrimary = dynamic(light: (0xFFFFFF, 0.20), dark: (0x000000, 0.12))
    /// New agent: a coral wash, top to bottom.
    static let coralWashTop = token(.accent, light: (0xFF6F61, 0.16), dark: (0xFF6F61, 0.30), keepsAlpha: true)
    static let coralWashBottom = token(.accent, light: (0xFF6F61, 0.09), dark: (0xFF6F61, 0.18), keepsAlpha: true)
    static let coralHairline = token(.accent, light: (0xFF6F61, 0.35), dark: (0xFF6F61, 0.45),
                                     contrast: ((0xE0483A, 0.80), (0xFF6F61, 0.85)), keepsAlpha: true)
    /// The needs-you pill.
    static let needsPill = Color(rgb: RGB(hex: 0xFFB224)).opacity(0.18)
    /// Text and marks on a coral or colored fill (a switch that is on, a filled button).
    static let onCoral = Color.white
    /// A switch's knob.
    static let knob = Color.white
    static let knobShadow = Color.black.opacity(0.2)
    /// The count on the rail's amber badge.
    static let onNeeds = Color.black.opacity(0.8)
    /// Coral drawn by AppKit (a blank's glow in the composer).
    static let coralNS = NSColor(srgbRed: 1, green: 0.435, blue: 0.38, alpha: 1)
    /// A group with no color in an AppKit menu (the start card's Group menu).
    static let noTintNS = NSColor.tertiaryLabelColor
    /// A saved prompt's text that doesn't parse, drawn by AppKit.
    static let invalidTextNS = NSColor.systemRed

    // MARK: Layers

    /// The trust layer's dim (docs/36 §11). Only `UI/Trust` uses it (`TrustLayerTests`).
    static let scrim = Color.black
    /// Masks: only the alpha counts, so the color is plain black.
    static let mask = Color.black
    /// The Secure Input badge on a terminal: a dark square with a light lock, in every theme.
    static let secureBadgeNS = NSColor.black.withAlphaComponent(0.45)
    static let onSecureBadgeNS = NSColor.white.withAlphaComponent(0.9)

    /// A wash over any surface: white at `a` in dark, black at about 0.75·a (at most 0.12) in light.
    /// A look's `overlay` gives the color; how strong each wash is stays Coral's.
    static func overlay(_ a: Double) -> Color {
        token(.overlay, light: (0x000000, min(0.75 * a, 0.12)), dark: (0xFFFFFF, a),
              contrast: ((0x000000, min(1.5 * 0.75 * a, 0.2)), (0xFFFFFF, min(1.5 * a, 0.3))), keepsAlpha: true)
    }

    /// A hairline: white at `a` in dark, black one point lower in light.
    static func hairline(_ a: Double) -> Color {
        // Three times stronger with Increase Contrast, never under `edge`: a hairline that steps up on hover
        // still steps.
        // A look's `hairline` gives the color; how strong each line is stays Coral's.
        token(.hairline, light: (0x000000, max(a - 0.01, 0.04)), dark: (0xFFFFFF, a),
              contrast: ((0x000000, min(max(3 * a, edge.light.1), 0.6)),
                         (0xFFFFFF, min(max(3 * a, edge.dark.1), 0.6))), keepsAlpha: true)
    }

    /// Edges in the Increase Contrast set: hairlines become lines you can see.
    nonisolated static let edge = (light: (UInt32(0x000000), 0.30), dark: (UInt32(0xFFFFFF), 0.35))

    /// A tab group's label on the strip (T2.8, Figma H1): its color at 18%, or a neutral wash with none. Stronger
    /// with Increase Contrast.
    static func groupWash(_ tint: GroupTint) -> Color {
        guard let rgb = tint.rgb else { return overlay(0.18) }
        return Color(rgb: rgb).opacity(increaseContrast ? 0.3 : 0.18)
    }

    /// The line under a group's tabs on the strip: its color, or the secondary text color with none.
    static func groupLine(_ tint: GroupTint) -> Color {
        tint.rgb.map { Color(rgb: $0).opacity(0.9) } ?? textSecondary
    }

    static func statusColor(_ status: AgentStatus) -> Color {
        switch status {
        case .needsYou: needs
        case .working: working
        case .done: done
        case .idle: neutralDot
        }
    }

    // MARK: AppKit (menus and the window draw with NSColor)

    static let textPrimaryNS = dynamicNS(light: (0x1D1D20, 1), dark: (0xEDEDEF, 1),
                                         contrast: ((0x000000, 1), (0xFFFFFF, 1)))
    static let textTertiaryNS = dynamicNS(light: (0x9A98A0, 1), dark: (0x6B6B73, 1),
                                          contrast: ((0x55545B, 1), (0xB4B4BC, 1)))
    static let chromeNS = dynamicNS(light: LookSlot.chrome.own.light, dark: LookSlot.chrome.own.dark)
    /// The canvas's color and the quieter words', for AppKit: Coral's own, whatever look a window shows.
    static let canvasNS = dynamicNS(light: LookSlot.canvas.own.light, dark: LookSlot.canvas.own.dark)
    static let textSecondaryNS = dynamicNS(light: LookSlot.textMuted.own.light, dark: LookSlot.textMuted.own.dark,
                                           contrast: ((textSecondaryContrast.0, 1), (textSecondaryContrast.1, 1)))
    nonisolated static let textSecondaryContrast = (UInt32(0x3F3E45), UInt32(0xD4D4D8))
    /// The terminal's background in each theme (`TerminalColors`), so the pane sits on the surface's own color
    /// and its edges never flash.
    static let terminalNS = dynamicNS(light: (TerminalColors.light.background, 1), dark: (TerminalColors.dark.background, 1))
    static let terminal = Color(LookToken(own: Color(nsColor: terminalNS), slot: .terminal))
    /// Text drawn on the terminal's background (the "This shell ended" placeholder).
    static let onTerminal = token(.terminalText, light: (0x1D1D20, 0.62), dark: (0xFFFFFF, 0.62),
                                  contrast: ((0x1D1D20, 0.9), (0xFFFFFF, 0.9)), keepsAlpha: true)
    /// The project tile's letters, on the project's own color.
    static let onTile = Color.white

    // MARK: Token sets

    /// One token's light and dark values, plus its Increase Contrast pair (`contrast`, the same values when nil).
    nonisolated static func dynamic(light: UInt32, dark: UInt32, contrast: (UInt32, UInt32)? = nil) -> Color {
        dynamic(light: (light, 1), dark: (dark, 1), contrast: contrast.map { (($0.0, 1), ($0.1, 1)) })
    }

    nonisolated static func dynamic(light: (UInt32, Double), dark: (UInt32, Double),
                                    contrast: ((UInt32, Double), (UInt32, Double))? = nil) -> Color {
        Color(nsColor: dynamicNS(light: light, dark: dark, contrast: contrast))
    }

    nonisolated static func dynamicNS(light: (UInt32, Double), dark: (UInt32, Double),
                                      contrast: ((UInt32, Double), (UInt32, Double))? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let set = contrasted(appearance) ? contrast ?? (light, dark) : (light, dark)
            let (hex, alpha) = isDark ? set.1 : set.0
            let c = RGB(hex: hex)
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
        }
    }

    /// Whether a token drawn in `appearance` takes the Increase Contrast set: the appearance says so (AppKit
    /// redraws every window when macOS's setting changes), or `increaseContrast` does.
    nonisolated static func contrasted(_ appearance: NSAppearance) -> Bool {
        let highContrast: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        let match = appearance.bestMatch(from: highContrast + [.aqua, .darkAqua])
        let state = contrastLock.withLock { $0 }
        return state.forced ? state.on : state.on || match.map(highContrast.contains) == true
    }

    /// The Increase Contrast set by flag: macOS's Increase Contrast as last reported, or `-SampleContrast` for
    /// renders (`SettingsEffects` keeps it current). One lock per token resolve; an atomic needs macOS 15.
    nonisolated static var increaseContrast: Bool {
        get { contrastLock.withLock { $0.on } }
        set { contrastLock.withLock { $0.on = newValue } }
    }

    /// True while `increaseContrast` alone decides (`-SampleContrast 0` on a Mac with Increase Contrast on).
    nonisolated static var contrastForced: Bool {
        get { contrastLock.withLock { $0.forced } }
        set { contrastLock.withLock { $0.forced = newValue } }
    }

    private struct ContrastState { var on = false, forced = false }
    private nonisolated static let contrastLock = OSAllocatedUnfairLock(initialState: ContrastState())
}

/// `Theme.chromeTertiary`: the stronger faint text while the chrome is glass, the usual one on solid chrome
/// (macOS 14 and 15, Reduce Transparency).
struct ChromeTertiary: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.onGlass ? Theme.textTertiaryOnGlass : Theme.textTertiary
    }
}

extension EnvironmentValues {
    /// The window chrome is glass (macOS 26, Reduce Transparency off).
    @Entry var onGlass = false
}

extension Color {
    init(rgb: RGB) { self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b) }
}

/// The type scale of the v2 look, in SF Pro, plus SF Mono for code, file names and ports.
enum TypeScale {
    /// Tab titles and nav rows: 13 medium.
    static let rowTitle = Font.system(size: 13, weight: .medium)
    /// Rows' second line: 11.5.
    static let rowSubtitle = Font.system(size: 11.5)
    /// Plain 13: inspector rows, impact lines.
    static let body = Font.system(size: 13)
    /// Inspector values, captions: 12.
    static let caption = Font.system(size: 12)
    /// Small print: times, paths, hints. 11.
    static let small = Font.system(size: 11)
    /// Chip labels: 12 semibold.
    static let chip = Font.system(size: 12, weight: .semibold)
    /// Buttons: 13 semibold.
    static let button = Font.system(size: 13, weight: .semibold)
    /// Section titles ("This turn"): 11.5 semibold.
    static let section = Font.system(size: 11.5, weight: .semibold)
    /// Names in headers: 15 semibold (tracking -0.2).
    static let name = Font.system(size: 15, weight: .semibold)
    /// Settings › Appearance › Chat text (T1.6): 0.9, 1 or 1.15 times the sizes below. Read inside a view, so the
    /// view follows a change at once.
    @MainActor static var chatScale: CGFloat {
        switch TerminalSettings.shared.chatText {
        case .smaller: 0.9
        case .standard: 1
        case .larger: 1.15
        }
    }
    /// The agent's replies: 15 on a 24 line (`chatLineSpacing` adds the gap), times `chatScale`.
    @MainActor static var chatBody: Font { .system(size: 15 * chatScale) }
    @MainActor static var chatLineSpacing: CGFloat { 6 * chatScale }
    /// The user's prompt in its bubble: 14.5, times `chatScale`.
    @MainActor static var prompt: Font { .system(size: 14.5 * chatScale) }
    /// Code in the Chat face: 12 mono, 19 line, times `chatScale`.
    @MainActor static var codeSize: CGFloat { codeBaseSize * chatScale }
    /// Code's size before Chat text applies: drawings fit their width from here down.
    static let codeBaseSize: CGFloat = 12
    static let codeLineSpacing: CGFloat = 4

    static func mono(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
