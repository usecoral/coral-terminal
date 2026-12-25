import AppKit
import SwiftUI

/// Under the pane header of a tab that started others (Figma AS5): "Started 3", a chip per tab it started (its
/// state's dot, its name and state words), "+N" past five, and Stop all while any of them works. A click opens that
/// tab; ⌘-click peeks at it.
struct StartedStrip: View {
    let lead: TabItem
    let actions: CoralActions
    let ui: WorkspaceUI
    private var model: any WorkspaceReading { actions.workspace }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let chips = StartedRows.chips(of: lead.id, in: model.tabs) { StartedPR.shared.number(for: $0) }
        let shown = StartedRows.visible(chips)
        let busy = !StartedRows.busy(in: lead.id, tabs: model.tabs).isEmpty
        HStack(spacing: 6) {
            Text("Started \(chips.count)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
                .padding(.trailing, 4)
                .accessibilityHidden(true)
            // Each chip keeps its whole words; a narrow pane scrolls them rather than cutting the state or the PR.
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(shown.shown) { chip in
                        StartedChip(chip: chip, open: { open(chip.id) }, peek: { peek(chip.id) })
                            .fixedSize()
                            .transition(.opacity)
                    }
                }
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
            if shown.more > 0 {
                Text("+\(shown.more)")
                    .font(TypeScale.small.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Theme.overlay(0.06), in: .capsule)
                    .help(chips.dropFirst(5).map(\.text).joined(separator: "\n"))
                    .accessibilityLabel("\(shown.more) more")
            }
            Spacer(minLength: 8)
            if busy {
                Button("Stop all") { StopTree.ask(lead.id, in: ui) }
                    .buttonStyle(.plain)
                    .font(TypeScale.small.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .help("Stop \(lead.otherName) and what it started")
                    .transition(.opacity)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 36)
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: chips)
        .animation(Motion.hover, value: busy)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StartedRows.spoken(chips))
    }

    private func peek(_ id: String) {
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return }
        _ = ui.openPeek(id, name: tab.otherName)
    }

    private func open(_ id: String) {
        // ⌘-click: a look without leaving the lead (the peek card).
        if NSEvent.modifierFlags.contains(.command) { return peek(id) }
        ui.hideCard()
        actions.perform(.tabFocus(id))
        ui.focusOpened(id, model: model)
    }
}

/// One started tab: its state's dot (crossfading as the state changes) and "Latency badge · done".
private struct StartedChip: View {
    let chip: StartedRows.Chip
    let open: () -> Void
    let peek: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.statusColor(chip.status))
                    .frame(width: 6, height: 6)
                    .animation(.easeInOut(duration: 0.2), value: chip.status)
                Text(chip.text)
                    .font(TypeScale.small)
                    .foregroundStyle(chip.status == .needsYou ? AnyShapeStyle(Theme.needsText)
                        : AnyShapeStyle(Theme.textStrong))
                    .contentTransition(.opacity)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Theme.overlay(hovering ? 0.10 : 0.06), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .help("Open \(chip.name). ⌘-click to peek.")
        .accessibilityLabel(chip.spoken)
        .accessibilityHint("Opens it. Command-click peeks.")
        .accessibilityAction(named: "Peek", peek)
    }
}
