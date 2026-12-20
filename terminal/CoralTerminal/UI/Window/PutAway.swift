import SwiftUI

/// Put away (Figma PA2 and PA3): the one row at the foot of a list that holds its put-away tabs. Chevron, "Put away",
/// how many, and one small dot per tab doing something, so a working agent is never out of sight. A click opens it
/// in place; its rows show dimmed under it, and a click on one opens it and brings it back.
struct PutAwayFoldHeader: View {
    let tabs: [TabItem]
    let open: Bool
    let toggle: () -> Void

    @State private var hovering = false

    private var count: String { tabs.count == 1 ? "1 tab" : "\(tabs.count) tabs" }

    var body: some View {
        HStack(spacing: 7) {
            Icon(.arrowDown, size: 13, lineWidth: 1.75)
                .frame(width: 11, height: 11)
                .foregroundStyle(Theme.chromeTertiary)
                .rotationEffect(.degrees(open ? 0 : -90))
            Text("Put away")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(Theme.chromeTertiary))
            Text("\(tabs.count)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.chromeTertiary.opacity(0.7))
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            // Closed, what is inside still shows: one dot per tab doing something (open, the rows say it).
            if !open {
                HStack(spacing: 5) {
                    ForEach(tabs.filter { $0.status != .idle }) { tab in
                        Circle()
                            .fill(Theme.statusColor(tab.status))
                            .frame(width: 5, height: 5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: open)
        .tip(open ? "Hide put-away tabs" : "Show put-away tabs. They keep running.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Put away, \(count)")
        .accessibilityValue(open ? "expanded" : "collapsed")
        .accessibilityHint(open ? "Hide them" : "Show them. They keep running.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
    }
}

/// Tabs on top (Figma PA5): put-away tabs leave the strip, and this chip at its end says how many, with one dot per tab
/// doing something. A click lists them (`PutAwayMenu`).
struct PutAwayChip: View {
    let tabs: [TabItem]
    /// How many of them are snoozed (AS9): a clock and the count after the words.
    var snoozed = 0
    let pressed: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                let busy = tabs.filter { $0.status != .idle }
                if !busy.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(busy.prefix(4)) { tab in
                            Circle()
                                .fill(Theme.statusColor(tab.status))
                                .frame(width: 6, height: 6)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
                Text("\(tabs.count) put away")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                if snoozed > 0 {
                    HStack(spacing: 2) {
                        Icon(.alarm, size: 11, lineWidth: 1.6)
                        Text("\(snoozed)")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
                }
                Icon(.arrowDown, size: 12, lineWidth: 1.75)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Theme.overlay(pressed ? 0.1 : hovering ? 0.08 : 0.06), in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Put-away tabs. They keep running.")
        .accessibilityLabel("\(tabs.count) put-away tabs" + (snoozed > 0 ? ", \(snoozed) snoozed" : ""))
    }
}

/// The chip's list (Figma PA5): each put-away tab with its live state; a click opens it and brings it back. "Bring all
/// back" at the foot.
struct PutAwayMenu: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let maxHeight: CGFloat

    var body: some View {
        let rows = model.putAway(in: model.selectedProjectID)
        VStack(alignment: .leading, spacing: 4) {
            CappedList(maxHeight: max(maxHeight - 52, 120),
                       target: rows.isEmpty ? nil : rows[min(max(ui.topMenuSelection, 0), rows.count - 1)].id) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, tab in
                    MenuRow(index: index, ui: ui) {
                        TopBar.open(tab.id, in: .putAway, actions: actions, ui: ui)
                    } content: {
                        HStack(spacing: 10) {
                            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, quiet: model.isSnoozed(tab.id), size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tab.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Text(model.awayReason(tab.id)?.text ?? tab.subtitle)
                                    .font(TypeScale.small)
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1)
                            }
                            // AS9: a snoozed tab's clock and time left, as in the sidebar's fold.
                            if let until = model.snoozeTime(tab.id) {
                                Spacer(minLength: 8)
                                SnoozeCountdown(until: until, now: model.clock)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .id(tab.id)
                    .transition(.opacity)
                }
            }
            Rectangle()
                .fill(Theme.hairline(0.1))
                .frame(height: 1)
                .padding(.horizontal, 6)
                .accessibilityHidden(true)
            Button {
                ui.closeTopMenu()
                // The ones listed here, the strip's project's, never another project's.
                for tab in rows { actions.perform(.tabUnsettle(tab.id)) }
            } label: {
                Text("Bring all back")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
        }
    }
}
