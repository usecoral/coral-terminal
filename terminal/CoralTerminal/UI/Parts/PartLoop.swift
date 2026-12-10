import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// What a `loop` node asks (P2.3, docs/36 §9.4): one property of what is inside it going back and forth for as long
/// as it shows, run by the host with no code of the Part's.
///
///     loop({ property: "opacity", from: 0.4, to: 1, period: 1200 }, shape({ kind: "circle", fill: "working" }))
///
/// `property`: `opacity`, `scale`, `x`, `y` (points) or `rotate` (degrees; it turns round and round, the others swing
/// there and back). `period` is one full cycle in milliseconds.
struct PartLoopModel: Equatable {
    enum Property: String, CaseIterable { case opacity, scale, x, y, rotate }

    let property: Property
    let from: Double
    let to: Double
    /// Seconds.
    let period: Double

    /// More loops than this in one tree and none of them runs.
    static let limit = 16
    /// The host draws a loop at most this often.
    static let framesPerSecond = 30.0

    init?(_ node: PartNode) {
        guard node.type == PartPrimitive.loop.rawValue, let property = node.text("property").flatMap(Property.init) else { return nil }
        self.property = property
        let range: ClosedRange<Double> = switch property {
        case .opacity: 0...1
        case .scale: 0.1...4
        case .x, .y: -2_000...2_000
        case .rotate: -3_600...3_600
        }
        let rest: (from: Double, to: Double) = switch property {
        case .opacity: (0.4, 1)
        case .scale: (0.9, 1)
        case .x, .y: (0, 0)
        case .rotate: (0, 360)
        }
        from = node.number("from", in: range).map(Double.init) ?? rest.from
        to = node.number("to", in: range).map(Double.init) ?? rest.to
        // Opacity never faster than 2.5 times a second: under the three flashes a second that can harm.
        period = Double(node.number("period", in: (property == .opacity ? 400 : 200)...60_000) ?? 1_200) / 1_000
    }

    /// The value `seconds` in. A turn runs from `from` to `to` and starts over; anything else eases there and back.
    func value(at seconds: Double) -> Double {
        let phase = (seconds / period).truncatingRemainder(dividingBy: 1)
        if property == .rotate { return from + (to - from) * phase }
        return from + (to - from) * (1 - cos(phase * 2 * .pi)) / 2
    }

    /// Where it stands when it doesn't run (Reduce Motion, Low Power Mode, too many loops): at `to`, the full form.
    var rest: Double { property == .rotate ? from : to }

    /// `loop` nodes, and herdr boxes that loop or spin (P8.9 S2): past `limit` together, none runs.
    static func count(in tree: PartNode) -> Int {
        var own = tree.type == PartPrimitive.loop.rawValue ? 1 : 0
        if tree.type == PartPrimitive.box.rawValue, case .object(let s)? = tree.props["style"], s["loop"] != nil || s["spin"] != nil { own = 1 }
        return tree.children.reduce(own) { $0 + count(in: $1) }
    }
}

extension EnvironmentValues {
    /// False when the tree holds more loops than the host runs: then each stands still.
    @Entry var partRunsLoops = true
}

/// A loop, run by the host at 30 frames a second at most, and only while someone can see it: it stands still under
/// Reduce Motion, in Low Power Mode and while its window doesn't show.
struct PartLoop: View {
    let node: PartNode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partRunsLoops) private var allowed
    @State private var seen = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    /// Whether it runs, or stands at its rest.
    static func runs(reduceMotion: Bool, allowed: Bool, seen: Bool, lowPower: Bool) -> Bool {
        !reduceMotion && allowed && seen && !lowPower
    }

    var body: some View {
        let children = VStack(alignment: node.horizontalAlignment, spacing: node.gap) { PartChildren(node: node) }
        if let model = PartLoopModel(node) {
            let runs = Self.runs(reduceMotion: reduceMotion, allowed: allowed, seen: seen, lowPower: lowPower)
            TimelineView(.animation(minimumInterval: 1 / PartLoopModel.framesPerSecond, paused: !runs)) { timeline in
                children.modifier(PartLoopEffect(model: model, value: runs ? model.value(at: timeline.date.timeIntervalSinceReferenceDate) : model.rest))
            }
            // No size of its own: it only watches the window.
            .background(PartSeen { seen = $0 }.frame(width: 0, height: 0))
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        } else {
            // No property it knows: what is inside still shows.
            children
        }
    }
}

private struct PartLoopEffect: ViewModifier {
    let model: PartLoopModel
    let value: Double

    func body(content: Content) -> some View {
        switch model.property {
        case .opacity: content.opacity(value)
        case .scale: content.scaleEffect(value)
        case .x: content.offset(x: value)
        case .y: content.offset(y: value)
        case .rotate: content.rotationEffect(.degrees(value))
        }
    }
}

/// Whether the view is in a window some of which shows.
struct PartSeen: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class Watcher: NSView {
        var changed: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let window {
                observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                                  queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tell() }
                }
            }
            tell()
        }

        private func tell() {
            let seen = window?.occlusionState.contains(.visible) == true
            // Not during a view update.
            DispatchQueue.main.async { [weak self] in self?.changed?(seen) }
        }
    }

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) { view.changed = changed }
}
