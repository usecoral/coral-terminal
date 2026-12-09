import Foundation

// The themes a person picks from (Settings › Appearance › Theme, ⌘K "Theme…", the `look.theme` action; Figma TH1 to
// TH3). One pick: a theme has a Light side and a Dark side, and Appearance (Light, Dark, Match Mac) says which shows.
// A theme file has one side, which keeps the window on it. What is picked colors every window; a layout that names a
// theme moves the pick when it is switched to, and the person can move it back (last pick wins).

/// Coral's own themes, which need no file. Their names are taken: a theme file of the same name is not listed.
enum CoralTheme: String, CaseIterable, Sendable {
    /// Coral Light and Charcoal: what Coral is with nothing picked.
    case coral
    /// Coral Light and the true black Dark Coral had before Charcoal.
    case black

    var title: String {
        switch self {
        case .coral: "Coral"
        case .black: "Black"
        }
    }

    /// The terminal's colors in each appearance.
    var light: TerminalColors { .light }
    var dark: TerminalColors {
        switch self {
        case .coral: .dark
        case .black: .black
        }
    }

    /// What the theme says over Coral's own, by the names a look says colors by (`LayoutLook.terminalColorNames`):
    /// only the terminal's own, so the window keeps Coral's cards. Empty for Coral's own side.
    func colors(dark: Bool) -> [String: LayoutColor] {
        guard dark, self == .black else { return [:] }
        return Self.colors(of: TerminalColors.black)
    }

    static func colors(of terminal: TerminalColors) -> [String: LayoutColor] {
        func color(_ hex: UInt32) -> LayoutColor {
            .raw(red: UInt8((hex >> 16) & 0xFF), green: UInt8((hex >> 8) & 0xFF), blue: UInt8(hex & 0xFF), alpha: 255)
        }
        var colors: [String: LayoutColor] = ["terminal": color(terminal.background), "terminalText": color(terminal.foreground),
                                             "cursor": color(terminal.cursor), "selection": color(terminal.selection)]
        for (index, hex) in terminal.palette.enumerated() { colors["ansi\(index)"] = color(hex) }
        return colors
    }

    /// One of Coral's own by its name in a pick or a layout.
    init?(name: String) {
        self.init(rawValue: name)
    }
}

extension LayoutLook.ThemeChoice {
    /// As a pick keeps it: Coral's own by name is nothing picked (nil).
    var picked: LayoutLook.ThemeChoice? {
        if case .one(let name) = self, name == CoralTheme.coral.rawValue { return nil }
        return self
    }
}

/// One theme as the list shows it: a tile in Settings, a row in ⌘K.
struct ThemeEntry: Identifiable, Hashable, Sendable {
    /// What picking it sets: nil for Coral's own.
    let pick: LayoutLook.ThemeChoice?
    let title: String
    /// Whose it is, and its sides when it has one: "Coral's own", "Dark only".
    let detail: String
    /// The terminal's colors on each side it has, as they are drawn (held); nil for a side it doesn't have.
    let light: TerminalColors?
    let dark: TerminalColors?

    var id: String { Self.id(pick) }

    static func id(_ pick: LayoutLook.ThemeChoice?) -> String {
        switch pick {
        case nil: CoralTheme.coral.rawValue
        case .one(let name)?: name
        case .pair(let light, let dark)?: "\(light)+\(dark)"
        }
    }

    /// Its sides in words, for the list and VoiceOver.
    var sides: String {
        switch (light != nil, dark != nil) {
        case (true, false): "Light only"
        case (false, true): "Dark only"
        default: "Light and Dark"
        }
    }
}

extension LookThemes {
    /// Every theme a person can pick: Coral's own first, then the theme files of `themes/` (in a build that places
    /// views, as layouts are), then `extra` (what is picked now, when it is a pair a layout named) if it isn't there.
    func entries(in folder: ConfigFolder, files: Bool = PartsRunnerClient.isAvailable,
                 extra: LayoutLook.ThemeChoice? = nil) -> [ThemeEntry] {
        _ = looks
        var entries = CoralTheme.allCases.map { theme in
            ThemeEntry(pick: theme == .coral ? nil : .one(theme.rawValue), title: theme.title, detail: "Coral\u{2019}s own",
                       light: theme.light, dark: theme.dark)
        }
        guard files else { return entries }
        for name in PartFiles.themeNames(in: folder) where CoralTheme(name: name) == nil {
            guard let theme = theme(name, in: folder) else { continue }
            let terminal = LookPalette.colors(theme: theme, said: [:], dark: !theme.isLight).terminal
            entries.append(ThemeEntry(pick: .one(name), title: name, detail: theme.isLight ? "Light only" : "Dark only",
                                      light: theme.isLight ? terminal : nil, dark: theme.isLight ? nil : terminal))
        }
        if case .pair(let light, let dark)? = extra, !entries.contains(where: { $0.pick == extra }) {
            let lightSide = side(light, dark: false, in: folder), darkSide = side(dark, dark: true, in: folder)
            entries.append(ThemeEntry(pick: extra, title: "\(light) and \(dark)", detail: "From a layout",
                                      light: lightSide, dark: darkSide))
        }
        return entries
    }

    /// The terminal's colors a theme of a pair shows on its side, or Coral's own when it doesn't load or is of the
    /// other side.
    private func side(_ name: String, dark: Bool, in folder: ConfigFolder) -> TerminalColors {
        if let own = CoralTheme(name: name) { return dark ? own.dark : own.light }
        guard let theme = theme(name, in: folder), theme.isLight != dark else { return dark ? .dark : .light }
        return LookPalette.colors(theme: theme, said: [:], dark: dark).terminal
    }

    /// The entry `pick` is in `entries`, or Coral's own when it isn't there (a theme file that is gone or doesn't
    /// load): what the window shows then.
    static func shownEntry(_ pick: LayoutLook.ThemeChoice?, in entries: [ThemeEntry]) -> ThemeEntry? {
        entries.first { $0.pick == pick } ?? entries.first { $0.pick == nil }
    }
}
