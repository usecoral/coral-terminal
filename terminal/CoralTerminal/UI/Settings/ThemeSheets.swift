import AppKit
import SwiftUI

/// More themes (Figma TG2): all of the gallery's themes, searched by name, each row in its own colors. ↑ ↓ try the
/// highlighted one in every window; Return or "Use for Dark" sets its side of the pick, the other side stays; esc or
/// Done puts back whatever was only tried.
struct MoreThemesSheet: View {
    @Bindable var settings: TerminalSettings
    let done: () -> Void

    enum Side: Hashable { case all, dark, light }

    /// The sheet's item while it is up (there is one list).
    struct Shown: Identifiable { var id: Int { 0 } }

    @State private var query = ""
    @State private var side: Side = .all
    @State private var highlight: String?
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = Self.matches(query, side: side)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("More themes")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                CTButton("Done", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 10) {
                searchField(count: rows.count, rows: rows)
                Picker("Side", selection: $side) {
                    Text("All").tag(Side.all)
                    Text("Dark").tag(Side.dark)
                    Text("Light").tag(Side.light)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Show")
            }
            list(rows)
            Text("A dark theme sets Dark, a light one sets Light. \u{2191}\u{2193} tries each in every window; esc puts yours back.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560)
        .background(Theme.card)
        .onAppear {
            fieldFocused = true
            highlight = rows.first?.slug
        }
        .onChange(of: query) { highlight = Self.matches(query, side: side).first?.slug }
        .onChange(of: side) { highlight = Self.matches(query, side: side).first?.slug }
    }

    /// The themes shown: by name, any case, with or without accents; of one side or both.
    static func matches(_ query: String, side: Side) -> [BundledTheme] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return BundledThemes.all.filter { theme in
            switch side {
            case .all: break
            case .dark: if theme.isLight { return false }
            case .light: if !theme.isLight { return false }
            }
            return words.isEmpty || theme.title.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private func searchField(count: Int, rows: [BundledTheme]) -> some View {
        HStack(spacing: 8) {
            Icon(.search, size: 13)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            TextField("Search themes", text: $query)
                .textFieldStyle(.plain)
                .font(TypeScale.body)
                .focused($fieldFocused)
                .onKeyPress(.upArrow) { step(-1, in: rows) }
                .onKeyPress(.downArrow) { step(1, in: rows) }
                .onSubmit { if let highlight { use(highlight) } }
                .accessibilityHint("Up and down arrows try each theme, Return uses it")
            Text("\(count) of \(BundledThemes.all.count)")
                .font(TypeScale.small.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText(value: Double(count)))
                .animation(reduceMotion ? nil : Motion.standard, value: count)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.sheetField, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(fieldFocused ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
    }

    private func list(_ rows: [BundledTheme]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 4) {
                    ForEach(rows) { theme in
                        row(theme).id(theme.slug)
                    }
                    if rows.isEmpty {
                        Text("No theme by that name.")
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            .frame(height: 300)
            .onChange(of: highlight) { _, slug in
                guard let slug else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(slug) }
            }
        }
    }

    private func row(_ theme: BundledTheme) -> some View {
        let lit = highlight == theme.slug
        let colors = BundledThemes.terminal(theme)
        let inUse = ThemeSides.inUse(theme.slug, in: settings.colorTheme, isLight: theme.isLight)
        let side = theme.isLight ? "Light" : "Dark"
        return HStack(spacing: 12) {
            ThemeThumb(light: theme.isLight ? colors : nil, dark: theme.isLight ? nil : colors, compact: true)
                .frame(width: 64, height: 40)
                .clipShape(.rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline(0.12), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(theme.title)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(side)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 4) {
                        ForEach(1...6, id: \.self) { index in
                            Circle().fill(TerminalColors.color(colors.palette[index])).frame(width: 7, height: 7)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if lit {
                CTButton("Use for \(side)", style: .coral) { use(theme.slug) }
                    .transition(.opacity)
            } else if inUse != nil {
                Text("\u{2713} In use \u{B7} \(side)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.coralWashBottom, in: .rect(cornerRadius: 5))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(lit ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(lit ? Theme.coralHairline : .clear, lineWidth: 1))
        .contentShape(.rect)
        .onTapGesture { move(to: theme.slug) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(theme.title), \(side)" + (inUse != nil ? ", in use" : ""))
        .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Tries it in every window")
        .accessibilityAction { move(to: theme.slug) }
        .accessibilityAction(named: "Use for \(side)") { use(theme.slug) }
    }

    private func step(_ by: Int, in rows: [BundledTheme]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .handled }
        let at = rows.firstIndex { $0.slug == highlight }
        let next = at.map { min(max($0 + by, 0), rows.count - 1) } ?? 0
        move(to: rows[next].slug)
        return .handled
    }

    private func move(to slug: String) {
        highlight = slug
        ThemeTrial.shared.tryTheme(slug)
    }

    private func use(_ slug: String) {
        ThemeTrial.shared.use(slug, settings)
    }

    private func close() {
        ThemeTrial.shared.back()
        done()
    }
}

// MARK: A link's theme

/// The sheet a theme link opens (Figma TG4, TG4b): what the link names, drawn as it would show, and one yes. A gallery
/// theme only joins the grid; a shared one becomes a theme file under a name of its own, never over one that is
/// there. The pick stays until the person picks it.
struct ThemeLinkSheet: View {
    let link: ThemeLink
    @Bindable var settings: TerminalSettings
    let folder: ConfigFolder
    let done: () -> Void

    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(heading)
                        .font(TypeScale.name)
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(subheading)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let shown {
                VStack(alignment: .leading, spacing: 6) {
                    ThemeThumb(light: shown.theme.isLight ? shown.colors : nil, dark: shown.theme.isLight ? nil : shown.colors)
                        .frame(height: 96)
                        .clipShape(.rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.12), lineWidth: 1))
                    Text(shown.theme.isLight ? "Light only" : "Dark only")
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Preview, \(shown.theme.isLight ? "light" : "dark") only")
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.mark).frame(width: 14).accessibilityHidden(true)
                        Text(line.words).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(TypeScale.caption)
                    .foregroundStyle(line.warns ? Theme.needsText : Theme.textSecondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
            HStack {
                Text(!canAdd ? "esc to close" : isCustom ? "esc to cancel" : "Return to add \u{B7} esc to cancel")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                if canAdd {
                    CTButton("Cancel", action: done)
                        .keyboardShortcut(.cancelAction)
                    // A shared theme's file takes a click: Return alone never writes what a page sent.
                    CTButton("Add theme", style: .coral, action: add)
                        .keyboardShortcut(isCustom ? nil : .defaultAction)
                } else {
                    CTButton("Close", action: done)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.card)
    }

    private struct Shown {
        let theme: LookTheme
        let colors: TerminalColors
    }

    private var shown: Shown? {
        let theme: LookTheme? = switch link.kind {
        case .builtIn(let slug): BundledThemes.theme(slug)?.theme
        case .custom(_, let theme): theme
        }
        guard let theme else { return nil }
        return Shown(theme: theme, colors: LookPalette.colors(theme: theme, said: [:], dark: !theme.isLight).terminal)
    }

    private var heading: String {
        switch link.kind {
        case .builtIn(let slug): "Add \(BundledThemes.title(slug))?"
        case .custom(let name, _): "Add \u{201C}\(name)\u{201D}?"
        }
    }

    private var subheading: String {
        switch link.kind {
        case .builtIn: "From a link"
        case .custom: "From a link. Not one of Coral\u{2019}s themes."
        }
    }

    private var isCustom: Bool {
        if case .custom = link.kind { return true }
        return false
    }

    /// A shared theme needs theme files, which only a build that places views reads.
    private var canAdd: Bool {
        if case .custom = link.kind { return PartsRunnerClient.isAvailable }
        return true
    }

    /// The name a shared theme's file would take now.
    private var freeName: String? {
        guard case .custom(let name, _) = link.kind else { return nil }
        return PartFiles.freeThemeName(name, in: folder, taken: ThemeNames.reserved)
    }

    private var lines: [(mark: String, words: String, warns: Bool)] {
        switch link.kind {
        case .builtIn(let slug):
            let there = settings.addedThemes.contains(slug)
                || BundledThemes.featured.contains { $0.pick == .one(slug) }
            return [("\u{2713}", "One of the \(BundledThemes.all.count) themes already in Coral Terminal. The link only names it.", false),
                    ("\u{25D0}", there ? "Already in your themes. Your current theme stays until you pick it."
                        : "Added to your themes. Your current theme stays until you pick it.", false)]
        case .custom(let name, let theme):
            var out: [(String, String, Bool)] = [("\u{25D0}", "Only colors came with the link: \(theme.cursor == nil ? 19 : 20) of them. Nothing else is read or run.", false)]
            guard canAdd else {
                out.append(("!", "Themes from links need Make it yours, which is off right now.", true))
                return out
            }
            if failed {
                out.append(("!", "Couldn\u{2019}t write the theme file.", true))
            } else if let free = freeName, free != name {
                let whose = ThemeNames.reserved(name) ? "Coral has a theme named \(name)." : "You already have a theme named \(name)."
                out.append(("!", "\(whose) This one is added as \u{201C}\(free)\u{201D}.", true))
            } else if freeName == nil {
                out.append(("!", "Every name like \(name) is taken. Rename one in themes/ first.", true))
            }
            return out
        }
    }

    private func add() {
        switch link.kind {
        case .builtIn(let slug):
            settings.addTheme(slug)
            done()
        case .custom(let name, let theme):
            guard PartsRunnerClient.isAvailable,
                  PartFiles.addTheme(named: name, in: folder, text: theme.fileText, taken: ThemeNames.reserved) != nil else {
                failed = true
                return
            }
            LookThemes.shared.look()
            done()
        }
    }
}
