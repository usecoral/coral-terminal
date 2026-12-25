import SwiftUI

/// A snoozed row's end (Figma SZ2): an alarm clock and the time left, in the other rows' time size and grey (blue would
/// say working), turning over each minute. The clock says it, never the colour alone.
struct SnoozeCountdown: View {
    let until: Date
    let now: () -> Date

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = now()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Icon(.alarm, size: 11, lineWidth: 1.6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                Text(SnoozeText.left(until: until, now: now))
                    .font(TypeScale.small.monospacedDigit())
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .fixedSize()
            .foregroundStyle(Theme.chromeTertiary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SnoozeText.spoken(until: until, now: now))
        }
    }
}

/// Where the countdown sits, under the pointer (Figma SZ2): Wake now.
struct WakeNowButton: View {
    let wake: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: wake) {
            Text("Wake now")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Theme.overlay(hovering ? 0.12 : 0.07), in: .rect(cornerRadius: 5))
                .contentShape(.rect(cornerRadius: 5))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Back in the list now")
        .accessibilityLabel("Wake now")
    }
}

/// A tab that came back from its snooze on its own (Figma SZ3): a clock, bolder than a countdown's and with no time
/// beside it, until it is opened; amber when it woke because it needs you. (A filled face read as a blob at row size.)
struct WokeMark: View {
    let reason: SnoozeWake

    var body: some View {
        Icon(.alarm, size: 11, lineWidth: 2)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
            .foregroundStyle(reason == .needsYou ? AnyShapeStyle(Theme.needsText) : AnyShapeStyle(Theme.textTertiary))
            .tip(reason == .needsYou ? "Woke early: it needs you" : reason == .message ? "Woke early: a message came" : "Woke")
            .accessibilityLabel(reason.spoken)
    }
}

/// All by state's last section (Figma SZ6): "Snoozed N" with a clock where the other sections have their state's dot.
/// Foldable like the Put away fold.
struct SnoozedSectionHeader: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void

    @State private var hovering = false

    var body: some View {
        // The Put away fold's chevron, where it has it, then the clock where a state section has its dot.
        HStack(spacing: 7) {
            Icon(.arrowDown, size: 13, lineWidth: 1.75)
                .frame(width: 11, height: 11)
                .foregroundStyle(Theme.chromeTertiary)
                .rotationEffect(.degrees(open ? 0 : -90))
            Icon(.alarm, size: 11, lineWidth: 1.6)
                .foregroundStyle(Theme.chromeTertiary)
                .frame(width: 11, height: 11)
            Text("Snoozed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(Theme.chromeTertiary))
            Text("\(count)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.chromeTertiary.opacity(0.7))
                .contentTransition(.numericText())
            Spacer(minLength: 8)
        }
        .padding(.top, 14)
        .padding(.bottom, 5)
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Snoozed, \(count == 1 ? "1 tab" : "\(count) tabs")")
        .accessibilityValue(open ? "expanded" : "collapsed")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityAction { toggle() }
    }
}

/// When the open tab's limit card shows (Figma SZ4): an agent at rest whose tool's tightest limit is at 0% with a reset
/// time, Settings asking, and not put off for that reset. Pure, so it is tested.
enum LimitCardRule {
    /// An agent tab at rest and asking nothing: the card may show for it.
    static func atRest(_ tab: TabItem, asking: Bool) -> Bool {
        tab.isAgent && tab.status != .working && tab.status != .needsYou && !asking
    }

    /// The reset the card names; nil when no card shows. `notNow`: resets put off with Not now, by tab.
    static func reset(for tab: TabItem?, reset: Date?, setting: TerminalSettings.AtLimit, notNow: [String: Date],
                      asking: Bool = false) -> Date? {
        guard let tab, atRest(tab, asking: asking), setting == .ask, let reset, notNow[tab.id] != reset else { return nil }
        return reset
    }

    /// The reset the open tab's card names now: the one rule the card and its ↵ and Esc keys both read.
    @MainActor
    static func shown(for tab: TabItem, asking: Bool, notNow: [String: Date], now: Date = Date()) -> Date? {
        reset(for: tab, reset: SnoozeMenu.usageReset(for: tab, now: now), setting: TerminalSettings.shared.atLimit,
              notNow: notNow, asking: asking)
    }

    /// "Claude 1 is out until 3:40 PM".
    static func title(_ tab: TabItem, reset: Date, now: Date) -> String {
        "\(tab.shortName) is out until \(SnoozeText.when(reset, now: now))"
    }
}

/// The limit card (Figma SZ4), over the open tab's bar like the hand off card: its agent is out until the limit resets.
/// Snooze until reset (↵) or Not now (esc, for this reset).
struct LimitCard: View {
    let tab: TabItem
    let reset: Date
    let now: Date
    let snooze: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Icon(.alarm, size: 14, lineWidth: 1.6)
                    .foregroundStyle(Theme.needs)
                    .accessibilityHidden(true)
                Text(LimitCardRule.title(tab, reset: reset, now: now))
                    .font(TypeScale.button)
                    .foregroundStyle(Theme.textPrimary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Text("Snooze it and it comes back when the limit resets.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                CTButton("Not now", key: "esc", action: notNow)
                CTButton("Snooze until reset", key: "↵", style: .primary, action: snooze)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(Theme.card, in: .rect(cornerRadius: AskStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: AskStyle.cardRadius).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LimitCardRule.title(tab, reset: reset, now: now))
    }
}
