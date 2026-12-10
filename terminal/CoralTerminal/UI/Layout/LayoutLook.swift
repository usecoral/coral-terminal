import CoralKit
import CoralParts
import Foundation

/// The look a layout says (P4.2 step L7, `docs/36` §10.9), in herdr's own words for it. Only the root says it:
///
///     { "id": "root", "type": "row", "theme": { "light": "paper", "dark": "tokyo-night" }, "colors": { "accent": "#a7b4c6" },
///       "font": "JetBrains Mono", "font_size": 13, "ui_font": "Geist", "terminal_padding": [14, 12], "terminal_opacity": 0.92,
///       "children": [ … ] }
///
/// A theme is a file of `themes/` (`LookTheme`) or one of four that need none. It gives the terminal its colors and
/// Coral its own by name, and it is light or dark by its background: the window follows it. `colors` says any of
/// them over the theme. What a look can never say: the trust layer's colors, and the mark of what needs the person.
struct LayoutLook: Equatable, Sendable {
    var theme: ThemeChoice?
    /// Colors by name, over the theme's: `#rrggbb` or `#rrggbbaa`.
    var colors: [String: LayoutColor]?
    /// The terminal's font, by its family's name, and its size in points.
    var font: String?
    var fontSize: Double?
    /// The font of the views a layout places.
    var uiFont: String?
    var terminalPadding: TerminalPadding?
    /// Below 1, what is behind the terminal shows through its own background.
    var terminalOpacity: Double?

    /// One theme, or one for each appearance. Also what a person picks in Settings › Appearance › Theme
    /// (`TerminalSettings.colorTheme`), kept in the database as it is coded here.
    enum ThemeChoice: Hashable, Codable, Sendable {
        case one(String)
        case pair(light: String, dark: String)

        var names: [String] {
            switch self {
            case .one(let name): [name]
            case .pair(let light, let dark): [light, dark]
            }
        }
    }

    /// Room between the terminal's edge and its text, in points. herdr says it `[x, y]`, the other way round from a
    /// node's `padding`.
    struct TerminalPadding: Equatable, Sendable {
        var horizontal: Double
        var vertical: Double
    }

    var isEmpty: Bool { self == LayoutLook() }

    /// The keys a root says its look by.
    static let keys = ["theme", "colors", "font", "font_size", "ui_font", "terminal_padding", "terminal_opacity"]

    /// The most room `terminal_padding` keeps on a side: the canvas is held to 320 by 240 points, and a terminal
    /// needs some of it for text. herdr's gallery reaches 24.
    static let paddingLimit = 64.0
    /// The terminal's sizes: the ones Settings › Appearance offers.
    static let fontSizes = TerminalSettings.fontSizes
    static let nameLimit = 80

    // MARK: Names

    /// The colors a look may say, by Coral's names: the window's and the ones a view names (`LayoutColor.names`),
    /// then the terminal's own. Not `needsYou` and not `production`: those marks are Coral's to keep.
    static let colorNames: [String] = LayoutColor.names.filter { $0 != "needsYou" } + terminalColorNames

    static let terminalColorNames = ["terminal", "terminalText", "selection", "cursor"] + (0..<16).map { "ansi\($0)" }

    /// What a file brought over from herdr says for a color Coral calls something else, or doesn't have.
    static func colorHint(for word: String) -> String? {
        switch word {
        case "needsYou", "blocked": "the mark of what needs you is Coral's own: no look changes it"
        case "production": "the mark of production is Coral's own: no look changes it"
        case "background": "the tab's card is \"canvas\" and the terminal's own color is \"terminal\""
        case "foreground": "Coral's words are \"text\""
        case "terminal_foreground": "the terminal's words are \"terminalText\""
        case "popover", "raised": "Coral's cards are \"surface\""
        case "border", "input", "ring": "Coral's line is \"hairline\""
        case "hover", "selected": "Coral's wash is \"overlay\""
        case "muted": "Coral's quieter words are \"textMuted\""
        case "dim": "Coral's faint words are \"textFaint\""
        case "accent_foreground", "solid", "solid_foreground", "idle", "unknown": "Coral has no color by that name"
        default: nil
        }
    }

    /// A theme's name: a file of `themes/` without its `.json`. Letters, digits, dashes and underscores, 40 at most.
    static func isThemeName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard (1...40).contains(bytes.count), bytes[0] != UInt8(ascii: "-"), bytes[0] != UInt8(ascii: "_") else { return false }
        return bytes.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }
    }

    /// A font family's name as a file may say it: one line of letters, digits, spaces and a few marks, so it can be
    /// handed to the engine and to the system as it is. A leading dot is the system's own (`.SystemUIFont`).
    static func isFontName(_ name: String) -> Bool {
        guard (1...nameLimit).contains(name.unicodeScalars.count), name == name.trimmingCharacters(in: .whitespaces) else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || [" ", "-", "_", ".", "'", "+", "&", "(", ")"].contains(scalar)
        }
    }
}

// MARK: Reading a file

extension LayoutLook {
    private static func quoted(_ text: String) -> String { "\"\(PartFinding.plain(text, limit: 60))\"" }

    static func theme(_ value: JSONValue) throws(LayoutPaintProblem) -> ThemeChoice {
        let shapes = "theme is a theme's name, as \"paper\", or one for each appearance: { \"light\": \"paper\", \"dark\": \"graphite\" }"
        func name(_ value: JSONValue?) throws(LayoutPaintProblem) -> String {
            guard let name = value?.string else { throw LayoutPaintProblem(words: shapes) }
            guard isThemeName(name) else {
                throw LayoutPaintProblem(words: "\(quoted(name)) is not a theme's name: letters, digits, dashes and underscores, 40 at most")
            }
            return name
        }
        switch value {
        case .string: return .one(try name(value))
        case .object(let object):
            if let unknown = object.keys.sorted().first(where: { $0 != "light" && $0 != "dark" }) {
                throw LayoutPaintProblem(words: "\(quoted(unknown)) is not something theme says: light, dark")
            }
            guard object.count == 2 else { throw LayoutPaintProblem(words: shapes) }
            return .pair(light: try name(object["light"]), dark: try name(object["dark"]))
        default:
            throw LayoutPaintProblem(words: shapes)
        }
    }

    /// `colors`, of a layout or of a theme file: each a name from `colorNames` and `#rrggbb` or `#rrggbbaa`.
    static func colors(_ value: JSONValue) throws(LayoutPaintProblem) -> [String: LayoutColor] {
        guard case .object(let object) = value else {
            throw LayoutPaintProblem(words: "colors is { \"accent\": \"#a7b4c6\", … }: a color by name")
        }
        guard object.count <= colorNames.count else { throw LayoutPaintProblem(words: "colors says each color once") }
        var colors: [String: LayoutColor] = [:]
        for name in object.keys.sorted() {
            guard colorNames.contains(name) else {
                if let hint = colorHint(for: name) { throw LayoutPaintProblem(words: "\(quoted(name)) is not a color a look says: \(hint)") }
                throw LayoutPaintProblem(words: "\(quoted(name)) is not a color a look says: \(LayoutColor.names.filter { $0 != "needsYou" }.joined(separator: ", ")), terminal, terminalText, selection, cursor, ansi0 to ansi15")
            }
            guard let text = object[name]?.string, let color = LayoutColor(text), case .raw = color, let shade = color.shade else {
                throw LayoutPaintProblem(words: "colors.\(name) is \"#rrggbb\" or \"#rrggbbaa\"")
            }
            // The amber of what needs the person is Coral's own mark: nothing else of Coral's is drawn in it, by any
            // name. (The terminal's own colors are a program's to use: its yellow may be any yellow.)
            if !terminalColorNames.contains(name), LookPalette.isNeedsYouAmber(shade) {
                throw LayoutPaintProblem(words: "colors.\(name) is too near the amber of what needs you: that color is Coral's own mark")
            }
            colors[name] = color
        }
        return colors
    }

    static func fontName(_ value: JSONValue, of key: String) throws(LayoutPaintProblem) -> String {
        guard let name = value.string, isFontName(name) else {
            throw LayoutPaintProblem(words: "\(key) is a font's family name, as \"JetBrains Mono\"")
        }
        return name
    }

    static func fontSize(_ value: JSONValue) throws(LayoutPaintProblem) -> Double {
        guard case .number(let size) = value, size.isFinite, fontSizes.contains(size) else {
            throw LayoutPaintProblem(words: "font_size is a number of points, \(Int(fontSizes.lowerBound)) to \(Int(fontSizes.upperBound))")
        }
        return size
    }

    static func terminalPadding(_ value: JSONValue) throws(LayoutPaintProblem) -> TerminalPadding {
        guard case .array(let pair) = value, pair.count == 2 else {
            throw LayoutPaintProblem(words: "terminal_padding is [horizontal, vertical], in points")
        }
        return TerminalPadding(horizontal: try LayoutPaint.points(pair[0], of: "terminal_padding", limit: paddingLimit),
                               vertical: try LayoutPaint.points(pair[1], of: "terminal_padding", limit: paddingLimit))
    }

    static func terminalOpacity(_ value: JSONValue) throws(LayoutPaintProblem) -> Double {
        guard case .number(let opacity) = value, opacity.isFinite, (0...1).contains(opacity) else {
            throw LayoutPaintProblem(words: "terminal_opacity is a number from 0 to 1")
        }
        return opacity
    }
}

// MARK: As a file

extension LayoutLook.ThemeChoice {
    var json: JSONValue {
        switch self {
        case .one(let name): .string(name)
        case .pair(let light, let dark): .object(["light": .string(light), "dark": .string(dark)])
        }
    }
}

extension LayoutLook.TerminalPadding {
    var json: JSONValue { .array([.number(horizontal), .number(vertical)]) }
}

extension LayoutLook {
    var colorsJSON: JSONValue? { colors.map { .object($0.mapValues { .string($0.text) }) } }
}

// MARK: A theme's file

/// A theme (`themes/<name>.json`), in the shape herdr's are: the terminal's colors, and any of Coral's own by name.
///
///     { "background": "#1a1b26", "foreground": "#c0caf5", "selection": "#283457", "cursor": "#c0caf5",
///       "ansi": ["#15161e", "#f7768e", … 16 in all ], "colors": { "accent": "#7aa2f7" } }
///
/// The window's colors come from these (`LookPalette`), each held so that Coral's own words stay read; `colors`
/// says one itself. A theme is light or dark by its background.
struct LookTheme: Equatable, Sendable {
    var background: UInt32
    var foreground: UInt32
    var selection: UInt32
    var cursor: UInt32?
    /// ANSI 0 to 15.
    var ansi: [UInt32]
    var colors: [String: LayoutColor] = [:]

    /// A theme file may be this large.
    static let bytes = 64 * 1024
    static let keys = ["background", "foreground", "selection", "cursor", "ansi", "colors"]

    /// Reads a theme's file strictly, as a layout's is: a key Coral doesn't know is an error, said in its own words.
    static func read(_ data: Data) throws(LayoutPaintProblem) -> LookTheme {
        guard data.count <= bytes, let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object(let object) = value else {
            throw LayoutPaintProblem(words: "a theme is { \"background\": \"#rrggbb\", \"foreground\", \"selection\", \"ansi\": [16 colors] }")
        }
        if let unknown = object.keys.sorted().first(where: { !keys.contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a theme says: \(keys.joined(separator: ", "))")
        }
        func color(_ value: JSONValue?, _ key: String) throws(LayoutPaintProblem) -> UInt32 {
            guard let text = value?.string, case .raw(let red, let green, let blue, 255)? = LayoutColor(text), text.utf8.count == 7 else {
                throw LayoutPaintProblem(words: "\(key) is \"#rrggbb\"")
            }
            return UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        }
        var theme = LookTheme(background: try color(object["background"], "background"), foreground: try color(object["foreground"], "foreground"),
                              selection: try color(object["selection"], "selection"), ansi: [])
        if let cursor = object["cursor"] { theme.cursor = try color(cursor, "cursor") }
        guard case .array(let ansi)? = object["ansi"], ansi.count == 16 else {
            throw LayoutPaintProblem(words: "ansi is the terminal's 16 colors, each \"#rrggbb\"")
        }
        for (index, value) in ansi.enumerated() { theme.ansi.append(try color(value, "ansi[\(index)]")) }
        if let colors = object["colors"] { theme.colors = try LayoutLook.colors(colors) }
        return theme
    }

    /// Whether it is a light theme: by its background, as herdr tells them apart.
    var isLight: Bool { Self.isLight(background) }

    static func isLight(_ color: UInt32) -> Bool {
        let red = Double((color >> 16) & 0xFF) / 255, green = Double((color >> 8) & 0xFF) / 255, blue = Double(color & 0xFF) / 255
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.5
    }
}
