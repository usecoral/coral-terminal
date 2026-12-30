import SwiftUI

/// The agent's own icon inside Coral's status ring, with clear space between the two (Figma "Agent marks ·
/// T2.7 · options", B). `size` is the mark's frame: 22 on tabs and ask cards, 30 on the tab header, whose
/// ring is drawn just outside it. The ring says the state: amber needs you, a spinning blue arc while working,
/// green when done, nothing when idle. Every change between states animates; the ring is never removed or re-inserted.
/// Figma BG-A: a turn that ended with work still running closes the arc to a faint ring, and one dot keeps circling it.
struct AgentMark: View {
    let kind: AgentKind
    let status: AgentStatus
    /// What still runs after the turn ended (`TabItem.inBackground`); nil while it works on your prompt.
    var background: BackgroundWork? = nil
    /// Snoozed (AS9, Figma SZ2): the quiet look. A faint ring, a slow orbit while it works, still when it rests.
    /// Needs you keeps its amber and pulse.
    var quiet = false
    let size: CGFloat

    var body: some View {
        let geometry = AgentMarkGeometry(size: size)
        AgentGlyph(kind: kind, size: geometry.logo)
            .frame(width: geometry.size, height: geometry.size)
            // Overlays may overflow: the header's ring and every needs-you pulse reach past the frame.
            .overlay {
                AgentStatusRing(status: status, background: status == .working && (background != nil || quiet),
                                quiet: quiet && status != .needsYou, geometry: geometry)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    /// "Claude Code, turn ended, 3 still running: 1 agent, 1 shell, 1 monitor".
    private var label: String {
        if status == .working, let background {
            return "\(kind.displayName), turn ended, \(background.running.count) still running: \(background.spokenKinds)"
        }
        return status == .idle ? kind.displayName : "\(kind.displayName), \(status.sectionTitle)"
    }
}

/// The agent's icon where no state shows (settings rows, authors, column heads): about three quarters of
/// `size`, centred on whole points, since no room is kept for a ring.
struct AgentIcon: View {
    let kind: AgentKind
    let size: CGFloat

    var body: some View {
        let size = max(0, size)
        AgentGlyph(kind: kind, size: max(0, size - 2 * (size / 8).rounded()))
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind.displayName)
    }
}

/// Where the icon and ring sit inside a mark (Figma's mark components). Pure, so the tests can pin it.
struct AgentMarkGeometry: Equatable {
    /// The icon's side.
    let logo: CGFloat
    /// Radius of the ring stroke's centre line, from the mark's centre.
    let ringRadius: CGFloat
    let lineWidth: CGFloat
    /// How far the needs-you pulse spreads past the ring's outer edge.
    let pulseSpread: CGFloat
    /// The mark's frame side (the size, never negative).
    let size: CGFloat

    init(size: CGFloat) {
        let s = size.isFinite ? max(0, size) : 0
        self.size = s
        if s >= 30 {
            // Header: the ring sits just outside the frame without changing layout, 5pt clear of the icon.
            logo = s - 10
            lineWidth = 2
            ringRadius = s / 2 + lineWidth / 2
            pulseSpread = 4
        } else if s >= 22 {
            // Tab and ask card: the ring is drawn inside the frame, with clear space between it and the icon
            // (2.5pt), so the ring reads as Coral's and never as part of the maker's icon. The inset is even,
            // so the centred icon lands on whole points.
            lineWidth = 1.5
            ringRadius = s / 2 - lineWidth / 2
            logo = s - 8
            pulseSpread = 4 * s / 24
        } else {
            // Below the smallest Figma size, scale the 22pt mark down so the ring keeps its distance.
            let k = s / 22
            lineWidth = 1.5 * k
            ringRadius = max(0, s / 2 - lineWidth / 2)
            logo = 14 * k
            pulseSpread = 4 * s / 24
        }
    }

    /// Side of the square the ring and its pulse draw in, centred on the mark.
    var ringCanvas: CGFloat { 2 * (ringRadius + lineWidth / 2 + pulseSpread + 1) }
}

/// The status ring: one stroked circle whose color, sweep, opacity and scale animate between states, so no
/// change ever swaps views. While working, a 290° arc spins clockwise (one turn per 1.1 s); leaving working
/// closes it to a full circle, where the rotation no longer shows, so the spin stops without a jump. Background work
/// (BG-A): the closed ring dims and a dot orbits it, one turn per 3 s; with Reduce Motion the dot rests at 12 o'clock.
private struct AgentStatusRing: View {
    let status: AgentStatus
    /// Working with the turn over: only background work runs.
    let background: Bool
    /// Snoozed: a resting ring is faint too.
    let quiet: Bool
    let geometry: AgentMarkGeometry

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The status the last render showed: lets a ring coming back from idle take its new color at once.
    @State private var previous: AgentStatus
    /// The last status that wasn't idle: an idle ring fades out in the color it had.
    @State private var held: AgentStatus
    /// Keeps the clock running for a moment after working or needs you ends, so the arc keeps turning while it
    /// closes and the pulse keeps moving while it fades.
    @State private var settling = false
    /// How it has moved for a moment now: Core Animation turns it from here (`LiveMotion`), and the clock below
    /// stops until the next change.
    @State private var steady: Motions?

    /// Figma's working arc is about 290°.
    static let workingSweep: CGFloat = 0.806
    private static let spinPeriod: TimeInterval = 1.1
    private static let orbitPeriod: TimeInterval = 3
    /// The faint ring the dot circles.
    private static let backgroundRingOpacity = 0.35
    private static let pulsePeriod: TimeInterval = 1.8
    private static let settleTime: Duration = .seconds(1)

    init(status: AgentStatus, background: Bool, quiet: Bool = false, geometry: AgentMarkGeometry) {
        self.status = status
        self.background = background
        self.quiet = quiet
        self.geometry = geometry
        _previous = State(initialValue: status)
        _held = State(initialValue: status == .idle ? .done : status)
    }

    private var isLive: Bool { status == .working || status == .needsYou }

    private var color: Color {
        switch status == .idle ? held : status {
        case .needsYou: Theme.needs
        case .working: Theme.working
        case .done, .idle: Theme.done
        }
    }

    /// Everything that changes how the ring moves.
    private struct Motions: Equatable {
        var status: AgentStatus
        var background: Bool
        var quiet: Bool
    }

    /// The ring as it moves once a change has settled.
    private var motion: LiveMotion.Shape {
        let g = geometry
        if status == .needsYou {
            return .pulse(radius: g.ringRadius, line: g.lineWidth, spread: g.pulseSpread, period: Self.pulsePeriod)
        }
        if background {
            return .orbit(radius: g.ringRadius, line: g.lineWidth, dot: max(3, g.lineWidth * 2.6),
                          ringOpacity: Self.backgroundRingOpacity, period: Self.orbitPeriod)
        }
        return .arc(radius: g.ringRadius, line: g.lineWidth, sweep: Self.workingSweep, period: Self.spinPeriod)
    }

    private var ringAnimation: Animation { reduceMotion ? .easeInOut(duration: 0.2) : Motion.status }

    var body: some View {
        let g = geometry
        let idle = status == .idle
        let working = status == .working && !background
        let orbiting = status == .working && background
        let pulsing = status == .needsYou && !reduceMotion
        // Reduce Motion: the arc never opens or closes; a static arc and the full ring crossfade instead.
        let sweep: CGFloat = working && !reduceMotion ? Self.workingSweep : 1
        let staticArc = working && reduceMotion
        let fromIdle = previous == .idle && !idle
        let motions = Motions(status: status, background: background, quiet: quiet)
        let handed = steady == motions && isLive && !reduceMotion
        let running = !reduceMotion && !handed && (isLive || settling)
        let diameter = 2 * g.ringRadius
        let stroke = StrokeStyle(lineWidth: g.lineWidth, lineCap: .round)
        let color = color
        let ringAnimation = ringAnimation

        TimelineView(.animation(paused: !running)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let spin = running ? t.truncatingRemainder(dividingBy: Self.spinPeriod) / Self.spinPeriod * 360 : 0
            let orbit = running && orbiting ? t.truncatingRemainder(dividingBy: Self.orbitPeriod) / Self.orbitPeriod * 2 * .pi : 0
            let dot = max(3, g.lineWidth * 2.6)
            ZStack {
                PulseRing(phase: t.truncatingRemainder(dividingBy: Self.pulsePeriod) / Self.pulsePeriod,
                          edge: g.ringRadius + g.lineWidth / 2, spread: g.pulseSpread)
                    .opacity(pulsing ? 1 : 0)
                ZStack {
                    Circle()
                        .trim(from: 0, to: sweep)
                        .stroke(style: stroke)
                        .frame(width: diameter, height: diameter)
                        // The clock drives the angle frame by frame; never tween it with a state change.
                        .animation(nil) { $0.rotationEffect(.degrees(-90 + spin)) }
                        .opacity(staticArc ? 0 : orbiting || quiet ? Self.backgroundRingOpacity : 1)
                    Circle()
                        .trim(from: 0, to: Self.workingSweep)
                        .stroke(style: stroke)
                        .frame(width: diameter, height: diameter)
                        .rotationEffect(.degrees(-90))
                        .opacity(staticArc ? 1 : 0)
                    // The dot lifts off the closing arc and keeps circling; it joins the ring again when all is done.
                    Circle()
                        .frame(width: dot, height: dot)
                        .animation(nil) {
                            $0.offset(x: g.ringRadius * sin(orbit), y: -g.ringRadius * cos(orbit))
                        }
                        .opacity(orbiting ? 1 : 0)
                        .scaleEffect(orbiting || reduceMotion ? 1 : 0.4)
                }
                .animation(fromIdle ? nil : ringAnimation) { $0.foregroundStyle(color) }
            }
        }
        .opacity(handed ? 0 : 1)
        .overlay {
            if handed { LiveMotion(shape: motion, color: color) }
        }
        // One takes over from the other at the same angle: never a crossfade.
        .transaction(value: handed) { $0.animation = nil }
        .frame(width: g.ringCanvas, height: g.ringCanvas)
        .opacity(idle ? 0 : 1)
        .scaleEffect(idle && !reduceMotion ? 0.85 : 1)
        .animation(ringAnimation, value: status)
        .animation(ringAnimation, value: background)
        .animation(ringAnimation, value: quiet)
        .onChange(of: status) { old, new in
            if new != .idle { held = new }
            previous = new
            let wasLive = old == .working || old == .needsYou
            if wasLive && !isLive { settling = true }
        }
        .task(id: motions) {
            try? await Task.sleep(for: Self.settleTime)
            guard !Task.isCancelled else { return }
            settling = false
            steady = motions
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Needs you: a ring that grows out from the status ring's edge and fades, over the first 70% of each period
/// (Coral's StatusRing timing).
private struct PulseRing: View {
    /// 0..<1 through the period.
    let phase: Double
    /// Radius of the status ring's outer edge.
    let edge: CGFloat
    let spread: CGFloat

    var body: some View {
        Canvas { ctx, size in
            guard phase < 0.7, spread > 0 else { return }
            let q = phase / 0.7
            let eased = 1 - (1 - q) * (1 - q)
            let w = spread * eased
            guard w > 0.05 else { return }
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = edge + w / 2
            let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.stroke(ring, with: .color(Theme.needs.opacity(0.55 * (1 - eased))), lineWidth: w)
        }
    }
}
