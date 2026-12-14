import Foundation

/// TG4: the link a theme's "Open in Coral" on usecoral.app opens, in one of two shapes:
///
///     coral-terminal://theme?name=<slug>                           one of the gallery's themes, by name only
///     coral-terminal://theme?name=<slug>&background=rrggbb&foreground=rrggbb&selection=rrggbb[&cursor=rrggbb]
///                           &ansi=<16 × rrggbb, comma separated>   a theme someone shared, its colors and nothing else
///
/// Read strictly: the exact host, each key once, no key Coral doesn't know, a theme's name, every color six hex digits,
/// with colors all four of background, foreground, selection and ansi, the whole link 2 KB at most. Anything else is
/// no link. A link never applies anything: it opens the sheet that asks (TG4, TG4b). Nothing is fetched, nothing runs.
struct ThemeLink: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// One of the gallery's themes in the app, by its slug.
        case builtIn(String)
        /// A theme someone made: the name it came with and its colors, as a theme file would hold them.
        case custom(name: String, theme: LookTheme)
    }

    let kind: Kind

    static let scheme = "coral-terminal"
    static let host = "theme"
    static let bytes = 2048
    static let colorKeys = ["background", "foreground", "selection", "cursor", "ansi"]
    static let keys = ["name"] + colorKeys

    /// Nil for anything that isn't exactly a theme link. `known`: the gallery's slugs; a name alone must be one.
    init?(_ url: URL, known: (String) -> Bool) {
        guard url.absoluteString.utf8.count <= Self.bytes, url.scheme?.lowercased() == Self.scheme, url.host == Self.host,
              url.path.isEmpty || url.path == "/", url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for item in items {
            guard Self.keys.contains(item.name), let value = item.value, fields[item.name] == nil else { return nil }
            fields[item.name] = value
        }
        guard let name = fields["name"], LayoutLook.isThemeName(name) else { return nil }
        guard Self.colorKeys.contains(where: { fields[$0] != nil }) else {
            guard known(name) else { return nil }
            kind = .builtIn(name)
            return
        }
        guard let background = Self.color(fields["background"]), let foreground = Self.color(fields["foreground"]),
              let selection = Self.color(fields["selection"]), let ansiText = fields["ansi"] else { return nil }
        var cursor: UInt32?
        if let text = fields["cursor"] {
            guard let value = Self.color(text) else { return nil }
            cursor = value
        }
        let parts = ansiText.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 16 else { return nil }
        var ansi: [UInt32] = []
        for part in parts {
            guard let value = Self.color(part) else { return nil }
            ansi.append(value)
        }
        let made = LookTheme(background: background, foreground: foreground, selection: selection, cursor: cursor, ansi: ansi)
        // Through the same reader a theme file goes through, so the link can't hold what a file couldn't.
        guard let theme = try? LookTheme.read(Data(made.fileText.utf8)), theme == made else { return nil }
        kind = .custom(name: name, theme: theme)
    }

    init(kind: Kind) {
        self.kind = kind
    }

    /// Six hex digits, no `#`.
    static func color(_ text: String?) -> UInt32? {
        guard let text, text.utf8.count == 6, text.utf8.allSatisfy({ byte in
            (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }) else { return nil }
        return UInt32(text, radix: 16)
    }

    /// The link for a theme: a gallery theme by name, any other with its colors.
    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = Self.host
        switch kind {
        case .builtIn(let name):
            parts.queryItems = [URLQueryItem(name: "name", value: name)]
        case .custom(let name, let theme):
            func hex(_ value: UInt32) -> String { String(format: "%06x", value) }
            var items = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "background", value: hex(theme.background)),
                         URLQueryItem(name: "foreground", value: hex(theme.foreground)), URLQueryItem(name: "selection", value: hex(theme.selection))]
            if let cursor = theme.cursor { items.append(URLQueryItem(name: "cursor", value: hex(cursor))) }
            items.append(URLQueryItem(name: "ansi", value: theme.ansi.map(hex).joined(separator: ",")))
            parts.queryItems = items
        }
        return parts.url!
    }
}
