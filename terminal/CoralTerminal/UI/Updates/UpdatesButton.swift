import SwiftUI

// MARK: Button

/// The top bar's Updates button (Figma UP1): the marks of the agents with a newer version out, overlapping, and how
/// many; a spinner in place of the count while they update; a red count when one failed. Only there while there is
/// something to do, or its card is open. A click opens the card.
struct UpdatesBarButton: View {
    let ui: WorkspaceUI
    var form = BarForm()
    var updates = TerminalAgentUpdates.app

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if updates.showsButton || ui.topMenu == .updates {
            button
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
        }
    }

    private var button: some View {
        let pending = updates.pending
        let failed = pending.contains { if case .failed = $0.phase { true } else { false } }
        let pressed = ui.topMenu == .updates
        return Button {
            ui.toggleTopMenu(.updates)
        } label: {
            HStack(spacing: 6) {
                HStack(spacing: -5) {
                    ForEach(Array(pending.prefix(3).enumerated()), id: \.element.kind) { index, item in
                        // A plate behind each, so overlapping marks stay apart.
                        AgentIcon(kind: item.kind, size: 16)
                            .background(Circle().fill(Theme.card))
                            .overlay(Circle().strokeBorder(Theme.popoverHairline, lineWidth: 1))
                            .zIndex(Double(3 - index))
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                if form.counts {
                    if updates.running {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 12, height: 12)
                            .transition(.opacity)
                    } else {
                        Text("\(pending.count)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(failed ? Theme.failure : hovering || pressed ? Theme.textPrimary : Theme.textSecondary)
                            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(pending.count)))
                            .transition(.opacity)
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, form.counts ? 7 : form.inset)
            .frame(minWidth: form.small ? LayoutPiece.smallButton : LayoutPiece.button,
                   minHeight: form.small ? LayoutPiece.smallButton : LayoutPiece.button)
            .background(pressed ? Theme.overlay(0.08) : hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.status, value: pending.map(\.kind))
            .animation(Motion.standard, value: updates.running)
            .animation(Motion.hover, value: pressed)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(Self.tip(pending.count, failed: failed, running: updates.running))
        .accessibilityLabel("Agent updates")
        .accessibilityValue(Self.tip(pending.count, failed: failed, running: updates.running))
        .accessibilityAddTraits(pressed ? .isSelected : [])
        .modifier(AnchorRecorder(menu: .updates, ui: ui))
    }

    /// "3 agent updates", "Updating agents", "1 agent update didn't finish".
    nonisolated static func tip(_ count: Int, failed: Bool, running: Bool) -> String {
        if running { return "Updating agents" }
        if failed { return count == 1 ? "1 agent update didn't finish" : "\(count) agent updates to finish" }
        return count == 1 ? "1 agent update" : "\(count) agent updates"
    }
}

// MARK: Card

/// The Updates card under the button (Figma UP1–UP3): each agent behind, from its version to what's out; Skip all and
/// Update all, and Skip and Update on a row's hover. While updating, each row says how it went, in place.
struct UpdatesMenu: View {
    let ui: WorkspaceUI
    var updates = TerminalAgentUpdates.app

    static let width: CGFloat = 384

    var body: some View {
        let items = updates.items
        let failed = items.contains { if case .failed = $0.phase { true } else { false } }
        let password = items.contains { $0.phase == .failed(.password) }
        VStack(alignment: .leading, spacing: 10) {
            header(items)
            if items.isEmpty {
                Text("Every agent is up to date.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .transition(.opacity)
            } else {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        UpdateRow(item: item, busy: updates.running, updates: updates)
                            .transition(.opacity)
                    }
                }
            }
            Text(password ? "npm needs admin rights. Run in Terminal puts the command at a prompt with sudo: press Return and type your password."
                 : failed ? "Run in Terminal opens a tab with the command, so you can see what went wrong."
                 : "Running agents keep going. New ones use the new version.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { updates.setCardShown(true) }
        .onDisappear { updates.setCardShown(false) }
        .animation(Motion.standard, value: items)
    }

    private func header(_ items: [TerminalAgentUpdates.Item]) -> some View {
        let done = items.filter { if case .updated = $0.phase { true } else { false } }.count
        let started = items.contains { $0.phase != nil }
        return HStack(alignment: .center, spacing: 8) {
            Text("Updates")
                .font(TypeScale.button)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let progress = updates.progress {
                Text("\(progress.current) of \(progress.total)")
                    .font(TypeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText(value: Double(progress.current)))
                    .transition(.opacity)
            } else if started {
                Text(done == 1 ? "1 updated" : "\(done) updated")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
            }
            if updates.offersUpdateAll {
                CTButton("Skip all") { updates.skipAll() }
                    .accessibilityHint("Hides these versions. The next ones show again.")
                    .transition(.opacity)
                CTButton("Update all", key: "↵", style: .coral) { updates.updateAll() }
                    .transition(.opacity)
            }
        }
        .frame(minHeight: 28)
        .animation(Motion.standard, value: updates.running)
    }
}

/// One agent: its mark and name, then its versions (Skip and Update on hover), or how its update went.
private struct UpdateRow: View {
    let item: TerminalAgentUpdates.Item
    let busy: Bool
    let updates: TerminalAgentUpdates

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            AgentIcon(kind: item.kind, size: 18)
            Text(item.kind.displayName)
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing
                .transition(.opacity)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 32)
        .background(hovered && item.phase == nil ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 7))
        .contentShape(.rect(cornerRadius: 7))
        .onHover { over in withAnimation(Motion.hover) { hovered = over } }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: item.phase)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.kind.displayName), \(spoken)")
        .accessibilityActions {
            if item.phase == nil, !busy {
                Button("Update") { updates.update([item.kind]) }
                Button("Skip this version") { updates.skip(item.kind) }
            }
            if case .failed(let failure) = item.phase, failure != .notYet {
                Button("Run in Terminal") { updates.runInTerminal(item.kind) }
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch item.phase {
        case nil:
            if hovered, !busy {
                HStack(spacing: 6) {
                    CTButton("Skip") { updates.skip(item.kind) }
                        .accessibilityLabel("Skip \(item.kind.displayName) \(item.latest)")
                    CTButton("Update", style: .coral) { updates.update([item.kind]) }
                        .accessibilityLabel("Update \(item.kind.displayName)")
                }
            } else {
                versions
            }
        case .waiting?:
            Text("Waiting")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
        case .updating?:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                Text("Updating…")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        case .updated(let version)?:
            HStack(spacing: 5) {
                Icon(.tick, size: 13, lineWidth: 2)
                    .foregroundStyle(Theme.doneText)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                Text(version ?? item.latest)
                    .font(TypeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
        case .failed(.notYet)?:
            Text("Not out on Homebrew yet")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        case .failed(let failure)?:
            HStack(spacing: 8) {
                Text(failure == .password ? "Password needed" : "Couldn't update")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.failure)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                CTButton("Run in Terminal", style: .coral) { updates.runInTerminal(item.kind) }
                    .fixedSize()
            }
        }
    }

    private var versions: some View {
        Text("\(item.installed) → \(item.latest)")
            .font(TypeScale.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
    }

    private var spoken: String {
        switch item.phase {
        case nil: "\(item.installed) to \(item.latest)"
        case .waiting?: "waiting"
        case .updating?: "updating"
        case .updated(let version)?: "updated to \(version ?? item.latest)"
        case .failed(.notYet)?: "not out on Homebrew yet"
        case .failed(let failure)?: failure == .password ? "needs your password" : "couldn't update"
        }
    }
}
