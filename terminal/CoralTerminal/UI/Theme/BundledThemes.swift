import CoralKit
import Foundation

// The gallery's themes inside the app (Figma TG1 to TG4): the 189 Ghostty themes with a clear free license, as Coral's
// own theme shape, made from site/lib/ghostty-themes.json by scripts/gallery-themes.py. Each goes by its slug, the
// name a pick, a layout's `theme`, `look.theme` and a link use. A theme file of the same name is the person's and
// wins over it (`LookThemes.theme`). They need no file, so a build without views has them too.

/// One theme of the gallery, read once from the app.
struct BundledTheme: Identifiable, Sendable {
    let slug: String
    /// Its own name, as Ghostty and the site say it: "Catppuccin Mocha".
    let title: String
    let license: String
    let source: String
    let theme: LookTheme

    var id: String { slug }
    var isLight: Bool { theme.isLight }
    /// Its side in words: "Dark only", "Light only".
    var sides: String { isLight ? "Light only" : "Dark only" }
}

@MainActor
enum BundledThemes {
    /// Every theme, in the file's order (by name).
    static let all: [BundledTheme] = {
        guard let url = Bundle.main.url(forResource: "gallery-themes", withExtension: "json", subdirectory: "Themes"),
              let data = try? Data(contentsOf: url) else { return [] }
        return load(data)
    }()

    private static let bySlug: [String: BundledTheme] = Dictionary(all.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })

    static func theme(_ slug: String) -> BundledTheme? { bySlug[slug] }

    /// The themes a file of the app's shape holds, each read by the same strict reader as a theme file: one that
    /// doesn't pass, or whose slug isn't a theme's name or is one of Coral's own, is left out.
    nonisolated static func load(_ data: Data) -> [BundledTheme] {
        struct Entry: Decodable {
            let slug: String
            let title: String
            let license: String
            let source: String
            let theme: JSONValue
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard LayoutLook.isThemeName(entry.slug), CoralTheme(name: entry.slug) == nil, seen.insert(entry.slug).inserted,
                  let bytes = try? JSONEncoder().encode(entry.theme), let theme = try? LookTheme.read(bytes) else { return nil }
            return BundledTheme(slug: entry.slug, title: entry.title, license: entry.license, source: entry.source, theme: theme)
        }
    }

    /// The site's slug for a theme's name: lowercase letters and digits, one dash between words.
    nonisolated static func slug(_ name: String) -> String {
        var out = ""
        var dash = false
        for scalar in name.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if dash, !out.isEmpty { out.append("-") }
                dash = false
                out.unicodeScalars.append(scalar)
            } else {
                dash = true
            }
        }
        return out
    }

    /// The terminal's colors a theme shows on its side, held as a window holds them. Made once each.
    static func terminal(_ theme: BundledTheme) -> TerminalColors {
        if let known = held[theme.slug] { return known }
        let made = LookPalette.colors(theme: theme.theme, said: [:], dark: !theme.isLight).terminal
        held[theme.slug] = made
        return made
    }

    private static var held: [String: TerminalColors] = [:]

    // MARK: The grid

    /// A theme the grid shows after Coral's own (TG1): popular families, by their two sides.
    struct Featured: Sendable {
        let title: String
        let pick: LayoutLook.ThemeChoice
    }

    static let featured: [Featured] = [
        .init(title: "Catppuccin", pick: .pair(light: "catppuccin-latte", dark: "catppuccin-mocha")),
        .init(title: "Tokyo Night", pick: .pair(light: "tokyonight-day", dark: "tokyonight")),
        .init(title: "Ros\u{E9} Pine", pick: .pair(light: "rose-pine-dawn", dark: "rose-pine")),
        .init(title: "Gruvbox", pick: .pair(light: "gruvbox-light", dark: "gruvbox-dark")),
        .init(title: "Nord", pick: .pair(light: "nord-light", dark: "nord")),
        .init(title: "GitHub", pick: .pair(light: "github-light-default", dark: "github-dark-default")),
        .init(title: "One", pick: .pair(light: "atom-one-light", dark: "atom-one-dark")),
        .init(title: "Kanagawa", pick: .one("kanagawa-wave")),
        .init(title: "Everforest", pick: .pair(light: "everforest-light-med", dark: "everforest-dark-hard")),
        .init(title: "Flexoki", pick: .pair(light: "flexoki-light", dark: "flexoki-dark")),
    ]

    /// A name as the person reads it: a gallery theme's title, Coral's own title, else the name itself.
    static func title(_ name: String) -> String {
        if let own = CoralTheme(name: name) { return own.title }
        return theme(name)?.title ?? name
    }
}

// MARK: Which side a theme sets

enum ThemeSides {
    /// The pick after using the theme `name` (TG2): a dark theme sets the Dark side, a light one the Light side, and
    /// the other side stays as it shows now. Over a one-sided pick of the same side, it is one-sided too. `isLight` says a theme's side by its name (nil: none such, so Coral's
    /// own shows there). Coral's own names are pair members like any; a pair that is Coral's own both ways is nothing
    /// picked, and Coral Light with Black is Black.
    static func use(_ name: String, light: Bool, over pick: LayoutLook.ThemeChoice?,
                    isLight: (String) -> Bool?) -> LayoutLook.ThemeChoice? {
        let coral = CoralTheme.coral.rawValue
        var sides: (light: String, dark: String)
        switch pick {
        case nil:
            sides = (coral, coral)
        case .one(let one)?:
            if CoralTheme(name: one) != nil {
                sides = (coral, one)
            } else {
                // A one-sided theme keeps the windows on its side: one of that side takes its place in the same form,
                // so what shows stays shown. One of the other side makes a pair.
                if isLight(one) == light { return .one(name) }
                switch isLight(one) {
                case true?: sides = (one, coral)
                case false?: sides = (coral, one)
                case nil: sides = (coral, coral)
                }
            }
        case .pair(let pairLight, let pairDark)?:
            sides = (pairLight, pairDark)
        }
        if light { sides.light = name } else { sides.dark = name }
        // Coral's own light side is the same for both of Coral's own themes.
        if sides.light == coral, let own = CoralTheme(name: sides.dark) {
            return own == .coral ? nil : .one(own.rawValue)
        }
        return .pair(light: sides.light, dark: sides.dark)
    }

    /// Which side `name` shows on now in `pick`, if it does: for the "In use · Dark" tag.
    static func inUse(_ name: String, in pick: LayoutLook.ThemeChoice?, isLight: Bool) -> Bool? {
        switch pick {
        case .one(let one)? where one == name: !isLight
        case .pair(let pairLight, let pairDark)?:
            pairDark == name && !isLight ? true : pairLight == name && isLight ? false : nil
        default: nil
        }
    }
}

// MARK: Random

enum ThemeRoll {
    /// One of `candidates` at random, never `last` while there is another.
    static func next(from candidates: [String], after last: String?, using random: inout some RandomNumberGenerator) -> String? {
        let others = candidates.filter { $0 != last }
        return (others.isEmpty ? candidates : others).randomElement(using: &random)
    }
}

// MARK: As a file

extension LookTheme {
    /// The theme as `themes/<name>.json` holds it, lowercase hex, in the order herdr writes them. What `read` reads back
    /// the same. A theme's own `colors` are left out: Coral writes only the terminal's.
    var fileText: String {
        func hex(_ value: UInt32) -> String { "\"#" + String(format: "%06x", value & 0xFF_FFFF) + "\"" }
        var lines = ["  \"background\": \(hex(background))", "  \"foreground\": \(hex(foreground))", "  \"selection\": \(hex(selection))"]
        if let cursor { lines.append("  \"cursor\": \(hex(cursor))") }
        lines.append("  \"ansi\": [" + ansi.map(hex).joined(separator: ", ") + "]")
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }
}
