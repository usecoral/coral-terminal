import AppKit
import CoralKit
import CoralParts
import SwiftUI

// Two small things any node may ask for (K6, docs/36 §9.1, herdr's `.tooltip(text)` and `.on_scroll_wheel(...)`):
// a tooltip and the scroll wheel. Both stay inside the mod's own area: a tip is drawn there, never over Coral's
// chrome or an ask, and the wheel is told only while the pointer is over the part of the node that shows there.

// MARK: Tooltips

/// `tooltip: "words"` on any node: a tip in Coral's look, after the pointer rests 600 ms, under the node (above it
/// when there is no room), drawn inside the mod's area and clipped to it. One line of words: line breaks are folded
/// to " · ", at most `limit` characters, `lines` lines. It waits while any of Coral's overlays is open or any tab has
/// an ask waiting (`TipCenter.modsBlocked`). VoiceOver hears the words as the node's hint.
struct PartTooltip: ViewModifier {
    let node: PartNode
    @Environment(\.partTips) private var tips
    @Environment(\.tips) private var center
    @Environment(\.partSurfaceSize) private var surface
    @State private var id = UUID()
    @State private var frame = PartTipFrame()

    static let limit = 200
    static let lines = 5

    /// What the tip says: the node's words as one plain line, cut, or nil for none. Never the words of Coral's own
    /// asks.
    static func words(_ node: PartNode) -> String? {
        guard let said = node.text("tooltip") else { return nil }
        let folded = said.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " · ")
        let plain = String(String.UnicodeScalarView(folded.unicodeScalars.filter {
            ![.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        })).trimmingCharacters(in: .whitespaces)
        guard !plain.isEmpty, PartCheck.trustWord(in: plain) == nil else { return nil }
        return String(plain.prefix(limit))
    }

    /// The node's place in the mod's area, clipped to the area; nil when none of it shows there.
    static func anchor(_ rect: CGRect, in surface: CGSize) -> CGRect? {
        let shown = rect.intersection(CGRect(origin: .zero, size: surface))
        return shown.isNull || shown.width < 1 || shown.height < 1 ? nil : shown
    }

    func body(content: Content) -> some View {
        if let words = Self.words(node) {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PartSurface.space)) } action: { frame.rect = $0 }
                .onHover { over in
                    guard let tips else { return }
                    if over, center?.modsBlocked != true, let anchor = Self.anchor(frame.rect, in: surface) {
                        tips.hover(id, text: words, anchor: anchor)
                    } else {
                        tips.leave(id)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { tips?.dismiss() })
                .onDisappear { tips?.leave(id) }
                .onChange(of: center?.modsBlocked) { _, held in if held == true { tips?.dismiss() } }
                .accessibilityHint(words)
        } else {
            content
        }
    }
}

private final class PartTipFrame {
    var rect = CGRect.zero
}

/// The mod area's one tip.
@MainActor
@Observable
final class PartTips {
    struct Tip: Equatable {
        var id: UUID
        var text: String
        /// The node in the area's points, clipped to it.
        var anchor: CGRect
    }

    private(set) var shown: Tip?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var pendingID: UUID?
    /// The rest before a tip shows, as Coral's own.
    @ObservationIgnored var delay: Duration = TipCenter.delay

    func hover(_ id: UUID, text: String, anchor: CGRect) {
        let tip = Tip(id: id, text: text, anchor: anchor)
        pending?.cancel()
        if shown != nil {
            shown = tip
            return
        }
        pendingID = id
        pending = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.delay)
            guard !Task.isCancelled, self.pendingID == id else { return }
            self.shown = tip
        }
    }

    func leave(_ id: UUID) {
        if pendingID == id { pending?.cancel(); pendingID = nil }
        if shown?.id == id { shown = nil }
    }

    /// A click, or Coral's own overlay or ask came: the tip goes.
    func dismiss() {
        pending?.cancel()
        pendingID = nil
        shown = nil
    }
}

extension EnvironmentValues {
    @Entry var partTips: PartTips? = nil
}

/// The tip, inside the mod's area: under its node, above it when there is no room, 8 points inside the area's edges.
struct PartTipLayer: View {
    let tip: PartTips.Tip

    var body: some View {
        GeometryReader { proxy in
            PartTipCard(text: tip.text)
                .alignmentGuide(.leading) { d in -TipPlacement.origin(anchor: tip.anchor, size: CGSize(width: d.width, height: d.height), in: proxy.size).x }
                .alignmentGuide(.top) { d in -TipPlacement.origin(anchor: tip.anchor, size: CGSize(width: d.width, height: d.height), in: proxy.size).y }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Coral's tip card, held to `PartTooltip.lines` lines.
struct PartTipCard: View {
    let text: String

    var body: some View {
        Text(text)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textPrimary)
            .lineLimit(PartTooltip.lines)
            .frame(maxWidth: TipCard.maxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Theme.card, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.popoverHairline, lineWidth: 1))
            .shadow(color: Theme.popoverShadow, radius: 10, y: 3)
            .fixedSize()
    }
}

// MARK: The wheel

/// `onWheel: "name"` on any node: the scroll wheel and the trackpad's two-finger scroll over the node go to the mod's
/// `onEvent(name, { dx, dy, x, y, payload? })`, and not to what is behind it. `dx` and `dy` are points, as macOS gives
/// them (a mouse's notch is 8), positive `dy` when the content would move down (scrolling up), as herdr's `delta.y`;
/// `x` and `y` are where the pointer is, as fractions of the node. Gathered and told at most 30 a second, the deltas
/// summed. One reader per mod area (`PartWheelHub`): over nested nodes the innermost hears it. Nothing while one of
/// Coral's overlays is open or an ask waits. VoiceOver gets Scroll up and Scroll down, one notch each.
struct PartWheel: ViewModifier {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partWheels) private var hub
    @Environment(\.isEnabled) private var enabled
    @State private var id = UUID()
    @State private var gate = PartWheelGate()

    /// What one VoiceOver action sends: a mouse's notch, as the wheel says it.
    static let notch = 8.0

    /// The handler's name, when the node names one.
    static func handler(_ node: PartNode) -> String? {
        guard let name = node.text("onWheel"), !name.isEmpty, name.utf8.count <= 64 else { return nil }
        return name
    }

    func body(content: Content) -> some View {
        if let name = Self.handler(node) {
            content
                .contentShape(.rect)
                // SwiftUI's hover is the node's when nothing lies over it: under a sheet, a popover or one of Coral's
                // own cards the mod hears nothing.
                .onContinuousHover { phase in
                    if case .active = phase { hub?.hovered(id, true) } else { hub?.hovered(id, false) }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PartSurface.space)) } action: { rect in
                    hub?.place(id, frame: rect, enabled: enabled) { delta, x, y in
                        gate.add(dx: delta.width, dy: delta.height, x: x, y: y) { send(name, $0) }
                    }
                }
                .onChange(of: enabled) { _, now in hub?.enable(id, now) }
                .onDisappear { hub?.remove(id) }
                .accessibilityAction(named: "Scroll up") { send(name, .init(dx: 0, dy: Self.notch, x: 0.5, y: 0.5)) }
                .accessibilityAction(named: "Scroll down") { send(name, .init(dx: 0, dy: -Self.notch, x: 0.5, y: 0.5)) }
        } else {
            content
        }
    }

    private func send(_ name: String, _ wheel: PartWheelGate.Sum) {
        var object: [String: JSONValue] = ["dx": .number(wheel.dx), "dy": .number(wheel.dy), "x": .number(wheel.x), "y": .number(wheel.y)]
        if let payload = node.props["payload"] { object["payload"] = payload }
        host?.send(.event(name, payload: .object(object)))
    }
}

/// The mod area's wheel nodes and which one a step goes to: of those the pointer is over (hovered, so nothing lies
/// over them), inside the part that shows in the area, the smallest, which is the innermost.
@MainActor
final class PartWheelHub {
    struct Region {
        var frame = CGRect.zero
        var hovered = false
        var enabled = true
        var take: ((CGSize, Double, Double) -> Void)?
    }

    private(set) var regions: [UUID: Region] = [:]
    /// The area's size: a step outside it, or over a node's clipped part, goes nowhere.
    var surface = CGSize.zero
    /// True while one of Coral's overlays is open or an ask waits: no step goes to a mod.
    var held: () -> Bool = { false }

    var isEmpty: Bool { regions.isEmpty }

    func place(_ id: UUID, frame: CGRect, enabled: Bool, take: @escaping (CGSize, Double, Double) -> Void) {
        var region = regions[id] ?? Region()
        region.frame = frame
        region.enabled = enabled
        region.take = take
        regions[id] = region
    }

    func hovered(_ id: UUID, _ over: Bool) { regions[id]?.hovered = over }
    func enable(_ id: UUID, _ on: Bool) { regions[id]?.enabled = on }
    func remove(_ id: UUID) { regions[id] = nil }

    /// Hands a step at `point` (the area's points) to the innermost node under it. False when none takes it, so
    /// it goes on to what is behind.
    func scroll(_ delta: CGSize, at point: CGPoint) -> Bool {
        guard !held(), CGRect(origin: .zero, size: surface).contains(point) else { return false }
        let under = regions.values.filter { $0.hovered && $0.enabled && $0.take != nil && $0.frame.contains(point) }
        guard let inner = under.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              inner.frame.width > 0, inner.frame.height > 0 else { return false }
        inner.take?(delta, min(max((point.x - inner.frame.minX) / inner.frame.width, 0), 1),
                    min(max((point.y - inner.frame.minY) / inner.frame.height, 0), 1))
        return true
    }
}

extension EnvironmentValues {
    @Entry var partWheels: PartWheelHub? = nil
}

/// Gathers the wheel's steps and lets them out at most `perSecond` times a second: the first at once, the rest
/// summed and told when the time is up, so a trackpad's 120 small steps a second are 30 calls, and none is lost.
@MainActor
final class PartWheelGate {
    struct Sum: Equatable {
        var dx: Double
        var dy: Double
        var x: Double
        var y: Double
    }

    static let perSecond = 30.0
    /// The most one call says either way: a fling is many calls, not one huge number.
    static let most = 2_000.0

    private var waiting: Sum?
    private var sentAt: ContinuousClock.Instant?
    private var flushing = false
    /// The clock, for tests.
    var now: () -> ContinuousClock.Instant = { .now }
    /// Waits for the rest of the interval; a test makes it wait for nothing and flushes by hand.
    var wait: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    func add(dx: Double, dy: Double, x: Double, y: Double, send: @escaping (Sum) -> Void) {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        var sum = waiting ?? Sum(dx: 0, dy: 0, x: x, y: y)
        sum.dx = min(max(sum.dx + dx, -Self.most), Self.most)
        sum.dy = min(max(sum.dy + dy, -Self.most), Self.most)
        sum.x = x
        sum.y = y
        waiting = sum
        let interval = Duration.seconds(1 / Self.perSecond)
        let since = sentAt.map { now() - $0 } ?? interval
        if since >= interval, !flushing {
            flush(send)
            return
        }
        guard !flushing else { return }
        flushing = true
        Task { @MainActor [weak self] in
            await self?.wait(interval - since)
            guard let self else { return }
            self.flushing = false
            self.flush(send)
        }
    }

    private func flush(_ send: (Sum) -> Void) {
        guard let sum = waiting else { return }
        waiting = nil
        sentAt = now()
        send(Sum(dx: (sum.dx * 10).rounded() / 10, dy: (sum.dy * 10).rounded() / 10,
                 x: (sum.x * 1_000).rounded() / 1_000, y: (sum.y * 1_000).rounded() / 1_000))
    }
}

/// The area's one reader of the wheel: sits at the area's top left with no size of its own, and hands each step
/// over the area to the hub. Present only while the tree has a node that takes the wheel.
struct PartWheelReader: NSViewRepresentable {
    let hub: PartWheelHub

    final class Reader: NSView {
        var hub: PartWheelHub?
        nonisolated(unsafe) private var monitor: Any?

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let hub = self.hub, !hub.isEmpty, event.window === self.window else { return event }
                let local = self.convert(event.locationInWindow, from: nil)
                let point = CGPoint(x: local.x, y: self.isFlipped ? local.y : -local.y)
                let precise = event.hasPreciseScrollingDeltas
                let delta = CGSize(width: event.scrollingDeltaX * (precise ? 1 : 8), height: event.scrollingDeltaY * (precise ? 1 : 8))
                return hub.scroll(delta, at: point) ? nil : event
            }
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) { view.hub = hub }
}
