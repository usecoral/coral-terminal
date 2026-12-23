import AppKit
import SwiftUI

/// ST2 Appearance: Light or Dark, the theme every surface shows (Figma TH1), tabs, terminal text and the cursor.
struct AppearancePage: View {
    @Bindable var settings: TerminalSettings

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private typealias K = TerminalSettings.Key
    private typealias S = TerminalSettings

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    var body: some View {
        // What the layout in use sets itself (L7): the row it takes over says so, in the row's own second line.
        let set = LookNote.current
        let trial = ThemeTrial.shared
        let folder = YoursLayout.shared.folder
        SettingsPageView(page: .appearance) {
            // TG1: every change on this page shows here at once; Random's note slides out from under it (TG3).
            VStack(alignment: .leading, spacing: 10) {
                ThemePreview(settings: settings, folder: folder)
                if let roll = trial.roll {
                    RandomNote(roll: roll, dark: showsDark, folder: folder)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: trial.roll == nil)
            ConfigProblemLine(text: settings.configProblem)
            // The layouts (L9, Figma Z1): only in a build that places views, as everything of theirs is.
            if PartsRunnerClient.isAvailable {
                SettingsSection("Layout") {
                    LayoutCards(store: .shared)
                    SettingsDivider()
                    SettingsRow(LayoutCards.resetRow) {
                        Keycap("⌃⌥⇧ esc")
                            .accessibilityLabel("Control Option Shift Escape")
                    }
                    if HerdrBringIn.isBuilt {
                        SettingsDivider()
                        SettingsRow(LayoutCards.herdrRow) {
                            CTButton("Import…") { WorkspaceUI.openHerdrFromSettings() }
                                .fixedSize()
                        }
                    }
                    SettingsDivider()
                    SettingsRow(Self.layoutsGalleryRow) { GalleryButton(kind: "layouts", url: CoralAction.galleryLayouts) }
                }
            }
            SettingsSection("Look") {
                SettingsSegmentRow(id: K.theme, choices: [(S.ThemeChoice.light, "Light"), (.dark, "Dark"),
                                                          (.matchMac, "Match Mac")],
                                   selection: animated($settings.theme), detail: oneSided)
                SettingsDivider()
                VStack(spacing: 0) {
                    SettingsRow(id: K.colorTheme, label: "Theme", detail: Self.themeDetail) {
                        CTButton("\u{2684} Random") { trial.rollAgain(dark: showsDark) }
                            .accessibilityLabel("Random theme")
                            .accessibilityHint("Tries one of the gallery's themes in every window")
                    }
                    // Search's "More themes" row lands here, over the grid and its More themes tile.
                    .alsoPulses(K.addedThemes)
                    ThemeCards(settings: settings, folder: folder)
                        .padding(.top, -6)
                }
                .id(K.colorTheme)
                // TH1: themes others made, on Coral's site.
                SettingsDivider()
                SettingsRow(Self.themesGalleryRow) { GalleryButton(kind: "themes", url: CoralAction.galleryThemes) }
            }
            SettingsSection("Tabs") {
                SettingsSegmentRow(id: K.tabsPlacement, choices: [(S.TabsPlacement.side, "On the side"),
                                                                  (.top, "On top")],
                                   selection: animated(Binding(get: { settings.tabsPlacement },
                                                               set: { settings.showTabs($0) })))
            }
            SettingsSection("Text") {
                SettingsMenuRow(id: K.terminalFont, selection: animated($settings.terminalFont),
                                detail: set?.font ?? (settings.terminalFont == nil ? Self.fromTheme : nil)) {
                    Text("From the " + (set?.fontName.map { "layout (\($0))" } ?? (BundledFonts.hasTerminal ? "theme (\(BundledFonts.terminal))" : "engine")))
                        .tag(String?.none)
                    ForEach(fontChoices, id: \.self) { family in
                        Text(family).tag(String?.some(family))
                    }
                }
                SettingsDivider()
                SettingsRow(id: K.terminalFontSize, label: SettingsIndex.row(K.terminalFontSize)?.label ?? "Size",
                            detail: set?.size ?? SettingsIndex.row(K.terminalFontSize)?.detail) {
                    SizeStepper(size: animated($settings.terminalFontSize))
                }
                SettingsDivider()
                SettingsSegmentRow(id: K.chatText, choices: [(S.ChatText.smaller, "Smaller"), (.standard, "Default"),
                                                             (.larger, "Larger")],
                                   selection: animated($settings.chatText))
                SettingsDivider()
                SettingsRow(K.chatWidth) {
                    SizeStepper(size: animated($settings.chatWidth), range: S.chatWidths, by: 40, name: "Chat width",
                                less: "Narrower", more: "Wider")
                }
            }
            SettingsSection("Cursor") {
                SettingsSegmentRow(id: K.cursorShape, choices: [(S.CursorShape.block, "Block"), (.bar, "Bar"),
                                                                (.underline, "Underline")],
                                   selection: animated($settings.cursorShape))
                SettingsDivider()
                SettingsToggleRow(id: K.cursorBlink, isOn: animated($settings.cursorBlink))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: settings.configProblem)
        // Nothing tried stays once the page goes (Settings closing says so too: `SettingsWindowController`).
        .onDisappear { trial.back() }
        .trustSheet(item: Binding(get: { trial.offer }, set: { trial.offer = $0 })) { offer in
            ThemeLinkSheet(link: offer.link, settings: settings, folder: folder) { trial.offer = nil }
        }
    }

    /// Under Theme (TG1).
    nonisolated static let themeDetail = "Click to use it. Every window changes at once."

    /// The side the windows show now, for Random: a theme with one side keeps them on it.
    private var showsDark: Bool {
        let pick: LayoutLook.ThemeChoice? = if let trying = ThemeTrial.shared.trying { trying } else { settings.colorTheme }
        return LookThemes.shared.shownSide(pick, dark: ThemePreview.dark(settings, scheme: scheme), in: YoursLayout.shared.folder).dark
    }

    nonisolated static let layoutsGalleryRow = "appearance.layoutsGallery"
    nonisolated static let themesGalleryRow = "appearance.themesGallery"

    /// The Mac's fixed-pitch families (Coral's bundled Hack among them), plus the saved one when it is gone, so the
    /// menu can still show it. Picking Hack here keeps it over every theme and layout.
    private var fontChoices: [String] {
        var families = FixedPitchFonts.families
        if let saved = settings.terminalFont, !families.contains(saved) { families.append(saved) }
        return families
    }

    /// Under Terminal font while none is picked.
    static let fromTheme = "From the theme. Pick a font to keep your own over every theme."

    /// Under Appearance, when the theme picked has one side and keeps the windows on it.
    private var oneSided: String? {
        guard case .one(let name)? = settings.colorTheme, CoralTheme(name: name) == nil,
              let theme = LookThemes.shared.theme(name, in: YoursLayout.shared.folder),
              !Theme.contrasted(NSApp.effectiveAppearance) else { return nil }
        return "\u{201C}\(BundledThemes.title(name))\u{201D} is \(theme.isLight ? "light" : "dark") only, so windows stay \(theme.isLight ? "light" : "dark") while it is on."
    }

    private func animated<T>(_ binding: Binding<T>) -> Binding<T> {
        settingsAnimated(binding, reduceMotion: reduceMotion)
    }
}

/// What the layout in use decides in place of a setting (L7, docs/36 §10.9): one line under the row it takes over,
/// so a setting that changes nothing says why. The layout's name is its own word inside Coral's sentence, in quotes,
/// held as the list holds it (`LayoutEntry.title`). Its theme isn't one of them: switching to it moves the pick
/// (`ThemeCards`), and a font the person picked stays over the layout's.
struct LookNote: Equatable {
    /// Under Terminal font and Size.
    var font: String?
    var size: String?
    /// The layout's font, for the font menu's first row while the person picked none.
    var fontName: String?

    @MainActor static var current: LookNote? {
        let store = YoursLayout.shared
        guard PartsRunnerClient.isAvailable, store.chosen != nil,
              let look = LookThemes.shared.shown(for: store.shown, fonts: true, in: store.folder, picked: .some(TerminalSettings.shared.colorTheme),
                                                 ownFont: TerminalSettings.shared.terminalFont != nil) else { return nil }
        // With Increase Contrast on a look's colors are off, and the window follows Settings again.
        return LookNote(title: store.chosenEntry.title, look: look, contrasted: Theme.contrasted(NSApp.effectiveAppearance))
    }

    init?(title: String, look: ShownLook, contrasted: Bool) {
        let words = "The layout \u{201C}\(title)\u{201D} sets this while it is on."
        if let name = look.font {
            font = "From the layout \u{201C}\(title)\u{201D}. Pick a font to keep your own over it."
            fontName = name
        }
        if look.fontSize != nil { size = words }
        guard font != nil || size != nil else { return nil }
    }
}

/// The Mac's fixed-pitch font families, sorted, read once.
@MainActor
enum FixedPitchFonts {
    static let families: [String] = {
        let manager = NSFontManager.shared
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        var seen = Set<String>()
        for name in names {
            if let family = NSFont(name: name, size: 13)?.familyName { seen.insert(family) }
        }
        return seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()
}

/// "−  13 pt  +" in one small capsule, 9 to 24 pt in steps of 1 unless told otherwise. VoiceOver adjusts it with swipes.
struct SizeStepper: View {
    @Binding var size: Double

    var range: ClosedRange<Double> = TerminalSettings.fontSizes
    var by: Double = 1
    var name = "Size"
    var less = "Smaller"
    var more = "Larger"

    var body: some View {
        HStack(spacing: 0) {
            step("−", by: -by, label: less)
                .disabled(size <= range.lowerBound)
            Text("\(Int(size)) pt")
                .font(TypeScale.caption.monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .frame(minWidth: 44)
                .contentTransition(.numericText(value: size))
            step("+", by: by, label: more)
                .disabled(size >= range.upperBound)
        }
        .padding(.horizontal, 2)
        .background(Theme.overlay(0.06), in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(Int(size)) points")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: size = min(size + by, range.upperBound)
            case .decrement: size = max(size - by, range.lowerBound)
            @unknown default: break
            }
        }
    }

    private func step(_ glyph: String, by delta: Double, label: String) -> some View {
        Button {
            size = min(max(size + delta, range.lowerBound), range.upperBound)
        } label: {
            Text(glyph)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textStrong)
                .frame(width: 24, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}

/// "Browse the gallery ↗" (Figma TH1): the gallery on Coral's site in the browser, on the kind's tab.
private struct GalleryButton: View {
    let kind: String
    let url: String

    var body: some View {
        CTButton("Browse the gallery ↗") {
            if let link = URL(string: url) { NSWorkspace.shared.open(link) }
        }
        .accessibilityLabel("Browse the gallery, opens \(kind) on usecoral.app")
    }
}
