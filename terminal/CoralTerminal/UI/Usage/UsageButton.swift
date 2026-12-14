import CoralKit
import CoralUsage
import SwiftUI

// MARK: Button

/// The top bar's Usage button (Figma US1, US3): a ring of what's left, the tool and its percent ("Claude 41%"), amber
/// under 25% and red under 10%. Before the yes to reading the tools it says "Usage"; with the yes given and no tool
/// found it isn't there. A click opens the card.
struct UsageBarButton: View {
    let actions: CoralActions
    let ui: WorkspaceUI
    var form = BarForm()
    var usage = TerminalUsage.app

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !usage.nothingFound || ui.topMenu == .usage {
            TimelineView(.everyMinute) { timeline in
                button(now: timeline.date)
            }
            .transition(.opacity)
        }
    }

    private func button(now: Date) -> some View {
        let focused = UsagePick.kind(actions.workspace.selectedTab?.kind)
        let model = actions.workspace.selectedTab?.model
        // The agents of what's on screen: the open project's tabs, or every tab while All is shown.
        let workspace = actions.workspace
        let onScreen = workspace.allShown ? workspace.tabs : workspace.tabs(in: workspace.selectedProjectID)
        let running = Set(onScreen.compactMap { UsagePick.kind($0.kind) })
        let shown = usage.consented
            ? UsagePick.shown(usage.tools.map { $0.current(at: now) }, focused: focused, model: model, running: running) : nil
        let level = shown.map { UsageLevel(percentLeft: $0.limit.percentLeft) } ?? .normal
        let pressed = ui.topMenu == .usage
        return Button {
            ui.toggleTopMenu(.usage)
        } label: {
            HStack(spacing: 6) {
                UsageRing(percentLeft: shown?.limit.percentLeft ?? 0, color: ringColor(level, shown: shown != nil))
                if form.counts {
                    Text(shown.map { UsagePick.shortName($0.kind) } ?? "Usage")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(nameColor(level))
                        .contentTransition(.opacity)
                    if let shown {
                        Text("\(shown.limit.percentLeft)%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? Theme.textPrimary : nameColor(level))
                            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(shown.limit.percentLeft)))
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, form.counts ? 8 : form.inset)
            .frame(minWidth: form.small ? LayoutPiece.smallButton : LayoutPiece.button,
                   minHeight: form.small ? LayoutPiece.smallButton : LayoutPiece.button)
            .background(pressed ? Theme.overlay(0.08) : hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.status, value: shown)
            .animation(Motion.hover, value: pressed)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(shown.map { UsagePick.tip($0, now: now) } ?? "Usage")
        .contextMenu {
            if usage.consented, !usage.isSample {
                Button("Stop reading usage") {
                    ui.closeTopMenu()
                    usage.revoke()
                }
            }
        }
        .accessibilityLabel("Usage")
        .accessibilityValue(shown.map { spoken($0, level: level) } ?? "")
        .accessibilityAddTraits(pressed ? .isSelected : [])
        .modifier(AnchorRecorder(menu: .usage, ui: ui))
    }

    private func spoken(_ shown: UsagePick.Shown, level: UsageLevel) -> String {
        UsagePick.limitName(shown.kind, shown.limit) + ", " + UsageFormat.percentText(shown.limit.percentLeft)
            + (level == .normal ? "" : ", running low")
    }

    private func nameColor(_ level: UsageLevel) -> Color {
        switch level {
        case .normal: hovering || ui.topMenu == .usage ? Theme.textPrimary : Theme.textSecondary
        case .low: Theme.needsText
        case .critical: Theme.failure
        }
    }

    private func ringColor(_ level: UsageLevel, shown: Bool) -> Color {
        switch level {
        case .normal: shown ? Theme.done : .clear
        case .low: Theme.needs
        case .critical: Theme.failure
        }
    }
}

/// What's left as a ring that empties clockwise from the top, on a faint full track.
private struct UsageRing: View {
    let percentLeft: Int
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Theme.overlay(0.14), lineWidth: 2.6)
            Circle()
                .trim(from: 0, to: CGFloat(max(0, min(100, percentLeft))) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
        .padding(1)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .easeInOut(duration: 0.3), value: percentLeft)
        .animation(.easeOut(duration: 0.25), value: color)
        .accessibilityHidden(true)
    }
}

// MARK: Card

/// The Usage card under the button (Figma US2, US4): each tool, its plan, and each limit with a bar, what's left and
/// when it resets; "Runs out …" under a limit its pace empties before the reset, its pace on hover. First time, it
/// asks for the yes.
struct UsageMenu: View {
    let ui: WorkspaceUI
    var usage = TerminalUsage.app

    static let width: CGFloat = 360

    var body: some View {
        Group {
            if !usage.consented {
                consent
            } else {
                TimelineView(.periodic(from: .now, by: 20)) { timeline in
                    content(now: timeline.date)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { usage.setCardShown(true) }
        .onDisappear { usage.setCardShown(false) }
        .animation(Motion.standard, value: usage.consented)
    }

    /// First time: what reading means, then Not now or Show usage.
    private var consent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("See what's left of your plans?")
                .font(TypeScale.button)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Coral reads Claude Code's sign-in on this Mac and runs Codex, gh and Grok to ask each tool's own server what's left. Nothing goes to Coral.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                CTButton("Not now") { ui.closeTopMenu() }
                CTButton("Show usage", key: "↵", style: .coral) { usage.consent() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Usage")
                    .font(TypeScale.button)
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let updated = UsageFormat.updatedText(usage.updatedAt, now: now) {
                    Text(updated)
                        .font(TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.opacity)
                }
            }
            if !usage.loaded {
                Text("Reading…")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
            } else if usage.tools.isEmpty {
                Text("No signed-in tool found. Sign in to Claude Code, Codex, Copilot, Grok or Antigravity to see what's left.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else {
                ForEach(usage.tools, id: \.kind) { tool in
                    ToolSection(tool: tool.current(at: now), now: now)
                        .transition(.opacity)
                }
            }
            Text("From each tool's own account. Nothing goes to Coral.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(Motion.standard, value: usage.tools)
        .animation(Motion.standard, value: usage.loaded)
    }
}

/// "Claude Code  Max", then a row per limit.
private struct ToolSection: View {
    let tool: ToolUsage
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(tool.kind.displayName)
                    .font(TypeScale.button)
                    .foregroundStyle(Theme.textPrimary)
                if let plan = tool.plan {
                    Text(plan)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                if tool.onCredits {
                    Text("on credits")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.needsText)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(tool.limits) { LimitRow(limit: $0, now: now) }
        }
    }
}

/// Session  ▬▬▬▬──  41% left  in 2h 14m
///          Runs out in ~25m      (only when it runs out before the reset, or "Lasts to reset" on hover)
private struct LimitRow: View {
    let limit: UsageLimit
    let now: Date
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let labelWidth: CGFloat = 72

    var body: some View {
        let level = UsageLevel(percentLeft: limit.percentLeft)
        let color: Color = switch level {
        case .normal: Theme.textPrimary
        case .low: Theme.needsText
        case .critical: Theme.failure
        }
        let reset = UsageFormat.resetText(limit.resetsAt, now: now)
        let projection = limit.projection(at: now)
        let projected = projection.map { UsageFormat.projectionText($0, now: now) }
        let shown = projection.map { $0.runsOut || hovered } ?? false
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(limit.label)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: Self.labelWidth, alignment: .leading)
                LimitBar(percentLeft: limit.percentLeft, color: level == .normal ? Theme.done : level == .low ? Theme.needs : Theme.failure)
                Text(UsageFormat.percentText(limit.percentLeft))
                    .font(.system(size: 12.5, weight: level == .normal ? .medium : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(limit.percentLeft)))
                    .lineLimit(1)
                    .frame(width: 74, alignment: .trailing)
                Text(reset ?? "")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .frame(width: 80, alignment: .trailing)
                    .contentTransition(.opacity)
            }
            if shown, let projection, let projected {
                Text(projected)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(projection.runsOut ? color : Theme.textTertiary)
                    .contentTransition(.opacity)
                    .padding(.leading, Self.labelWidth)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.85), value: shown)
        .animation(.easeOut(duration: 0.2), value: projected)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([limit.label, UsageFormat.percentText(limit.percentLeft), reset.map { "resets \($0)" }, projected]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// A thin bar of what's left; its width springs to a new value.
private struct LimitBar: View {
    let percentLeft: Int
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            Capsule(style: .continuous)
                .fill(color)
                .frame(width: max(3, g.size.width * CGFloat(max(0, min(100, percentLeft))) / 100))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 5)
        .background(Capsule(style: .continuous).fill(Theme.overlay(0.12)))
        .clipShape(Capsule(style: .continuous))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.82), value: percentLeft)
        .accessibilityHidden(true)
    }
}

// MARK: Settings

/// Settings › Privacy: whether usage is read, and Stop reading, reachable even while the button is hidden because
/// no tool was found.
struct UsageReadingRow: View {
    var usage = TerminalUsage.app

    var body: some View {
        SettingsRow(id: "privacy.usage", label: "Plan usage",
                    detail: usage.consented ? "Read from each tool's own account for the top bar's Usage button."
                        : "Not read. The top bar's Usage button asks first.") {
            if usage.consented, !usage.isSample {
                CTButton("Stop reading") { usage.revoke() }
                    .accessibilityLabel("Stop reading plan usage")
            } else {
                TrailingWord("Off")
            }
        }
        .animation(Motion.standard, value: usage.consented)
    }
}
