import SwiftUI
import UniformTypeIdentifiers

/// Settings › Appearance › Layout (plan L9, Figma Z1): one card for each layout with a small drawing of it, Coral's
/// own first and always there. A click uses a layout at once, and the window behind fades to it. "Build your own"
/// starts a request to an agent. A layout file dropped on the cards is asked about with Coral's own card (Z3) before
/// anything is copied.
///
/// A radio group: arrows move, Space picks. The pick is a ring and a check, never color alone.
struct LayoutCards: View {
    let store: YoursLayout

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ring
    @FocusState private var focused: String?
    @State private var dropping = false

    static let cardWidth: CGFloat = 133
    static let thumbHeight: CGFloat = 82
    private static let buildID = "build"
    /// The row under the cards: the key that always goes back to Coral's own (`SettingsIndex`).
    nonisolated static let resetRow = "appearance.layoutReset"
    /// The row under it: Bring in from herdr (P8.8, Figma D17.1c).
    nonisolated static let herdrRow = "appearance.layoutHerdr"

    var body: some View {
        let entries = store.entries
        let picked = store.chosenEntry.id
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cardWidth, maximum: Self.cardWidth), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 14) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                card(entry, picked: entry.id == picked, place: index + 1, of: entries.count)
            }
            buildCard
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(dropping ? Theme.coralWashTop : .clear)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.15), value: picked)
        .animation(Motion.hover, value: dropping)
        .onMoveCommand { direction in move(direction, in: entries.map(\.id) + [Self.buildID]) }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in Self.add(url) }
            }
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Layout")
    }

    private func card(_ entry: LayoutEntry, picked: Bool, place: Int, of count: Int) -> some View {
        Button {
            Self.pick(entry, in: store)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let layout = store.layout(named: entry.name) {
                        LayoutThumb(layout: layout, gap: 3, paints: store.wasUsed(entry.name),
                                    look: store.wasUsed(entry.name) ? LookThemes.shared.shown(for: layout, fonts: false, in: store.folder) : nil).padding(5)
                    }
                }
                .frame(width: Self.cardWidth, height: Self.thumbHeight)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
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
                Text(entry.by)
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
            // P8.2: a layout made here goes to the gallery with the person's own gh, after Coral's sheet.
            if let name = entry.name, WorkspaceWindowController.current?.ui.canShare(layout: entry) == true {
                Button("Share\u{2026}") { WorkspaceUI.shareFromSettings(.layout(name), name: entry.title) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title), \(entry.by), layout \(place) of \(count), \(picked ? "picked" : "not picked")")
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }

    private var buildCard: some View {
        Button {
            Self.build()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.hairline(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: Self.cardWidth, height: Self.thumbHeight)
                    .overlay {
                        Icon(.plus, size: 18, lineWidth: 1.5)
                            .foregroundStyle(Theme.textSecondary)
                    }
                Text("Build your own")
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
        .focused($focused, equals: Self.buildID)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Build your own layout")
        .accessibilityHint("Opens a request to an agent in the window")
    }

    /// ← → (and ↑ ↓) walk the cards, as a radio group's do.
    private func move(_ direction: MoveCommandDirection, in ids: [String]) {
        guard let current = focused, let index = ids.firstIndex(of: current) else { return }
        let step = direction == .left || direction == .up ? -1 : 1
        focused = ids[min(max(index + step, 0), ids.count - 1)]
    }

    // MARK: What a click does

    /// Uses the layout, through the window in front when there is one: its toast has the Undo, and a layout from
    /// someone else that was never kept is asked about there first, with the window brought forward for its card.
    /// The card is older than the folder: what it asks by is read again from the files as they are now, so a file
    /// that gained an author since it was drawn is never kept on this click. Only a drawing was looked at here, so a
    /// layout made here and rewritten since it was kept asks too, as on a way back.
    @MainActor
    static func pick(_ entry: LayoutEntry, in store: YoursLayout) {
        pick(entry, in: store, window: WorkspaceWindowController.current)
    }

    /// `pick` with the window in front said (tests: none).
    @MainActor
    static func pick(_ entry: LayoutEntry, in store: YoursLayout, window: WorkspaceWindowController?) {
        if store.available() { store.readAll() }
        let asks = entry.name.map { store.asksFirst($0, madeHereToo: true) } ?? false
        if let window {
            if asks { window.window.makeKeyAndOrderFront(nil) }
            window.ui.takeLayout(entry, madeHereToo: true)
        } else if !asks {
            store.choose(entry.name, keeping: true)
        }
    }

    /// The request box, in the window in front.
    @MainActor
    static func build() {
        guard let controller = WorkspaceWindowController.current else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.ui.openAsk(.new, anchor: nil)
    }

    /// A layout file from outside: the window in front reads it and asks.
    @MainActor
    static func add(_ url: URL) {
        guard let controller = WorkspaceWindowController.current else { return }
        controller.window.makeKeyAndOrderFront(nil)
        controller.ui.addLayout(from: url)
    }
}
