import ServiceManagement
import SwiftUI

/// T0.13 (Figma "Login Items off · T0.13", option A): the card above the canvas when the user turned Coral Terminal off
/// under Login Items while agents ran in its session host. A trust surface: it decides whether running agents end, so
/// it lives here and `TrustLayerTests` names its one caller. It reuses the start banner's look (S5): a wash with its
/// dot, two lines, the answers on the right.
/// - T1 warn (amber): "3 agents stop in 18 s", Stop now and Keep them running (⌘⏎, the default; Stop now has no
///   shortcut so a stray key can't end agents). The line along the bottom drains over the host's window.
/// - T2 handing over (amber): a spinner, no buttons; the move takes milliseconds.
/// - T3 handed over (green) and T4 stopped (red): Dismiss (⌘.) and Open Login Items.
/// Never takes the keyboard on its own. VoiceOver hears it once when it shows and again at 10 s left; Reduce Motion
/// drops the slide, the spinner becomes a still dot and the countdown keeps only its number.
struct LoginItemsOffCard: View {
    let phase: HostStop.Phase
    let keep: () -> Void
    let stopNow: () -> Void
    let dismiss: () -> Void
    /// Says the card to VoiceOver (`WorkspaceUI.announce`).
    let announce: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The second of the countdown already announced at 10 s left, so it is said once.
    @State private var announcedLate = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            card(now: context.date)
        }
        .onAppear { announce(spoken(now: Date())) }
        .onChange(of: phase) { _, new in
            if case .warn = new { return }
            announce(spoken(now: Date()))
        }
    }

    private func card(now: Date) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(now: now))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                Text(line)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            buttons
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
        .background(tint.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(alignment: .bottomLeading) { countdown(now: now) }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.22), lineWidth: 1))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken(now: now))
        .onChange(of: secondsLeft(now: now)) { _, left in
            guard let left, left <= 10, !announcedLate else { return }
            announcedLate = true
            announce(spoken(now: now))
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .warn:
            CTButton("Stop now", action: stopNow)
                .accessibilityLabel("Stop now")
            // ⌘⏎ comes through the window's key monitor (`WorkspaceWindowController`), ahead of an ask card's.
            CTButton("Keep them running", key: "⌘⏎", style: .coral, action: keep)
                .accessibilityLabel("Keep them running")
        case .handingOver:
            if reduceMotion {
                Circle().fill(tint).frame(width: 6, height: 6).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        case .handedOver, .stopped:
            CTButton("Dismiss", key: "⌘.", action: dismiss)
                .accessibilityLabel("Dismiss")
            CTButton("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                .accessibilityLabel("Open Login Items")
        }
    }

    /// The amber line along the bottom of T1, draining to the deadline. Reduce Motion: only the number counts.
    @ViewBuilder
    private func countdown(now: Date) -> some View {
        if case .warn(_, _, let total) = phase, !reduceMotion, let left = secondsLeft(now: now) {
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 1)
                    .fill(tint.opacity(0.7))
                    .frame(width: proxy.size.width * min(1, Double(left) / max(1, total)), height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .animation(.linear(duration: 1), value: left)
            }
            .accessibilityHidden(true)
        }
    }

    private var tint: Color {
        switch phase {
        case .warn, .handingOver: Theme.needs
        case .handedOver: Theme.done
        case .stopped: Theme.failure
        }
    }

    private func secondsLeft(now: Date) -> Int? {
        guard case .warn(_, let deadline, _) = phase else { return nil }
        return max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }

    private static func agents(_ count: Int) -> String {
        count == 1 ? "1 agent" : "\(count) agents"
    }

    private func title(now: Date) -> String {
        switch phase {
        case .warn(let count, _, _):
            let verb = count == 1 ? "stops" : "stop"
            return "\(Self.agents(count)) \(verb) in \(secondsLeft(now: now) ?? 0) s"
        case .handingOver(let count): return "Keeping \(Self.agents(count)) running"
        case .handedOver(let count): return "\(Self.agents(count)) still running"
        case .stopped(let count): return "\(Self.agents(count)) stopped"
        }
    }

    private var line: String {
        switch phase {
        case .warn: "Coral Terminal was switched off in Login Items."
        case .handingOver: "Moving them to this window. Nothing is restarted."
        case .handedOver(let count):
            count == 1 ? "It stops when you quit. Turn Login Items back on to keep it past that."
                : "They stop when you quit. Turn Login Items back on to keep them past that."
        case .stopped(let count):
            count == 1 ? "Coral Terminal is off in Login Items, so nothing could keep it."
                : "Coral Terminal is off in Login Items, so nothing could keep them."
        }
    }

    /// What VoiceOver says, with "seconds" spelled out.
    private func spoken(now: Date) -> String {
        if case .warn(let count, _, _) = phase {
            let verb = count == 1 ? "stops" : "stop"
            return "\(Self.agents(count)) \(verb) in \(secondsLeft(now: now) ?? 0) seconds. \(line)"
        }
        return "\(title(now: now)). \(line)"
    }
}
