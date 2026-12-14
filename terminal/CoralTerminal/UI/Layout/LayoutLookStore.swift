import AppKit
import CoralParts
import Foundation
import Observation

// A layout's look, from what its file says to what a window shows (plan P4.2 L7, docs/36 §10.9): the themes it names
// are read from `themes/`, its colors are made and held (`LookPalette`), its fonts are looked for.

/// The themes the looks on screen name, read from `themes/` and read again when the folder changes.
@MainActor
@Observable
final class LookThemes {
    static let shared = LookThemes()

    /// Counts the times there was reason to look at the files again: the app came forward, or a theme or a font of the
    /// folder changed (`YoursLayout`'s watcher says so). A window's look follows it.
    private(set) var looks = 0
    @ObservationIgnored private var read: [Key: Read] = [:]
    @ObservationIgnored private var forward: (any NSObjectProtocol)?

    private struct Key: Hashable {
        var folder: String
        var name: String
    }

    private struct Read {
        var looks: Int
        var stamp: PartFiles.LayoutListing.Stamp?
        var theme: LookTheme?
        /// Why it didn't load, when it didn't.
        var problem: String?
    }

    init() {
        forward = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    func look() { looks += 1 }

    /// The theme called `name`: the person's file of that name, else the gallery's theme of that slug
    /// (`BundledThemes`), else nil. Files are read only where `files` (a build that places views, as layouts are); the
    /// gallery's need none. A file is read once and again only when it changed. Reading writes nothing: why a theme
    /// isn't shown is said by `say`, for a layout in use.
    func theme(_ name: String, in folder: ConfigFolder, files: Bool = PartsRunnerClient.isAvailable) -> LookTheme? {
        guard files else { return BundledThemes.theme(name)?.theme }
        return file(name, in: folder) ?? BundledThemes.theme(name)?.theme
    }

    /// `themes/<name>.json` as a theme, or nil when it isn't there or isn't one.
    private func file(_ name: String, in folder: ConfigFolder) -> LookTheme? {
        let key = Key(folder: folder.url.path, name: name)
        if let known = read[key], known.looks == looks { return known.theme }
        let stamp = PartFiles.themeStamp(name, in: folder)
        if let known = read[key], stamp != nil, known.stamp == stamp {
            read[key]?.looks = looks
            return known.theme
        }
        var theme: LookTheme?
        var problem: String?
        var data: Data?
        do {
            data = try PartFiles.theme(name, in: folder)
        } catch {
            problem = error.description
        }
        if let data {
            do {
                theme = try LookTheme.read(data)
            } catch {
                problem = error.words
            }
        } else if problem == nil, BundledThemes.theme(name) == nil {
            problem = "a layout names the theme \"\(name)\" and there is no themes/\(name).json"
                + (Self.herdrs.contains(name) ? " (\(name) is one of herdr's own four: bring its colors as a file)" : "")
        }
        read[key] = Read(looks: looks, stamp: stamp, theme: theme, problem: problem)
        return theme
    }

    /// Drops what was read from `folder` (a share's private copy, read once for its picture).
    func forget(_ folder: ConfigFolder) {
        read = read.filter { $0.key.folder != folder.url.path }
    }

    // MARK: Why a theme isn't shown

    /// The reasons as they stand beside the themes (`themes/<name>.error`), by theme: nil inside for one that was
    /// looked at and has none. What this run never looked at is not in it.
    @ObservationIgnored private var noted: [Key: String?] = [:]
    /// The themes each window's layout names.
    @ObservationIgnored private var named: [ObjectIdentifier: Set<Key>] = [:]
    @ObservationIgnored private var folders: [String: ConfigFolder] = [:]

    /// Says why the themes `layout` names are not shown, beside each as `themes/<name>.error`, as a layout's reason
    /// is said: one that isn't there or isn't a theme, and one named for the appearance it is not of. A reason goes
    /// once its theme shows, or once no window's layout names the theme. `layout` nil: this window names none (it is
    /// gone, or its layout only shows behind the list and was never kept: nothing is written for such a layout).
    func say(_ layout: CoralLayout?, by window: ObjectIdentifier, in folder: ConfigFolder) {
        folders[folder.url.path] = folder
        var reasons: [Key: String?] = [:]
        func add(_ name: String, light: Bool?) {
            // Coral's own need no file: nothing to say.
            guard CoralTheme(name: name) == nil else { return }
            let key = Key(folder: folder.url.path, name: name)
            let shown = theme(name, in: folder)
            var reason = read[key]?.problem
            if reason == nil, let light, let shown, shown.isLight != light {
                reason = "a layout names \"\(name)\" as its \(light ? "light" : "dark") theme and its background is \(light ? "dark" : "light"): a theme is light or dark by its background"
            }
            // Named twice (the same theme for both), the first reason stands.
            if let known = reasons[key], known != nil { return }
            reasons[key] = reason
        }
        switch layout?.root.look.theme {
        case .one(let name)?: add(name, light: nil)
        case .pair(let light, let dark)?:
            add(light, light: true)
            add(dark, light: false)
        case nil: break
        }
        named[window] = reasons.isEmpty ? nil : Set(reasons.keys)
        for (key, reason) in reasons { note(reason, key) }
        // What this run said of a theme no window's layout names any more is taken away.
        for (key, reason) in noted where reason != nil && !named.values.contains(where: { $0.contains(key) }) { note(nil, key) }
    }

    private func note(_ reason: String?, _ key: Key) {
        if let known = noted[key], known == reason { return }
        guard let folder = folders[key.folder] else { return }
        noted[key] = .some(reason)
        PartFiles.setThemeError(reason.map { "error: theme: \($0)\n" }, name: key.name, in: folder)
    }

    /// The themes herdr has without a file. Coral has none: a look that names one brings it.
    static let herdrs = ["graphite", "ink", "moss", "paper"]

    // MARK: A layout's look

    /// The look a window shows for `layout`, or nil when it says none that changes anything. `fonts`: whether the
    /// fonts it brings may be used (not for a layout that only shows behind the list and was never kept). `picked`:
    /// the theme the person picked (Settings › Appearance › Theme), which a window shows in place of the one its
    /// layout names; `.some(nil)` is Coral's own. Nil: the layout's own theme, as the small drawings of a layout show
    /// it. `ownFont`: the person picked a terminal font, which stays over the layout's.
    func shown(for layout: CoralLayout, fonts: Bool, in folder: ConfigFolder, picked: LayoutLook.ThemeChoice?? = nil,
               ownFont: Bool = false) -> ShownLook? {
        let said = layout.root.look
        let choice: LayoutLook.ThemeChoice? = if let picked { picked } else { said.theme }
        guard !said.isEmpty || choice != nil else { return nil }
        var shown = ShownLook()
        let colors = said.colors ?? [:]
        /// What one side shows: a theme file of that side, or one of Coral's own, with the layout's `colors` over it.
        func side(_ name: String, dark: Bool, file: LookTheme?) -> LookColors? {
            if let own = CoralTheme(name: name) {
                let over = own.colors(dark: dark).merging(colors) { _, layout in layout }
                return over.isEmpty ? nil : LookPalette.colors(theme: nil, said: over, dark: dark)
            }
            guard let file, file.isLight != dark else {
                return colors.isEmpty ? nil : LookPalette.colors(theme: nil, said: colors, dark: dark)
            }
            return LookPalette.colors(theme: file, said: colors, dark: dark)
        }
        switch choice {
        case .one(let name)?:
            if CoralTheme(name: name) != nil {
                // One of Coral's own has both sides: the window follows Settings.
                shown.light = side(name, dark: false, file: nil)
                shown.dark = side(name, dark: true, file: nil)
            } else if let theme = theme(name, in: folder) {
                // One theme file: the window is light or dark with it, whatever Settings say.
                let dark = !theme.isLight
                shown.forcesDark = dark
                let made = LookPalette.colors(theme: theme, said: colors, dark: dark)
                if dark { shown.dark = made } else { shown.light = made }
            } else if !colors.isEmpty {
                shown.light = LookPalette.colors(theme: nil, said: colors, dark: false)
                shown.dark = LookPalette.colors(theme: nil, said: colors, dark: true)
            }
        case .pair(let light, let dark)?:
            // Each half shows in its own appearance, and only a theme of that appearance: a dark theme named as the
            // light one would put Coral's dark words on it.
            shown.light = side(light, dark: false, file: CoralTheme(name: light) == nil ? theme(light, in: folder) : nil)
            shown.dark = side(dark, dark: true, file: CoralTheme(name: dark) == nil ? theme(dark, in: folder) : nil)
        case nil:
            if !colors.isEmpty {
                shown.light = LookPalette.colors(theme: nil, said: colors, dark: false)
                shown.dark = LookPalette.colors(theme: nil, said: colors, dark: true)
            }
        }
        // A font is used when it is there to draw with: on the Mac, or among the ones the look brought. One that
        // isn't leaves Coral's own, so nothing is drawn in a fallback the layout never chose.
        _ = LookFonts.shared.changes
        if fonts {
            if !ownFont, let font = said.font, !LookFont.isSystem(font), LookFont.isAvailable(font) { shown.font = font }
            if let font = said.uiFont, !LookFont.isSystem(font), LookFont.isAvailable(font) { shown.uiFont = font }
        }
        shown.fontSize = said.fontSize
        shown.terminalPadding = said.terminalPadding
        if let opacity = said.terminalOpacity, opacity < 1 {
            shown.terminalOpacity = opacity
            let behind = layout.root.canvasBackground
            shown.lightOpacityFloor = Self.opacityFloor(shown.light, behind: behind, dark: false)
            shown.darkOpacityFloor = Self.opacityFloor(shown.dark, behind: behind, dark: true)
        }
        return shown.isEmpty ? nil : shown
    }

    /// The least of the terminal's own background that shows in one appearance of a look, for what a layout puts
    /// behind the open tab: the frame's `background` (L8), or Coral's card when it says none.
    static func opacityFloor(_ colors: LookColors?, behind: LayoutPaint.Background?, dark: Bool) -> Double {
        let terminal = colors?.terminal ?? (dark ? .dark : .light)
        func shade(_ color: LayoutColor) -> LayoutContrast.Shade {
            if let shade = color.shade { return shade }
            if case .named(let name) = color, let slot = LookSlot(rawValue: name) { return colors?.shade(slot, dark: dark) ?? slot.ownShade(dark: dark) }
            // The one name that is no slot is the mark of what needs the person.
            return LayoutContrast.Shade(hex: 0xFFB224)
        }
        let card = colors?.shade(.canvas, dark: dark) ?? LookSlot.canvas.ownShade(dark: dark)
        let hull: LayoutContrast.Hull
        switch behind {
        case nil:
            hull = LayoutContrast.Hull(card)
        case .color(let color)?:
            // A see-through color shows what the layout paints behind the canvas, which may be anything.
            hull = LayoutContrast.Hull.anything.under(shade(color))
        case .gradient(let stops, _)?:
            let each = stops.map { LayoutContrast.Hull.anything.under(shade($0)) }
            hull = each.dropFirst().reduce(each.first ?? .anything) { $0.with($1) }
        case .picture?:
            hull = .anything
        }
        return LookPalette.opacityFloor(terminal: terminal, behind: hull)
    }
}

extension LayoutNode {
    /// What the layout puts behind the open tab's sides: the `background` of the canvas block's frame (L8).
    var canvasBackground: LayoutPaint.Background? {
        var found: LayoutPaint.Background?
        walk { node, _ in
            if node.kind == .block(.canvas) { found = node.pane?.background }
        }
        return found
    }
}

extension ShownLook {
    /// How much of what is behind the terminal its own background covers in one appearance: what the layout said,
    /// never under the least that keeps the terminal's own words read, and all of it with Increase Contrast on.
    func opacity(dark: Bool, contrasted: Bool) -> Double {
        guard let said = terminalOpacity, !contrasted else { return 1 }
        return max(said, dark ? darkOpacityFloor : lightOpacityFloor)
    }

    /// The lines a look adds to the engine's own for the terminals of a window that shows it: its colors, font and
    /// size, and how see-through its background is. Nil when it changes nothing of the terminal's.
    func engineLines(dark: Bool, contrasted: Bool) -> String? {
        var lines: [String] = []
        // With Increase Contrast on a look's colors are off, the terminal's too.
        // Said also when they are Coral's own of this appearance, for a look that turns the window: the engine's own
        // config has the colors of the app's appearance, which may be the other one.
        if !contrasted, let terminal = colors(dark: dark)?.terminal, forcesDark != nil || terminal != (dark ? TerminalColors.dark : .light) {
            lines += terminal.engineLines
        }
        // A family's name is letters, digits, spaces and a few marks (`LayoutLook.isFontName`): it can't close the
        // quotes or start a line of its own.
        // The engine adds each family to a list: an empty one first starts it over, so the look's is the one drawn.
        if let font, LayoutLook.isFontName(font) { lines += ["font-family = \"\"", "font-family = \"\(font)\""] }
        if let fontSize, LayoutLook.fontSizes.contains(fontSize) {
            lines.append("font-size = " + (fontSize == fontSize.rounded() ? String(Int(fontSize)) : String(fontSize)))
        }
        let opacity = opacity(dark: dark, contrasted: contrasted)
        if opacity < 1 { lines.append("background-opacity = \(opacity)") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n") + "\n"
    }
}
