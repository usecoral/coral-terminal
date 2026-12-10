import AppKit
import SwiftUI

// K9 · a mod's notice as Coral draws it (docs/39 section 11, Figma row "K9 · notices from mods"). Coral's card, not
// Coral's toast: the surface color with a hairline, at the top trailing corner of the canvas, under the tab's header,
// far from Coral's own toast at the bottom and from an agent's question. It names the mod, never wears the amber of
// needs-you or an agent's mark, and has no Allow or Deny: its one pill is "Show", what the mod named for a click.

/// The notice showing in this window, if any, with its way in and out.
struct ModNoticeLayer: View {
    let window: AnyHashable
    var notices = ModNotices.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let notice = notices.shown[window] {
                ModNoticeCard(notice: notice, notices: notices)
                    .id(notice.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                                      removal: .opacity.animation(.easeOut(duration: 0.2))))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: notices.shown[window]?.id)
        // A card of Coral's up in this window: the notice steps back and waits, so nothing sits beside an ask.
        .onChange(of: cardUp, initial: true) { _, up in notices.cover(window, up) }
    }

    /// Read from the window's observable state each draw, so a card coming or going redraws this.
    private var cardUp: Bool { notices.cardUp(window) }
}

struct ModNoticeCard: View {
    let notice: ModNotices.Notice
    let notices: ModNotices

    static let width: CGFloat = 320
    static let radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(notice.title)
                        .font(TypeScale.button)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if notice.repeats > 1 {
                        Text("×\(notice.repeats)")
                            .font(TypeScale.small.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                            .contentTransition(.numericText())
                            .animation(Motion.status, value: notice.repeats)
                    }
                }
                if !notice.body.isEmpty {
                    Text(notice.body)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 5) {
                    LevelMark(level: notice.level)
                    Text(notice.fromLine)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let pill = notice.pill {
                Button { notices.clicked(notice.window) } label: {
                    Text(pill)
                        .lineLimit(1)
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textStrong)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.textPrimary.opacity(0.07), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        // 320 wide, and the canvas less 24 when the window is narrower.
        .frame(maxWidth: Self.width, alignment: .leading)
        .background { shape.fill(Theme.card).shadow(color: Theme.popoverShadow, radius: 14, y: 6) }
        .overlay(shape.strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .contentShape(shape)
        .onHover { notices.hold(notice.window, $0) }
        .contextMenu {
            Button("Mute notices from \(notice.from)") { notices.setMuted(notice.mod, true) }
        }
        // VoiceOver hears whose it is and what it says, once, without the card taking the keyboard.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(notice.spoken)
        .accessibilityHint(notice.fromLine)
        .accessibilityAddTraits(notice.click == nil ? [] : .isButton)
        .accessibilityAction(named: notice.pill ?? "") { if notice.click != nil { notices.clicked(notice.window) } }
        .accessibilityAction(named: "Mute notices from \(notice.from)") { notices.setMuted(notice.mod, true) }
        .onAppear { Self.announce(notice) }
    }

    /// Said in the notice's own window, not whichever is key.
    static func announce(_ notice: ModNotices.Notice) {
        guard let window = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == notice.window })?.window
        else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: notice.spoken, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// What kind of news it is, as a shape as well as a color: a check, a cross, a triangle. Never amber: amber is
/// needs-you's.
struct LevelMark: View {
    let level: ModNotices.Level

    var body: some View {
        switch level {
        case .info: EmptyView()
        case .success: mark(.tick, Theme.done)
        case .error: mark(.cancelCircle, Theme.failure)
        case .warning: mark(.alert, Theme.textSecondary)
        }
    }

    private func mark(_ icon: HugeIcon, _ color: Color) -> some View {
        Icon(icon, size: 11, lineWidth: 2)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// A mod's badge on its own chip: a few characters in a quiet capsule, never the amber of Coral's needs-you count.
struct ModBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(TypeScale.small.monospacedDigit().weight(.semibold))
            .foregroundStyle(Theme.textStrong)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Theme.textPrimary.opacity(0.08), in: .capsule)
            .contentTransition(.numericText())
            .accessibilityLabel("badge \(text)")
    }
}

/// The mute switches in a mod's menu: shown once it posted or played this run, or is muted.
struct ModMuteItems: View {
    let id: String
    var notices = ModNotices.shared

    var body: some View {
        if notices.offersMute(id) {
            Divider()
            Toggle("Mute notices", isOn: Binding(get: { notices.isMuted(id) }, set: { notices.setMuted(id, $0) }))
            Toggle("Mute sounds", isOn: Binding(get: { notices.isMuted(id, sounds: true) }, set: { notices.setMuted(id, sounds: true, $0) }))
        }
    }
}
