import AppKit
import SwiftUI

/// The marks that move for as long as an agent works (the spinning arc, the orbiting dot, the needs-you pulse, the
/// breathing dot), drawn by Core Animation. The render server turns them, so a mark that moves for an hour costs the
/// app nothing. A SwiftUI clock here redrew the whole window's view graph on every frame, a chat's entries included.
///
/// The phase comes from the wall clock, as `AgentStatusRing`'s own clock does, so one takes over from the other
/// without a jump. AppKit views don't draw in an `ImageRenderer`: whoever shows this starts with SwiftUI's drawing.
struct LiveMotion: NSViewRepresentable {
    enum Shape: Equatable {
        /// An open arc turning clockwise, `sweep` of a full circle.
        case arc(radius: CGFloat, line: CGFloat, sweep: CGFloat, period: TimeInterval)
        /// A faint full ring with a dot circling it.
        case orbit(radius: CGFloat, line: CGFloat, dot: CGFloat, ringOpacity: Double, period: TimeInterval)
        /// A full ring that sends a wave out from its outer edge over the first 70% of each period.
        case pulse(radius: CGFloat, line: CGFloat, spread: CGFloat, period: TimeInterval)
        /// A dot that dims to `low` and back, `half` each way.
        case breathe(diameter: CGFloat, low: Double, half: TimeInterval)
    }

    let shape: Shape
    let color: Color

    func makeNSView(context: Context) -> LiveMotionView { LiveMotionView() }

    func updateNSView(_ view: LiveMotionView, context: Context) {
        view.show(shape, color: color.resolve(in: context.environment).cgColor)
    }
}

final class LiveMotionView: NSView {
    private var shape: LiveMotion.Shape?
    private var color: CGColor?
    /// What moves, centered in the view.
    private let mover = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(mover)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// y goes down, so a growing angle turns clockwise.
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ shape: LiveMotion.Shape, color: CGColor) {
        guard shape != self.shape || color != self.color else { return }
        self.shape = shape
        self.color = color
        build()
    }

    override func layout() {
        super.layout()
        still { mover.position = CGPoint(x: bounds.midX, y: bounds.midY) }
    }

    /// Core Animation drops the animations of a layer that leaves its window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { build() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        build()
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func build() {
        guard let shape, let color else { return }
        still {
            mover.removeAllAnimations()
            mover.sublayers?.forEach { $0.removeFromSuperlayer() }
            mover.position = CGPoint(x: bounds.midX, y: bounds.midY)
            switch shape {
            case let .arc(radius, line, sweep, period):
                mover.addSublayer(ring(radius, line: line, sweep: sweep, color: color))
                mover.add(turn(period), forKey: "motion")
            case let .orbit(radius, line, dot, ringOpacity, period):
                let track = ring(radius, line: line, sweep: 1, color: color)
                track.opacity = Float(ringOpacity)
                mover.addSublayer(track)
                mover.addSublayer(disc(dot, at: CGPoint(x: 0, y: -radius), color: color))
                mover.add(turn(period), forKey: "motion")
            case let .pulse(radius, line, spread, period):
                let wave = ring(radius, line: line, sweep: 1, color: color)
                wave.opacity = 0
                mover.addSublayer(wave)
                mover.addSublayer(ring(radius, line: line, sweep: 1, color: color))
                wave.add(Self.wave(edge: radius + line / 2, spread: spread, period: period), forKey: "motion")
            case let .breathe(diameter, low, half):
                mover.addSublayer(disc(diameter, at: .zero, color: color))
                let dim = CABasicAnimation(keyPath: "opacity")
                dim.fromValue = 1
                dim.toValue = low
                dim.duration = half
                dim.autoreverses = true
                dim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                mover.add(Self.forever(dim, period: half * 2), forKey: "motion")
            }
        }
    }

    private func ring(_ radius: CGFloat, line: CGFloat, sweep: CGFloat, color: CGColor) -> CAShapeLayer {
        let layer = CAShapeLayer()
        let path = CGMutablePath()
        path.addArc(center: .zero, radius: max(0, radius), startAngle: -.pi / 2, endAngle: -.pi / 2 + sweep * 2 * .pi,
                    clockwise: false)
        layer.path = path
        layer.fillColor = nil
        layer.strokeColor = color
        layer.lineWidth = line
        layer.lineCap = .round
        layer.contentsScale = window?.backingScaleFactor ?? 2
        return layer
    }

    private func disc(_ diameter: CGFloat, at center: CGPoint, color: CGColor) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = CGPath(ellipseIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                              width: diameter, height: diameter), transform: nil)
        layer.fillColor = color
        layer.contentsScale = window?.backingScaleFactor ?? 2
        return layer
    }

    private func turn(_ period: TimeInterval) -> CAAnimation {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = period
        return Self.forever(turn, period: period)
    }

    /// Repeats without end, at the place in its period the wall clock is at.
    private static func forever(_ animation: CAAnimation, period: TimeInterval) -> CAAnimation {
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.beginTime = CACurrentMediaTime()
            - Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        return animation
    }

    /// `PulseRing`'s wave as key frames: a ring that widens outward from `edge` as it fades, then rests.
    private static func wave(edge: CGFloat, spread: CGFloat, period: TimeInterval) -> CAAnimation {
        let steps = 12
        var paths: [CGPath] = [], widths: [CGFloat] = [], opacities: [Double] = [], times: [NSNumber] = []
        for i in 0...steps {
            let q = Double(i) / Double(steps)
            let eased = 1 - (1 - q) * (1 - q)
            let width = max(0.01, spread * eased)
            let r = edge + width / 2
            paths.append(CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil))
            widths.append(width)
            opacities.append(0.55 * (1 - eased))
            times.append(NSNumber(value: q * 0.7))
        }
        func frames(_ key: String, _ values: [Any]) -> CAAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values + [values[values.count - 1]]
            animation.keyTimes = times + [1]
            animation.duration = period
            return animation
        }
        let group = CAAnimationGroup()
        group.animations = [frames("path", paths), frames("lineWidth", widths), frames("opacity", opacities)]
        group.duration = period
        return forever(group, period: period)
    }
}
