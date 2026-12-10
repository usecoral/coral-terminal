import SwiftUI

/// Settings › Appearance › Look (Figma TH1, TH2): one tile for each theme, Coral's own first and always there. A tile
/// is a small terminal in the theme's own colors, split in two, Light on the left and Dark on the right; a theme file
/// has one side and fills its tile. A click picks it at once, and every window fades to it. "Make your own" starts a
/// request to an agent, as "Build your own" does for layouts.
///
/// A radio group: arrows move, Space picks. The pick is a ring and a check, never color alone.
struct ThemeCards: View {
    @Bindable var settings: TerminalSettings
    let folder: ConfigFolder

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ring
    @FocusState private var focused: String?

    static let cardWidth: CGFloat = LayoutCards.cardWidth
    static let thumbHeight: CGFloat = 74
    private static let makeID = "make"

    var body: some View {
        let entries = LookThemes.shared.entries(in: folder, extra: settings.colorTheme)
        let picked = LookThemes.shownEntry(settings.colorTheme, in: entries)?.id
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cardWidth, maximum: Self.cardWidth), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 14) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    card(entry, picked: entry.id == picked, place: index + 1, of: entries.count)
                }
                if PartsRunnerClient.isAvailable { makeCard }
            }
            .onMoveCommand { direction in
                move(direction, in: entries.map(\.id) + (PartsRunnerClient.isAvailable ? [Self.makeID] : []))
            }
            if let note = settings.themeSwitch {
                SwitchNote(note: note, entries: entries) { settings.colorTheme = note.before }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.15), value: picked)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: settings.themeSwitch)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme")
    }

    private func card(_ entry: ThemeEntry, picked: Bool, place: Int, of count: Int) -> some View {
        Button {
            settings.colorTheme = entry.pick
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ThemeThumb(light: entry.light, dark: entry.dark)
                    .frame(width: Self.cardWidth, height: Self.thumbHeight)
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.12), lineWidth: 1))
                    .overlay {
                        if picked {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral, lineWidth: 2)
                                .matched("ring", in: ring, enabled: !reduceMotion)
                                .transition(.opacity)
                        }
                    }
                HStack(spacing: 5) {
                    Text(entry.title)
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if picked {
                        Icon(.tick, size: 11, lineWidth: 2)
                            .foregroundStyle(Theme.coral)
                            .transition(.opacity)
                    }
                }
                Text(entry.detail)
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: Self.cardWidth, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .focused($focused, equals: entry.id)
        .contextMenu {
            // P8.2: a theme file of the person's goes to the gallery with their own gh, after Coral's sheet.
            if case .one(let name)? = entry.pick, WorkspaceWindowController.current?.ui.canShare(theme: entry.pick) == true {
                Button("Share\u{2026}") { WorkspaceUI.shareFromSettings(.theme(name), name: entry.title) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title), \(entry.sides), \(entry.detail), theme \(place) of \(count), \(picked ? "picked" : "not picked")")
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }

    private var makeCard: some View {
        Button {
            LayoutCards.build()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.hairline(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: Self.cardWidth, height: Self.thumbHeight)
                    .overlay {
                        Icon(.plus, size: 18, lineWidth: 1.5)
                            .foregroundStyle(Theme.textSecondary)
                    }
                Text("Make your own")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                Text("Ask an agent")
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(width: Self.cardWidth, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .focused($focused, equals: Self.makeID)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Make your own theme")
        .accessibilityHint("Opens a request to an agent in the window")
    }

    /// ← → (and ↑ ↓) walk the tiles, as a radio group's do.
    private func move(_ direction: MoveCommandDirection, in ids: [String]) {
        guard let current = focused, let index = ids.firstIndex(of: current) else { return }
        let step = direction == .left || direction == .up ? -1 : 1
        focused = ids[min(max(index + step, 0), ids.count - 1)]
    }
}

/// "The layout “Cockpit” switched the theme to Dusk." with the way back (Figma TH2), until the person picks a theme.
private struct SwitchNote: View {
    let note: TerminalSettings.ThemeSwitch
    let entries: [ThemeEntry]
    let back: () -> Void

    var body: some View {
        let now = LookThemes.shownEntry(TerminalSettings.shared.colorTheme, in: entries)?.title ?? "its theme"
        let before = LookThemes.shownEntry(note.before, in: entries)?.title ?? CoralTheme.coral.title
        HStack(spacing: 10) {
            Text("The layout \u{201C}\(note.layout)\u{201D} switched the theme to \(now).")
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            CTButton("Back to \(before)", action: back)
                .accessibilityHint("Puts the theme you had back")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }
}

/// A theme as a small terminal: `ls`, a folder, a passing check, a failure and the prompt, in its own colors. Light
/// on the left and Dark on the right when it has both; one side fills it.
struct ThemeThumb: View {
    let light: TerminalColors?
    let dark: TerminalColors?

    var body: some View {
        HStack(spacing: 0) {
            if let light { half(light) }
            if let dark { half(dark) }
        }
        .accessibilityHidden(true)
    }

    private func half(_ colors: TerminalColors) -> some View {
        let font = Font.custom(BundledFonts.terminal, size: 9)
        func color(_ hex: UInt32) -> Color { TerminalColors.color(hex) }
        return VStack(alignment: .leading, spacing: 4) {
            Text("ls").foregroundStyle(color(colors.foreground))
            (Text("src").foregroundStyle(color(colors.palette[4])) + Text(" ok").foregroundStyle(color(colors.palette[2])))
            (Text("\u{2717} ").foregroundStyle(color(colors.palette[1])) + Text("1").foregroundStyle(color(colors.foreground)))
            HStack(spacing: 4) {
                Text("\u{276F}").foregroundStyle(color(colors.palette[2]))
                Rectangle().fill(color(colors.cursor)).frame(width: 5, height: 10)
            }
        }
        .font(font)
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color(colors.background))
    }
}
