import CoralParts
import SwiftUI

// V1.2 (docs/36 §14): the History panel over the window. The
// list and what it does are `HistoryPanelModel`'s; this file only draws it.

/// Where the panel sits: 520 wide, centered over the window, a little under its bar. Nothing behind it dims; a click
/// outside it closes it.
struct HistoryPanelLayer: View {
    let ui: WorkspaceUI

    static let width: CGFloat = 520
    static let top: CGFloat = 110

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let panel = ui.historyPanel {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { ui.closeHistory() }
                    .accessibilityHidden(true)
                HistoryPanel(panel: panel, ui: ui)
                    .frame(width: Self.width)
                    .padding(.top, Self.top)
                    // Rises 8 and fades in; goes by fading. Reduce Motion: fades only.
                    .transition(.asymmetric(insertion: reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)),
                                            removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The panel: its head, the list, Before and After of the picked row, and the foot.
struct HistoryPanel: View {
    let panel: HistoryPanelModel
    let ui: WorkspaceUI?

    static let rowHeight: CGFloat = 54
    static let shownRows: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            head
            if panel.isOff {
                Text(HistoryPanelModel.offWords)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            } else {
                list
                beforeAndAfter
                foot
            }
        }
        .padding(20)
        .floatingCard(cornerRadius: 12, hairline: Theme.popoverHairline, shadow: Theme.popoverShadow, shadowRadius: 18, shadowY: 6)
        // The click outside closes it; one inside does nothing more than what it lands on.
        .contentShape(.rect)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel(HistoryPanelModel.title)
        .accessibilityAddTraits(.isModal)
    }

    private var head: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(HistoryPanelModel.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(HistoryPanelModel.line)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Text("esc")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 8)
                .accessibilityHidden(true)
        }
    }

    // MARK: The list

    private var list: some View {
        ScrollViewReader { scroll in
            Group {
                // Six rows show at once; more scroll, the picked one always in view.
                if panel.rows.count > Int(Self.shownRows) || panel.hasOlder {
                    ScrollView { rows }
                        .frame(maxHeight: Self.shownRows * (Self.rowHeight + 1))
                } else {
                    rows
                }
            }
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
            .clipShape(.rect(cornerRadius: 10))
            .onChange(of: panel.selected) { _, new in
                guard let new else { return }
                withAnimation(Motion.hover) { scroll.scrollTo(new) }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(panel.rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Rectangle().fill(Theme.hairline(0.06)).frame(height: 1).accessibilityHidden(true) }
                HistoryRow(panel: panel, row: row)
                    .id(row.id)
            }
            if panel.hasOlder {
                Rectangle().fill(Theme.hairline(0.06)).frame(height: 1).accessibilityHidden(true)
                Button { Task { await panel.loadOlder() } } label: {
                    Text(HistoryPanelModel.olderWords)
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    // MARK: Before and After

    private var beforeAndAfter: some View {
        HStack(spacing: 10) {
            box("Before", panel.boxes?.before)
            box("After", panel.boxes?.after)
        }
        // Picking a row cross-fades both (150 ms); with Reduce Motion it is the same fade.
        .animation(.easeInOut(duration: 0.15), value: panel.boxes)
    }

    private func box(_ title: String, _ side: HistoryPanelModel.Side?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            HistorySideView(side: side ?? .files([], more: 0))
                .id(panel.boxes?.row ?? "")
                .transition(.opacity)
                .frame(maxWidth: .infinity)
                .frame(height: 96)
                .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
                .clipShape(.rect(cornerRadius: 8))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(HistoryPanelModel.spoken(side ?? .loading, name: panel.selectedRow?.mod.map(panel.modName), then: title == "Before"))")
    }

    // MARK: The foot

    private var foot: some View {
        HStack(spacing: 10) {
            Button { Task { await panel.backToDefault() } } label: {
                // No key cap: ⌃⌥⇧Esc is the window's way home, which is another action.
                Text(HistoryPanelModel.backWords)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(panel.running)
            .accessibilityLabel(HistoryPanelModel.backWords)
            Spacer(minLength: 8)
            if let row = panel.selectedRow {
                CTButton(panel.action(for: row) == .undo ? HistoryPanelModel.undoWords : HistoryPanelModel.restoreWords, style: .coral) {
                    Task { await panel.run(row) }
                }
                .disabled(panel.running)
                .fixedSize()
                .transition(.opacity)
            }
        }
        .animation(Motion.hover, value: panel.selected)
    }
}

/// One kept change: its kind's letter, what it was, who and how many files, when, and its button or "Now".
private struct HistoryRow: View {
    let panel: HistoryPanelModel
    let row: PartHistory.Row

    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let selected = row.id == panel.selected
        let words = panel.buttonWords(row)
        HStack(spacing: 12) {
            HistoryKindTile(kind: row.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.subject)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(HistoryPanelModel.subtitle(row))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(panel.timeWords(row))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .monospacedDigit()
            if let words {
                Button { Task { await panel.run(row) } } label: {
                    Text(words)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textStrong)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.overlay(selected ? 0.12 : 0.07), in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .disabled(panel.running)
                .fixedSize()
                .transition(.opacity)
            } else {
                // The tip: "Now", in words and in a pill, never color alone.
                Text("Now")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.coralWashTop, in: .rect(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(contrast == .increased ? Theme.coralHairline : .clear, lineWidth: 1))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: HistoryPanel.rowHeight)
        .background(selected ? Theme.coralWashBottom : hovering ? Theme.overlay(0.03) : .clear)
        // The selected row also has a line at its leading edge: never only a tint.
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Theme.coral).frame(width: 2).accessibilityHidden(true) }
        }
        .contentShape(.rect)
        .onTapGesture { panel.select(row.id) }
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(panel.spoken(row))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { panel.select(row.id) }
        .accessibilityAction(named: words ?? HistoryPanelModel.undoWords) { Task { await panel.run(row) } }
    }
}

/// The 28 pt square with a kind's letter, tinted per kind.
struct HistoryKindTile: View {
    let kind: PartHistory.Kind

    @Environment(\.colorSchemeContrast) private var contrast

    static func tint(_ kind: PartHistory.Kind) -> Color {
        Color(rgb: Palette.history(kind))
    }

    var body: some View {
        let tint = Self.tint(kind)
        let strong = contrast == .increased
        RoundedRectangle(cornerRadius: 7)
            .fill(strong ? tint : tint.opacity(0.2))
            .frame(width: 28, height: 28)
            .overlay {
                Text(HistoryPanelModel.letter(kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(strong ? Theme.onTile : tint)
            }
            .accessibilityHidden(true)
    }
}

/// One side of Before and After: the mod drawn small and read-only, "No board", the files, or why not.
struct HistorySideView: View {
    let side: HistoryPanelModel.Side

    var body: some View {
        switch side {
        case .loading:
            ProgressView().controlSize(.small)
        case .drawing(let tree, let assets):
            PartVersionView(tree: tree, assets: assets)
                .padding(8)
        case .absent(let words), .words(let words):
            Text(words)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
        case .files(let lines, let more):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(TypeScale.mono(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                if more > 0 {
                    Text("+\(more) more").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// A version of a mod as `ModVersion` drew it: scaled to fit, read-only, with a host that sends nothing.
struct PartVersionView: View {
    let tree: PartNode
    let assets: [String: Data]
    /// The room it is laid out in before it is scaled down to fit.
    var natural = CGSize(width: 420, height: 300)

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / natural.width, proxy.size.height / natural.height, 1)
            PartSurface(tree: tree, host: ModVersion.host(assets: assets), name: "", keyboard: false)
                .frame(width: natural.width, height: natural.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .clipped()
                .disabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
