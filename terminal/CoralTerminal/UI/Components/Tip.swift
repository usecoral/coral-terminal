import AppKit
import Observation
import SwiftUI

/// Coral's own tooltips, in place of the system's `.help`: a small card under the control, with the shortcut
/// as a keycap. One shows at a time, after the pointer rests; moving to a neighbor while one shows (or just
/// after) switches at once, as macOS does. A click, a key or a scroll puts it away until the pointer leaves.
@MainActor
@Observable
final class TipCenter {
    struct Tip: Equatable {
        let id: UUID
        var text: String
        var keys: String?
        /// The control's frame in window points from the top-left.
        var anchor: CGRect
    }

    private(set) var shown: Tip?
    /// An open dropdown or the search box: tips outside it would land on it, so they wait.
    var blocked = false {
        didSet {
            guard blocked else { return }
            if let id = pending?.id, !overlayTips.contains(id) { cancelPending() }
            if let id = shown?.id, !overlayTips.contains(id) { hide() }
        }
    }

    /// What a mod draws waits too (K6): a mod's tip, its wheel. True while anything `blocked` holds back is open, and
    /// while any tab has an ask waiting, so nothing of a mod's lies over or beside Coral's own question.
    var modsBlocked = false

    /// The rest before the first tip.
    static let delay: Duration = .milliseconds(600)
    /// A tip within this long of the last one hiding shows at once.
    static let warm: TimeInterval = 0.5

    @ObservationIgnored private var pending: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var hiddenAt: Date?
    /// The control clicked (or typed or scrolled over): no tip until the pointer leaves it.
    @ObservationIgnored private var dismissed: UUID?
    /// Tips inside the open dropdown or search box, which `blocked` doesn't hold back.
    @ObservationIgnored private var overlayTips: Set<UUID> = []
    /// Whether the app is in front; tests set it.
    @ObservationIgnored var appActive: () -> Bool = { NSApp?.isActive ?? true }

    /// The pointer came onto a control.
    func hover(_ id: UUID, text: String, keys: String?, anchor: CGRect, inOverlay: Bool, now: Date = Date()) {
        if inOverlay { overlayTips.insert(id) } else { overlayTips.remove(id) }
        guard !text.isEmpty, dismissed != id, !blocked || inOverlay else { return }
        let tip = Tip(id: id, text: text, keys: keys, anchor: anchor)
        cancelPending()
        if shown != nil || hiddenAt.map({ now.timeIntervalSince($0) < Self.warm }) == true {
            show(tip)
            return
        }
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self, self.pending?.id == id else { return }
            self.pending = nil
            self.show(tip)
        }
        pending = (id, task)
    }

    /// The pointer left the control, or it went away.
    func leave(_ id: UUID) {
        if pending?.id == id { cancelPending() }
        if shown?.id == id { hide() }
        if dismissed == id { dismissed = nil }
        overlayTips.remove(id)
    }

    /// The control moved (a scroll, a resize) or its words changed while its tip shows: the tip follows.
    func update(_ id: UUID, text: String, keys: String?, anchor: CGRect) {
        guard shown?.id == id else { return }
        if text.isEmpty { hide(); return }
        shown = Tip(id: id, text: text, keys: keys, anchor: anchor)
    }

    /// A click, key or scroll: the tip (or the one about to show) goes and stays away from that control.
    func dismissForInput() {
        guard let id = shown?.id ?? pending?.id else { return }
        dismissed = id
        cancelPending()
        hide()
        // Not a move to a neighbor: the next tip waits its rest, so scrolling under a still pointer doesn't
        // flash a tip on every row it passes.
        hiddenAt = nil
    }

    /// The app went to the back: nothing shows over other apps.
    func hide() {
        cancelPending()
        guard shown != nil else { return }
        hiddenAt = Date()
        withAnimation(Motion.hover) { shown = nil }
    }

    private func show(_ tip: Tip) {
        guard appActive(), !blocked || overlayTips.contains(tip.id) else { return }
        withAnimation(Motion.hover) { shown = tip }
    }

    private func cancelPending() {
        pending?.task.cancel()
        pending = nil
    }
}

/// Where a tip sits: centered under its control, above it when there is no room below, kept 8pt inside the
/// window.
enum TipPlacement {
    static let gap: CGFloat = 6
    static let margin: CGFloat = 8

    static func origin(anchor: CGRect, size: CGSize, in bounds: CGSize) -> CGPoint {
        let x = max(margin, min(anchor.midX - size.width / 2, bounds.width - size.width - margin))
        var y = anchor.maxY + gap
        if y + size.height > bounds.height - margin {
            y = max(margin, anchor.minY - gap - size.height)
        }
        return CGPoint(x: x, y: y)
    }
}

extension EnvironmentValues {
    /// The window's tips; nil outside the workspace window, where `.tip` falls back to `.help`.
    @Entry var tips: TipCenter?
    /// Inside the open dropdown or search box, whose tips still show while it is open.
    @Entry var tipInOverlay = false
}

extension View {
    /// Coral's tooltip. `keys` shows as a keycap after the words; empty words show nothing.
    func tip(_ text: String, keys: String? = nil) -> some View {
        modifier(TipModifier(text: text, keys: keys))
    }
}

private struct TipModifier: ViewModifier {
    let text: String
    let keys: String?

    @Environment(\.tips) private var tips
    @Environment(\.tipInOverlay) private var inOverlay
    @State private var id = UUID()
    /// The control's frame, kept without redrawing it on every scroll step.
    @State private var frame = FrameBox()

    func body(content: Content) -> some View {
        if let tips {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    frame.rect = rect
                    tips.update(id, text: text, keys: keys, anchor: rect)
                }
                .onHover { over in
                    if over {
                        tips.hover(id, text: text, keys: keys, anchor: frame.rect, inOverlay: inOverlay)
                    } else {
                        tips.leave(id)
                    }
                }
                .onChange(of: text) { tips.update(id, text: text, keys: keys, anchor: frame.rect) }
                .onChange(of: keys) { tips.update(id, text: text, keys: keys, anchor: frame.rect) }
                .onDisappear { tips.leave(id) }
                .accessibilityHint(keys.map { text.isEmpty ? "" : "\(text), \($0)" } ?? text)
        } else {
            content.help(keys.map { text.isEmpty ? "" : "\(text) \($0)" } ?? text)
        }
    }
}

private final class FrameBox {
    var rect: CGRect = .zero
}

/// The window's one tip, over everything. Never takes the pointer.
struct TipLayer: View {
    let center: TipCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let tip = center.shown {
                    TipCard(text: tip.text, keys: tip.keys)
                        .alignmentGuide(.leading) { d in
                            -TipPlacement.origin(anchor: tip.anchor, size: CGSize(width: d.width, height: d.height),
                                                 in: proxy.size).x
                        }
                        .alignmentGuide(.top) { d in
                            -TipPlacement.origin(anchor: tip.anchor, size: CGSize(width: d.width, height: d.height),
                                                 in: proxy.size).y
                        }
                        .id(tip.id)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            center.hide()
        }
    }
}

/// The card: the words in 12pt, the keys as a keycap, on the popover surface. Long words wrap at 260pt.
struct TipCard: View {
    let text: String
    var keys: String?

    static let maxWidth: CGFloat = 260

    var body: some View {
        HStack(spacing: 6) {
            CappedWidth(width: Self.maxWidth) {
                Text(text)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let keys { Keycap(keys) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.card, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .shadow(color: Theme.popoverShadow, radius: 10, y: 3)
        .fixedSize()
    }
}

/// Offers its content at most `width` and takes only what the content uses, so short words keep a short card.
private struct CappedWidth: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
