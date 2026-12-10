import AppKit
import SwiftUI

// A layout's look as the window draws it (plan P4.2 L7, docs/36 §10.9). A theme and `colors` give Coral's own colors
// other values, by name. Every token of `Theme` that has a name here reads it from the environment, so a window, a
// preview or one small drawing of a layout can each show a look of its own, and the trust layer shows none.
//
// What a file says is never drawn as it is: every color is held first (`LookPalette`), so that Coral's own words
// stay read whatever a theme says.

/// One of Coral's colors that a look can give another value.
enum LookSlot: String, CaseIterable, Sendable {
    /// The window behind its cards; the tab's card; floating cards; a card a step above those.
    case chrome, canvas, surface, raised
    case text, textStrong, textMuted, textFaint
    /// The one accent as a fill, and as words.
    case accent, accentText
    case working, workingText, done, doneText, error
    case hairline, overlay
    /// The terminal's own background and its words, where Coral draws on it.
    case terminal, terminalText

    /// Coral's own value in Light and in Dark: a color and how much of what is under it it covers.
    var own: (light: (UInt32, Double), dark: (UInt32, Double)) {
        switch self {
        case .chrome: ((0xF1F0ED, 1), (0x0E0E10, 1))
        case .canvas: ((0xFFFFFF, 1), (0x161618, 1))
        case .surface: ((0xFFFFFF, 1), (0x1C1C1F, 1))
        case .raised: ((0xFFFFFF, 1), (0x242429, 1))
        case .text: ((0x1D1D20, 1), (0xEDEDEF, 1))
        case .textStrong: ((0x3A3A40, 1), (0xD4D4D8, 1))
        case .textMuted: ((0x6E6D75, 1), (0xA1A1AA, 1))
        case .textFaint: ((0x9A98A0, 1), (0x6B6B73, 1))
        case .accent: ((0xFF6F61, 1), (0xFF6F61, 1))
        case .accentText: ((0xE0483A, 1), (0xFF8F84, 1))
        case .working: ((0x0A84FF, 1), (0x0A84FF, 1))
        case .workingText: ((0x0064D2, 1), (0x5AB0FF, 1))
        case .done: ((0x32D74B, 1), (0x32D74B, 1))
        case .doneText: ((0x1A7F37, 1), (0x32D74B, 1))
        case .error: ((0xCF222E, 1), (0xFF6961, 1))
        case .hairline: ((0x000000, 0.07), (0xFFFFFF, 0.07))
        case .overlay: ((0x000000, 0.045), (0xFFFFFF, 0.06))
        case .terminal: ((TerminalColors.light.background, 1), (TerminalColors.dark.background, 1))
        case .terminalText: ((TerminalColors.light.foreground, 1), (TerminalColors.dark.foreground, 1))
        }
    }

    func ownShade(dark: Bool) -> LayoutContrast.Shade {
        let (hex, alpha) = dark ? own.dark : own.light
        return LayoutContrast.Shade(hex: hex, alpha: alpha)
    }

    /// The cards and the window: what Coral's words are written on.
    static let surfaces: [LookSlot] = [.chrome, .canvas, .surface, .raised]
}

extension LayoutContrast.Shade {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }

    /// The color as a file says one: eight bits each, the alpha left out.
    var hex: UInt32 {
        func byte(_ value: Double) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    /// `share` of `other` mixed in, channel by channel. The result covers all of what is under it.
    func mixed(with other: LayoutContrast.Shade, _ share: Double) -> LayoutContrast.Shade {
        LayoutContrast.Shade(red: red + (other.red - red) * share, green: green + (other.green - green) * share,
                             blue: blue + (other.blue - blue) * share)
    }
}

extension LayoutColor {
    /// A color a file wrote in hex, as a shade. Nil for a name.
    var shade: LayoutContrast.Shade? {
        guard case .raw(let red, let green, let blue, let alpha) = self else { return nil }
        return LayoutContrast.Shade(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: Double(alpha) / 255)
    }
}

/// One appearance of a look: Coral's colors that have another value in it, each already held, and the terminal's.
struct LookColors: Equatable, Sendable {
    var slots: [LookSlot: LayoutContrast.Shade] = [:]
    var terminal: TerminalColors

    /// A color as it is drawn. A line and a wash take the look's color and keep Coral's own strength.
    func shade(_ slot: LookSlot, dark: Bool) -> LayoutContrast.Shade {
        let own = slot.ownShade(dark: dark)
        guard var said = slots[slot] else { return own }
        if slot == .hairline || slot == .overlay { said.alpha = own.alpha }
        return said
    }
}

/// A look as a window shows it: what its layout said, with its themes read and every color held.
struct ShownLook: Equatable, Sendable {
    /// Its colors in each appearance; nil where it leaves Coral's own.
    var light: LookColors?
    var dark: LookColors?
    /// The appearance the window takes, when the look names one theme: a dark theme makes a dark window, whatever
    /// Settings say. Nil: the window follows Settings, and the look has colors for both.
    var forcesDark: Bool?
    /// The terminal's font and size, and the font of the views the layout places. Nil: Coral's own.
    var font: String?
    var fontSize: Double?
    var uiFont: String?
    var terminalPadding: LayoutLook.TerminalPadding?
    /// How much of what is behind the terminal its own background covers: what the layout said, never under the
    /// least that keeps the terminal's own words read (`LookPalette.opacityFloor`). Nil: all of it.
    var terminalOpacity: Double?
    /// The least of it in each appearance, for what the layout puts behind the open tab.
    var lightOpacityFloor = 1.0
    var darkOpacityFloor = 1.0

    func colors(dark: Bool) -> LookColors? { dark ? self.dark : light }

    var isEmpty: Bool { self == ShownLook() }
}

extension EnvironmentValues {
    /// The look of the layout this part of the window draws. Nil: Coral's own colors, which is what the trust layer,
    /// Settings and every window that shows no layout have.
    @Entry var look: ShownLook?
}

// MARK: Holding a look's colors

/// Makes a look's colors from what a theme and a layout say, and holds each one (docs/36 §10.9). Nothing a file says
/// is drawn as it is:
///
/// - **The cards and the window** keep enough of Coral's own color for Coral's words to be read on them, the
///   words no look changes too (what is typed in a field, the amber of what needs the person, a diff's green and
///   red), and never come near that amber themselves. The measure is the one a layout's paint is held to
///   (`LayoutContrast`).
/// - **Words** move toward white in a dark look and toward black in a light one, as far as it takes to be read on
///   every one of those, bare and under the wash of a hovered or selected row: 4.5 to 1 for the words and the strong
///   ones, 3 to 1 for the quieter, the faint and the colored ones, or what Coral's own gives there where that is less.
/// - **The marks** (working, done, the accent) keep 3 to 1 against every card, or what Coral's own gives, and the
///   accent as a fill goes as dark as the white label Coral writes on it needs.
/// - **Nothing takes the amber of what needs the person:** a color near it, said for anything, is not taken.
/// - **The terminal's own colors** are held against its own background: its words at 4.5 to 1, its 14 colors that
///   programs write words in, its cursor, and its words over a selection at 3 to 1 or what Coral's own palette gives.
enum LookPalette {
    typealias Shade = LayoutContrast.Shade

    /// The amber of what needs the person (`Theme.needs`): the one color no look may come near.
    static let needsYou: UInt32 = 0xFFB224

    /// Whether a color could be taken for the amber of what needs the person: its hue within about 11 degrees of
    /// amber's, strong and bright. Brown, cream and a pale yellow are not; orange-yellow is. `strength`: how strong
    /// counts. A card behind the mark is held to half of what a mark beside it is: the mark has to stand off it.
    static func isNeedsYouAmber(_ shade: Shade, strength: Double = 0.5) -> Bool {
        let high = max(shade.red, shade.green, shade.blue), low = min(shade.red, shade.green, shade.blue)
        guard high >= 0.6, high - low >= strength * high, shade.red == high else { return false }
        // Between red and yellow the hue is 60 degrees times how far green is from blue toward red.
        let hue = 60 * (shade.green - shade.blue) / (high - low)
        return (28...50).contains(hue)
    }

    /// The strongest wash Coral lays on a card (a hovered or a selected row), over `surface`.
    static func washed(_ surface: Shade, dark: Bool) -> Shade {
        var wash = dark ? Shade.lightest : Shade.darkest
        wash.alpha = 0.12
        return wash.over(surface)
    }

    /// One appearance of a look. `theme`: the theme that applies in it, which must be of that appearance. `said`: the
    /// layout's own `colors`, over the theme's.
    static func colors(theme: LookTheme?, said: [String: LayoutColor], dark: Bool) -> LookColors {
        var raw: [LookSlot: Shade] = [:]
        let own = dark ? TerminalColors.dark : TerminalColors.light
        var terminal = own
        let end = dark ? Shade.lightest : Shade.darkest
        if let theme {
            // The colors around a theme's own, as herdr makes them: the window steps away from the terminal's
            // background (darker on a dark theme, toward warm gray on a light one), a floating card steps up.
            let background = Shade(hex: theme.background)
            let text = LookSlot.text.ownShade(dark: dark)
            raw[.canvas] = background
            raw[.chrome] = dark ? background.mixed(with: .darkest, 0.32) : background.mixed(with: Shade(hex: 0xE8E8E2), 0.6)
            raw[.surface] = dark ? background.mixed(with: .lightest, 0.06) : background
            raw[.textMuted] = background.mixed(with: text, dark ? 0.6 : 0.66)
            raw[.textFaint] = background.mixed(with: text, dark ? 0.38 : 0.46)
            raw[.accent] = Shade(hex: theme.ansi[4])
            terminal = TerminalColors(background: theme.background, foreground: theme.foreground, cursor: theme.cursor ?? theme.foreground,
                                      selection: theme.selection, palette: theme.ansi)
        }
        var ansi = terminal.palette
        var ground = terminal.background, words = terminal.foreground, cursor = terminal.cursor, selection = terminal.selection
        for colors in [theme?.colors ?? [:], said] {
            for (name, color) in colors.sorted(by: { $0.key < $1.key }) {
                guard let shade = color.shade else { continue }
                if let slot = LookSlot(rawValue: name), slot != .terminal, slot != .terminalText {
                    raw[slot] = shade
                    continue
                }
                // The terminal draws no see-through color of its own: a color's alpha is left out.
                switch name {
                case "terminal": ground = shade.hex
                case "terminalText": words = shade.hex
                case "selection": selection = shade.hex
                case "cursor": cursor = shade.hex
                default:
                    if name.hasPrefix("ansi"), let index = Int(name.dropFirst(4)), ansi.indices.contains(index) { ansi[index] = shade.hex }
                }
            }
        }
        // Nothing but the mark itself is the amber of what needs the person. A file that says so in `colors` is
        // refused as it is read (`LayoutLook.colors`); what a theme's own colors would make it is dropped here.
        for slot in LookSlot.allCases where !LookSlot.surfaces.contains(slot) {
            if let color = raw[slot], isNeedsYouAmber(color.over(slot.ownShade(dark: dark))) { raw[slot] = nil }
        }

        var held: [LookSlot: Shade] = [:]
        // The cards and the window first: each flat over Coral's own, then with as much of Coral's own back as its
        // own words need, and more until it is no amber.
        let fixed = fixedWords(dark: dark)
        if let surface = raw[.surface], raw[.raised] == nil {
            raw[.raised] = dark ? surface.over(LookSlot.surface.ownShade(dark: dark)).mixed(with: .lightest, 0.04) : surface
        }
        for slot in LookSlot.surfaces {
            guard let said = raw[slot] else { continue }
            let own = slot.ownShade(dark: dark)
            let flat = said.over(own)
            var plate = own
            var step = Int((LayoutContrast.plate(over: LayoutContrast.Hull(flat), chrome: own, words: fixed) * 50).rounded())
            while true {
                plate.alpha = Double(step) / 50
                if step >= 50 || !isNeedsYouAmber(plate.over(flat), strength: 0.25) { break }
                step += 1
            }
            held[slot] = plate.over(flat)
        }
        // What words and marks are drawn on: each card and the window, bare and under a row's wash; in a light look a
        // selected row is white. Each with Coral's own beside it, which is what the least is taken from.
        var grounds: [(look: Shade, own: Shade)] = []
        for slot in LookSlot.surfaces {
            let own = slot.ownShade(dark: dark), look = held[slot] ?? own
            grounds.append((look, own))
            grounds.append((washed(look, dark: dark), washed(own, dark: dark)))
        }
        if !dark { grounds.append((.lightest, .lightest)) }
        /// `color` moved toward the end until it has `asked` to 1 against every ground, or what Coral's own `mine`
        /// has against Coral's own ground there where that is less.
        func hold(_ color: Shade, own mine: Shade, asked: Double) -> Shade {
            let leasts = grounds.map { min(asked, LayoutContrast.ratio(LayoutContrast.luminance(mine), LayoutContrast.luminance($0.own))) }
            for step in 0...50 {
                let moved = step == 0 ? color : color.mixed(with: end, Double(step) / 50)
                let light = LayoutContrast.luminance(moved)
                if zip(grounds, leasts).allSatisfy({ LayoutContrast.ratio(light, LayoutContrast.luminance($0.look)) >= $1 - 1e-9 }) { return moved }
            }
            return end
        }
        // The words, Coral's own too once a card has another color: each as far toward the end as it takes.
        let wordSlots: [(LookSlot, Double)] = [(.text, LayoutContrast.wordsLeast), (.textStrong, LayoutContrast.wordsLeast),
                                               (.textMuted, LayoutContrast.quietLeast), (.textFaint, LayoutContrast.quietLeast),
                                               (.accentText, LayoutContrast.quietLeast), (.workingText, LayoutContrast.quietLeast),
                                               (.doneText, LayoutContrast.quietLeast), (.error, LayoutContrast.quietLeast)]
        if let accent = raw[.accent], raw[.accentText] == nil { raw[.accentText] = accent }
        if let working = raw[.working], raw[.workingText] == nil { raw[.workingText] = working }
        if let done = raw[.done], raw[.doneText] == nil { raw[.doneText] = done }
        let surfacesChanged = LookSlot.surfaces.contains { held[$0] != nil }
        for (slot, least) in wordSlots where raw[slot] != nil || surfacesChanged {
            let own = slot.ownShade(dark: dark)
            let word = hold((raw[slot] ?? own).over(own), own: own, asked: least)
            if raw[slot] != nil || word != own { held[slot] = word }
        }
        // The accent as a fill carries a white label: as readable as on Coral's own, by going darker. Then, as the
        // marks are, it stands off every card. Coral's own accent too, once a card changed.
        if raw[.accent] != nil || surfacesChanged {
            let own = LookSlot.accent.ownShade(dark: dark)
            let said = (raw[.accent] ?? own).over(own)
            let white = LayoutContrast.luminance(.lightest)
            let least = min(LayoutContrast.quietLeast, LayoutContrast.ratio(white, LayoutContrast.luminance(own)))
            var fill = said
            for step in 0...50 {
                fill = said.mixed(with: .darkest, Double(step) / 50)
                if LayoutContrast.ratio(white, LayoutContrast.luminance(fill)) >= least { break }
            }
            fill = hold(fill, own: own, asked: LayoutContrast.quietLeast)
            if raw[.accent] != nil || fill != own { held[.accent] = fill }
        }
        // The marks: a dot that says working or done is seen on every card. Coral's own too, once a card changed.
        for slot in [LookSlot.working, .done] where raw[slot] != nil || surfacesChanged {
            let own = slot.ownShade(dark: dark)
            let mark = hold((raw[slot] ?? own).over(own), own: own, asked: LayoutContrast.quietLeast)
            if raw[slot] != nil || mark != own { held[slot] = mark }
        }
        // A line and a wash take the color said and keep Coral's own strength (every token of theirs keeps its own),
        // so no look draws a hairline as a wall or a hover as a cover.
        for slot in [LookSlot.hairline, .overlay] {
            guard var color = raw[slot] else { continue }
            color.alpha = 1
            held[slot] = color
        }
        terminal = heldTerminal(TerminalColors(background: ground, foreground: words, cursor: cursor, selection: selection, palette: ansi), own: own)
        if terminal != own {
            held[.terminal] = Shade(hex: terminal.background)
            held[.terminalText] = Shade(hex: terminal.foreground)
        }
        return LookColors(slots: held, terminal: terminal)
    }

    /// The terminal's colors, each held against the terminal's own background: its words at 4.5 to 1; the 14 colors
    /// programs write words in (not 0 and 8, the blacks, which are grounds and dim marks), the cursor, and the words
    /// over a selection at 3 to 1, or what Coral's own palette gives where that is less. A color moves toward white
    /// on a dark background and toward black on a light one; a selection moves toward the background. So a theme
    /// can't make an agent's own prompt unread, by a mistake or on purpose.
    static func heldTerminal(_ said: TerminalColors, own: TerminalColors) -> TerminalColors {
        guard said != own else { return said }
        let ground = Shade(hex: said.background), ownGround = Shade(hex: own.background)
        let light = LayoutContrast.luminance(ground)
        // The end with more room: white reads better than black on anything darker than a mid gray.
        let end = LayoutContrast.ratio(1, light) >= LayoutContrast.ratio(0, light) ? Shade.lightest : Shade.darkest
        func ratio(_ one: UInt32, _ other: Shade) -> Double { LayoutContrast.ratio(LayoutContrast.luminance(Shade(hex: one)), LayoutContrast.luminance(other)) }
        func held(_ color: UInt32, least: Double) -> UInt32 {
            hold(Shade(hex: color), toward: end, over: [ground], least: least).hex
        }
        let words = held(said.foreground, least: LayoutContrast.wordsLeast)
        var palette = said.palette
        for index in palette.indices where index != 0 && index != 8 && own.palette.indices.contains(index) {
            palette[index] = held(palette[index], least: min(LayoutContrast.quietLeast, ratio(own.palette[index], ownGround)))
        }
        // The selection goes toward the background until the words read on it.
        var selection = Shade(hex: said.selection)
        let wordsLight = LayoutContrast.luminance(Shade(hex: words))
        let selectionLeast = min(LayoutContrast.quietLeast, ratio(own.foreground, Shade(hex: own.selection)))
        for step in 0...50 {
            let moved = step == 0 ? selection : Shade(hex: said.selection).mixed(with: ground, Double(step) / 50)
            selection = moved
            if LayoutContrast.ratio(wordsLight, LayoutContrast.luminance(moved)) >= selectionLeast - 1e-9 { break }
        }
        return TerminalColors(background: said.background, foreground: words, cursor: held(said.cursor, least: LayoutContrast.quietLeast),
                              selection: selection.hex, palette: palette)
    }

    /// Coral's own words that no look gives another color, each with the least it keeps: what is typed in a field
    /// and drawn by AppKit, the amber of what needs the person, a diff's green and red.
    static func fixedWords(dark: Bool) -> [LayoutContrast.Words] {
        [LayoutContrast.Words(shade: LookSlot.text.ownShade(dark: dark), least: LayoutContrast.wordsLeast),
         .init(shade: Shade(hex: dark ? 0xFFB224 : 0xB45309), least: LayoutContrast.quietLeast),
         .init(shade: LookSlot.doneText.ownShade(dark: dark), least: LayoutContrast.quietLeast),
         .init(shade: LookSlot.error.ownShade(dark: dark), least: LayoutContrast.quietLeast)]
    }

    /// `word` moved toward `end` as little as it takes to keep `least` to 1 against every one of `surfaces`, in steps
    /// of a fiftieth. All the way there when nothing less does.
    static func hold(_ word: Shade, toward end: Shade, over surfaces: [Shade], least: Double) -> Shade {
        for step in 0...50 {
            let moved = step == 0 ? word : word.mixed(with: end, Double(step) / 50)
            let own = LayoutContrast.luminance(moved)
            if surfaces.allSatisfy({ LayoutContrast.ratio(own, LayoutContrast.luminance($0)) >= least - 1e-9 }) { return moved }
        }
        return end
    }

    /// The least of the terminal's own background that may show, from 0 to 1, for its words to stay read over
    /// `behind`: every color that may be behind it. The words keep 4.5 to 1, or what the theme itself gives them on
    /// its own background where that is less. In steps of a fiftieth.
    static func opacityFloor(terminal: TerminalColors, behind: LayoutContrast.Hull) -> Double {
        var ground = Shade(hex: terminal.background)
        let words = LayoutContrast.luminance(Shade(hex: terminal.foreground))
        let least = min(LayoutContrast.wordsLeast, LayoutContrast.ratio(words, LayoutContrast.luminance(ground)))
        var floor = 1.0
        for step in stride(from: 50, through: 0, by: -1) {
            ground.alpha = Double(step) / 50
            let hull = behind.under(ground)
            let low = LayoutContrast.luminance(hull.low), high = LayoutContrast.luminance(hull.high)
            // A hair under `least` is `least`: over its own color the terminal's words have exactly what the theme gives.
            guard (words >= high && LayoutContrast.ratio(words, high) >= least - 1e-9) || (words <= low && LayoutContrast.ratio(words, low) >= least - 1e-9) else { break }
            floor = ground.alpha
        }
        return floor
    }
}

// MARK: A token that follows the look

/// One of `Theme`'s colors that a look can give another value: Coral's own, unless the environment holds a look that
/// says this one. With Increase Contrast on a look's colors are off, and Coral's own stronger set shows.
struct LookToken: ShapeStyle, Hashable {
    /// Coral's own, in Light, Dark and Increase Contrast.
    let own: Color
    let slot: LookSlot
    /// The look gives the color and the token keeps its own strength: a wash of the accent, a tint over glass.
    var keepsAlpha = false

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let own = own.resolve(in: environment)
        guard let look = environment.look, !Theme.contrasted(environment),
              let shade = look.colors(dark: environment.colorScheme == .dark)?.slots[slot] else { return own }
        return Color.Resolved(red: Float(shade.red), green: Float(shade.green), blue: Float(shade.blue),
                              opacity: keepsAlpha ? own.opacity : Float(shade.alpha))
    }
}

extension Theme {
    /// Whether colors drawn in `environment` take the Increase Contrast set (`contrasted(_:)` for an appearance).
    static func contrasted(_ environment: EnvironmentValues) -> Bool {
        contrastForced ? increaseContrast : increaseContrast || environment.colorSchemeContrast == .increased
    }

    /// The same, where only the environment's own word is at hand (`\.colorSchemeContrast`).
    static func contrasted(increased: Bool) -> Bool {
        contrastForced ? increaseContrast : increaseContrast || increased
    }

    /// A color that follows the look: Coral's own value of `slot`, or `light` and `dark` for a token of its own
    /// strength or shade that takes the look's color (`keepsAlpha`).
    static func token(_ slot: LookSlot, light: (UInt32, Double)? = nil, dark: (UInt32, Double)? = nil,
                      contrast: ((UInt32, Double), (UInt32, Double))? = nil, keepsAlpha: Bool = false) -> Color {
        Color(LookToken(own: dynamic(light: light ?? slot.own.light, dark: dark ?? slot.own.dark, contrast: contrast), slot: slot,
                        keepsAlpha: keepsAlpha))
    }

    /// The same for a token with no see-through of its own.
    static func token(_ slot: LookSlot, contrast: (UInt32, UInt32)) -> Color {
        token(slot, contrast: ((contrast.0, 1), (contrast.1, 1)))
    }
}

extension ShownLook {
    /// One of Coral's colors as AppKit draws it in this look: the window behind its cards, a layer's fill. Coral's
    /// own (`own`) where the look says none, and with Increase Contrast on.
    func color(_ slot: LookSlot, own: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            guard !Theme.contrasted(appearance), let shade = colors(dark: dark)?.slots[slot] else { return own }
            return NSColor(srgbRed: shade.red, green: shade.green, blue: shade.blue, alpha: shade.alpha)
        }
    }
}
