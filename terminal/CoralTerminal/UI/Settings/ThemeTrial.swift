import AppKit
import Observation
import SwiftUI

/// A theme being tried (Figma TG2, TG3): every window and the preview show it over the pick, and nothing changes for
/// good until the person keeps or uses it. Random rolls one of the side shown now; More themes tries the highlighted
/// row. Leaving Settings › Appearance or closing Settings puts the pick back (`back`).
@MainActor @Observable
final class ThemeTrial {
    static let shared = ThemeTrial()

    /// What every window shows in place of the pick (`.some(nil)`: Coral's own); nil while nothing is tried. A gallery
    /// theme is tried by its one side, so the window shows it whatever Appearance says.
    private(set) var trying: LayoutLook.ThemeChoice??

    /// Random's run: the theme it shows, how many it rolled, and the dice's turns.
    struct Roll: Equatable {
        var slug: String
        var count: Int
    }
    private(set) var roll: Roll?

    /// A theme link waiting for the person's yes (TG4, TG4b): the sheet over Settings › Appearance.
    struct Offer: Identifiable {
        let id = UUID()
        let link: ThemeLink
    }
    var offer: Offer?
    /// More themes (TG2) is open over Settings.
    var moreShown = false

    @ObservationIgnored private var random = SystemRandomNumberGenerator()

    /// Random (TG3): one of the gallery's themes of the side shown now, never the one it showed last.
    func rollAgain(dark: Bool) {
        let candidates = BundledThemes.all.filter { $0.isLight == !dark }.map(\.slug)
        guard let slug = ThemeRoll.next(from: candidates, after: roll?.slug, using: &random) else { return }
        roll = Roll(slug: slug, count: (roll?.count ?? 0) + 1)
        trying = .some(.one(slug))
    }

    /// More themes' highlighted row, tried in every window; nil stops trying.
    func tryTheme(_ slug: String?) {
        roll = nil
        trying = slug.map { .some(.one($0)) }
    }

    /// Back: the pick shows again, as it was all along.
    func back() {
        trying = nil
        roll = nil
    }

    /// Keep (TG3): Random's theme becomes the pick on its side, and a tile of the grid.
    func keep(_ settings: TerminalSettings = .shared) {
        guard let roll else { return }
        use(roll.slug, settings)
    }

    /// Use for Dark / Light (TG2), Keep: the gallery theme `slug` sets its own side of the pick, the other side stays,
    /// and it joins the grid.
    func use(_ slug: String, _ settings: TerminalSettings = .shared) {
        guard let theme = BundledThemes.theme(slug) else { return }
        settings.colorTheme = Self.using(slug, light: theme.isLight, over: settings.colorTheme)
        settings.addTheme(slug)
        back()
    }

    /// The pick once `name` (a gallery theme, a theme file, one of Coral's own) sets its side.
    static func using(_ name: String, light: Bool, over pick: LayoutLook.ThemeChoice?) -> LayoutLook.ThemeChoice? {
        ThemeSides.use(name, light: light, over: pick) { LookThemes.shared.theme($0, in: YoursLayout.shared.folder)?.isLight }
    }

    /// A link that waits for More themes to go before its sheet shows: two sheets at once, one would be lost.
    @ObservationIgnored private var waiting: ThemeLink?
    /// Brings Settings › Appearance forward for a link (the tests make it nothing).
    @ObservationIgnored var openAppearance: () -> Void = {
        // A quiet Debug run (a capture) stays behind the person's windows.
        SettingsWindowController.shared.show(page: .appearance, activate: !QuietRun.isOn)
    }

    /// A link Coral read: Settings › Appearance opens with the sheet that asks. A theme being tried goes back first,
    /// and More themes closes before it. False, and nothing changes, while another ask is up there (a link's sheet,
    /// another sheet of Settings): a page can't replace what the person is answering, nor keep pulling Coral forward.
    @discardableResult
    func receive(_ link: ThemeLink, sheetUp: Bool = SettingsWindowController.shared.settingsWindow?.attachedSheet != nil) -> Bool {
        guard offer == nil, waiting == nil, moreShown || !sheetUp else { return false }
        back()
        openAppearance()
        if moreShown {
            waiting = link
            moreShown = false
        } else {
            offer = Offer(link: link)
        }
        return true
    }

    /// More themes is gone: a link that waited shows now, on the next turn of the run loop.
    func moreDismissed() {
        guard let link = waiting else { return }
        waiting = nil
        Task { @MainActor in self.offer = Offer(link: link) }
    }
}

// MARK: The preview

/// The top of Settings › Appearance (TG1): a little agent session in the colors of the side shown now, the terminal's
/// font, size and cursor, so every change there shows at once without scrolling. It follows the pick, a theme being
/// tried and Appearance.
struct ThemePreview: View {
    @Bindable var settings: TerminalSettings
    let folder: ConfigFolder

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trial = ThemeTrial.shared
        let pick: LayoutLook.ThemeChoice? = if let trying = trial.trying { trying } else { settings.colorTheme }
        let shown = LookThemes.shared.shownSide(pick, dark: Self.dark(settings, scheme: scheme), in: folder)
        let title = Self.title(shown.name, dark: shown.dark)
        let font = settings.terminalFont ?? (BundledFonts.hasTerminal ? BundledFonts.terminal : "Menlo")
        let size = Int(settings.terminalFontSize)
        let cursor = switch settings.cursorShape {
        case .block: "Block"
        case .bar: "Bar"
        case .underline: "Underline"
        }
        ZStack {
            scene(shown.colors, title: title, font: font, size: size, cursor: cursor)
                .id(shown.colors)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.15), value: shown.colors)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of \(title), \(font) \(size) point")
    }

    /// Whether Settings put the windows on Dark now.
    static func dark(_ settings: TerminalSettings, scheme: ColorScheme) -> Bool {
        switch settings.theme {
        case .light: false
        case .dark: true
        case .matchMac: scheme == .dark
        }
    }

    /// "Catppuccin Mocha"; Coral's own by the name of its side.
    static func title(_ name: String, dark: Bool) -> String {
        switch CoralTheme(name: name) {
        case .coral?: dark ? "Charcoal" : "Coral Light"
        case .black?: dark ? "Black" : "Coral Light"
        case nil: BundledThemes.title(name)
        }
    }

    private func scene(_ colors: TerminalColors, title: String, font: String, size: Int, cursor: String) -> some View {
        func color(_ hex: UInt32) -> Color { TerminalColors.color(hex) }
        let text = color(colors.foreground), dim = color(colors.palette[8]), blue = color(colors.palette[4])
        let green = color(colors.palette[2]), red = color(colors.palette[1]), yellow = color(colors.palette[3])
        let mono = Font.custom(font, size: CGFloat(settings.terminalFontSize))
        let prompt = Text("~/core-api").foregroundStyle(blue) + Text(" $ ").foregroundStyle(dim)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(green).frame(width: 7, height: 7)
                Text("core-api \u{B7} Claude").foregroundStyle(text)
                Spacer(minLength: 12)
                Text("\(title) \u{B7} \(font) \(size) pt \u{B7} \(cursor)").foregroundStyle(dim).lineLimit(1)
            }
            .font(TypeScale.small)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(text.opacity(0.04))
            Rectangle().fill(text.opacity(0.08)).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                prompt + Text("claude").foregroundStyle(text)
                Text("\u{25CF} ").foregroundStyle(color(colors.palette[5])) + Text("Fixed the flaky auth test. 2 files changed.").foregroundStyle(text)
                Text("  auth.test.ts ").foregroundStyle(dim) + Text("+12 ").foregroundStyle(green) + Text("\u{2212}3").foregroundStyle(red)
                Text("- expect(token).toBe(true)").foregroundStyle(red)
                Text("+ expect(token).toBeValid()").foregroundStyle(green)
                Text("\u{2713} ").foregroundStyle(green) + Text("41 passed").foregroundStyle(text) + Text(" \u{B7} 0.8s").foregroundStyle(dim)
                Text("? ").foregroundStyle(yellow) + Text("Run the migration now? ").foregroundStyle(text) + Text("(y/n)").foregroundStyle(dim)
                HStack(spacing: 0) {
                    prompt
                    PreviewCursor(shape: settings.cursorShape, blinks: settings.cursorBlink && !reduceMotion,
                                  color: color(colors.cursor), size: CGFloat(settings.terminalFontSize))
                }
            }
            .font(mono)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(colors.background))
    }
}

/// The preview's cursor, in the shape picked, blinking when it blinks (never with Reduce Motion on).
private struct PreviewCursor: View {
    let shape: TerminalSettings.CursorShape
    let blinks: Bool
    let color: Color
    let size: CGFloat

    var body: some View {
        if blinks {
            TimelineView(.periodic(from: .now, by: 0.6)) { context in
                mark.opacity(Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0 ? 1 : 0)
            }
        } else {
            mark
        }
    }

    private var mark: some View {
        let width = size * 0.6, height = size * 1.2
        return ZStack(alignment: .bottomLeading) {
            Color.clear.frame(width: width, height: height)
            switch shape {
            case .block: Rectangle().fill(color).frame(width: width, height: height)
            case .bar: Rectangle().fill(color).frame(width: 2, height: height)
            case .underline: Rectangle().fill(color).frame(width: width, height: 2)
            }
        }
    }
}

// MARK: Random's note

/// "Trying Kanagawa Wave" under the preview (TG3), with Back, Another and Keep, and the way to make it one's own.
struct RandomNote: View {
    let roll: ThemeTrial.Roll
    let dark: Bool
    let folder: ConfigFolder

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saving = false

    var body: some View {
        let theme = BundledThemes.theme(roll.slug)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\u{2684}")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(roll.count) * 180))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: roll.count)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trying \(theme?.title ?? roll.slug)")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.opacity)
                    Text("\(theme?.sides ?? "") \u{B7} \(roll.count) of \(BundledThemes.all.count)")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                        .contentTransition(.numericText(value: Double(roll.count)))
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                CTButton("Back") { ThemeTrial.shared.back() }
                    .accessibilityHint("Puts your theme back")
                CTButton("\u{2684} Another") { ThemeTrial.shared.rollAgain(dark: dark) }
                    .accessibilityLabel("Another")
                    .accessibilityHint("Tries another theme")
                CTButton("Keep", style: .coral) { ThemeTrial.shared.keep() }
                    .accessibilityHint("Uses this theme and adds it to your themes")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            if PartsRunnerClient.isAvailable, let theme {
                HStack(spacing: 4) {
                    Text("Or")
                    Button("Save as my theme\u{2026}") { saving = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.coralText)
                        .popover(isPresented: $saving, arrowEdge: .bottom) {
                            SaveThemePopover(theme: theme, folder: folder) { saving = false }
                        }
                    Text("to change its colors.")
                }
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Random theme")
    }
}

/// "Save as my theme" (TG3): a copy in `themes/` the person can change by hand or by asking an agent. Never over a
/// file that is there: the name gets -2, -3.
struct SaveThemePopover: View {
    let theme: BundledTheme
    let folder: ConfigFolder
    let done: () -> Void

    @State private var name = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        let valid = LayoutLook.isThemeName(name)
        VStack(alignment: .leading, spacing: 10) {
            Text("Save as my theme")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .focused($focused)
                .onSubmit { if valid { save() } }
                .accessibilityLabel("Theme name")
            Text(failed ? "Couldn\u{2019}t write the file. Try another name." : valid || name.isEmpty
                 ? "A copy in themes/ you can change, by hand or by asking an agent."
                 : "Letters, digits, - and _, up to 40.")
                .font(TypeScale.small)
                .foregroundStyle(failed || !(valid || name.isEmpty) ? Theme.failure : Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                CTButton("Cancel", action: done)
                    .keyboardShortcut(.cancelAction)
                CTButton("Save", style: .coral, action: save)
                    .disabled(!valid)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            name = String((theme.slug + "-mine").prefix(40))
            focused = true
        }
    }

    private func save() {
        guard LayoutLook.isThemeName(name),
              let saved = PartFiles.addTheme(named: name, in: folder, text: theme.theme.fileText, taken: ThemeNames.reserved) else {
            failed = true
            return
        }
        LookThemes.shared.look()
        let settings = TerminalSettings.shared
        settings.colorTheme = ThemeTrial.using(saved, light: theme.isLight, over: settings.colorTheme)
        ThemeTrial.shared.back()
        done()
    }
}

/// The names a theme file Coral writes may not take: Coral's own and the gallery's, which a file would hide.
@MainActor
enum ThemeNames {
    /// By any case: the folder's file system may not tell "Nord.json" from "nord.json", and a file wins over the
    /// gallery's theme of its name.
    static func reserved(_ name: String) -> Bool {
        let folded = name.lowercased()
        return CoralTheme(name: folded) != nil || BundledThemes.theme(folded) != nil
    }
}
