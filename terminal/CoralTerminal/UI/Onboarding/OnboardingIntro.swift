import SwiftUI

/// Coral Terminal's icon drawn in code: a black tile, five white dots in a prompt chevron and the coral cursor with
/// its dim afterimage. The tile is the app icon's own black in Light and Dark alike, as in the Dock.
struct TerminalIconMark: View {
    var size: CGFloat = 96
    /// How far the rim's light has swept, 0 to 1 (the intro's last beat); nil draws no sweep.
    var sweep: Double? = nil

    /// Dot centres on a unit tile (Figma 2 · K6).
    static let prompt: [CGPoint] = [
        CGPoint(x: 0.242, y: 0.258), CGPoint(x: 0.370, y: 0.379), CGPoint(x: 0.497, y: 0.500),
        CGPoint(x: 0.370, y: 0.621), CGPoint(x: 0.242, y: 0.742),
    ]
    static let cursor = CGPoint(x: 0.630, y: 0.742)
    static let cursorDim = CGPoint(x: 0.776, y: 0.742)
    static let dot: CGFloat = 0.1067
    static let corner: CGFloat = 0.223

    var body: some View {
        Canvas { context, canvasSize in
            Self.draw(in: &context, rect: CGRect(origin: .zero, size: canvasSize), tile: 1, dots: 1, cursor: 1,
                      sweep: sweep)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The icon in `rect`, each part at its own strength (the intro builds it up).
    static func draw(in context: inout GraphicsContext, rect: CGRect, tile: Double, dots: Double, cursor: Double,
                     sweep: Double?) {
        let side = rect.width
        let shape = RoundedRectangle(cornerRadius: side * corner, style: .continuous).path(in: rect)
        if tile > 0 {
            context.fill(shape, with: .color(Palette.TerminalIcon.tile.opacity(tile)))
            context.stroke(shape, with: .color(Palette.TerminalIcon.dot.opacity(0.14 * tile)), lineWidth: max(1, side / 160))
            if let sweep, sweep > 0, sweep < 1 {
                // The rim catches light once, left to right.
                var lit = context
                lit.clip(to: shape.strokedPath(StrokeStyle(lineWidth: max(1.5, side / 90))))
                let x = rect.minX + rect.width * (sweep * 1.4 - 0.2)
                lit.fill(Path(rect), with: .linearGradient(
                    Gradient(colors: [Palette.TerminalIcon.dot.opacity(0), Palette.TerminalIcon.dot.opacity(0.7 * tile),
                              Palette.TerminalIcon.dot.opacity(0)]),
                    startPoint: CGPoint(x: x - side * 0.2, y: rect.minY), endPoint: CGPoint(x: x + side * 0.2, y: rect.maxY)))
            }
        }
        let d = side * dot
        func circle(_ p: CGPoint) -> Path {
            Path(ellipseIn: CGRect(x: rect.minX + p.x * side - d / 2, y: rect.minY + p.y * side - d / 2, width: d, height: d))
        }
        if dots > 0 { for p in prompt { context.fill(circle(p), with: .color(Palette.TerminalIcon.dot.opacity(dots))) } }
        if cursor > 0 {
            context.fill(circle(Self.cursor), with: .color(Theme.coral.opacity(cursor)))
            context.fill(circle(cursorDim), with: .color(Theme.coral.opacity(0.45 * cursor)))
        }
    }
}

/// The first animation (Figma section 2, 4.4 s), drawn once on the first run: a coral cursor blinks, dot-text boots
/// up the window, five of its dots lift out and snap into the icon's prompt chevron, the cursor lands after it and
/// the black tile grows behind them. Any key or click ends it; Reduce Motion never plays it.
struct OnboardingIntro: View {
    /// Welcome's icon flies out of the spot this marks.
    let icon: Namespace.ID
    let done: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()
    @State private var ended = false

    static let length: Double = 4.4
    /// Where the icon ends, on the 800 × 520 card: its centre and side.
    static let iconCenter = CGPoint(x: 400, y: 260)
    static let iconSide: CGFloat = 198

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSince(start)
            Canvas { context, size in draw(&context, size: size, t: t) }
                .onChange(of: t >= Self.length) { _, over in if over { finish() } }
        }
        // Where the icon ends: Welcome's icon starts here (`matchedGeometryEffect`).
        // Placed by `position` (layout), not `offset` (drawing only), so the matched frame is where it shows.
        .overlay {
            Color.clear
                .frame(width: Self.iconSide, height: Self.iconSide)
                .matchedGeometryEffect(id: OnboardingLayer.iconID, in: icon)
                .position(Self.iconCenter)
        }
        .contentShape(.rect)
        .onTapGesture { finish() }
        .accessibilityElement()
        .accessibilityLabel("Coral Terminal")
        .accessibilityAddTraits(.isImage)
        .onAppear { start = Date() }
    }

    private func finish() {
        guard !ended else { return }
        ended = true
        done()
    }

    // MARK: Drawing

    private struct Row {
        let x: CGFloat
        let width: CGFloat
        /// Which of the five lifted dots sits in this row, if any.
        let lifted: Int?
    }

    /// Thirty rows of dot-text, the same every run; rows 6, 12, 18, 23 and 27 each give one dot.
    private static let rows: [Row] = {
        var seed: UInt64 = 0x5EED_C0DE
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 1000) / 1000
        }
        let lifted = [6: 0, 12: 1, 18: 2, 23: 3, 27: 4]
        return (0..<30).map { i in Row(x: next() > 0.7 ? 134 : 110, width: 60 + next() * 400, lifted: lifted[i]) }
    }()

    private static let rowHeight: CGFloat = 14
    private static let top: CGFloat = 70

    private var ink: Color { scheme == .dark ? Palette.TerminalIcon.dot : Palette.TerminalIcon.lightInk }

    private func draw(_ context: inout GraphicsContext, size: CGSize, t: Double) {
        // The card is 800 × 520; scale the drawing to whatever the layer gives it.
        let k = min(size.width / 800, size.height / 520)
        context.translateBy(x: (size.width - 800 * k) / 2, y: (size.height - 520 * k) / 2)
        context.scaleBy(x: k, y: k)

        let c = Self.iconCenter
        let side = Self.iconSide
        let iconRect = CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)

        // The coral glow under everything, blooming as the icon lands.
        let bloom = phase(t, 2.9, 3.8)
        if bloom > 0 || t < 0.5 {
            let r = t < 0.5 ? 60 : 90 + 120 * bloom
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(colors: [Theme.coral.opacity(t < 0.5 ? 0.35 : 0.28 * bloom), .clear]),
                                               center: c, startRadius: 0, endRadius: r))
        }

        // 0 – 0.5 s: one coral dot, blinking twice.
        if t < 0.5 {
            let on = (t.truncatingRemainder(dividingBy: 0.24) < 0.12) ? 1.0 : 0.25
            let d: CGFloat = 21
            context.fill(Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)),
                         with: .color(Theme.coral.opacity(on)))
            return
        }

        // 0.5 – 2.3 s: the boot scroll. It speeds up (ease-in), then brakes at 1.6 s.
        let scrollIn = phase(t, 0.5, 1.6)
        let brake = phase(t, 1.6, 2.0)
        let offset = 260 * (scrollIn * scrollIn) + 40 * easeOut(brake)
        let rowsFade = 1 - phase(t, 2.3, 2.7)
        let dim = 1 - 0.88 * phase(t, 1.6, 1.9)
        if rowsFade > 0 {
            for (i, row) in Self.rows.enumerated() {
                let y = Self.top + CGFloat(i) * Self.rowHeight - CGFloat(offset).truncatingRemainder(dividingBy: Self.rowHeight * 30)
                let wrapped = y < Self.top - Self.rowHeight ? y + Self.rowHeight * 30 : y
                guard wrapped < 470 else { continue }
                let brightness = (0.25 + 0.45 * scrollIn) * dim * rowsFade
                drawDotText(&context, x: row.x, y: wrapped, width: row.width, opacity: brightness)
            }
        }

        // 1.6 – 2.9 s: five dots glow, lift and fly to the chevron, 80 ms apart, with a little overshoot.
        let tileIn = phase(t, 3.6, 4.2)
        // In Light the loose dots are dark ink, and turn white as the black tile grows behind them.
        let whiten = scheme == .dark ? 1 : easeOut(tileIn)
        for (index, target) in TerminalIconMark.prompt.enumerated() {
            guard let rowIndex = Self.rows.firstIndex(where: { $0.lifted == index }) else { continue }
            let row = Self.rows[rowIndex]
            // On its row as the row moves now, so the dot lifts out of the text it was part of.
            let fromY = Self.top + CGFloat(rowIndex) * Self.rowHeight - CGFloat(offset).truncatingRemainder(dividingBy: Self.rowHeight * 30)
            let from = CGPoint(x: row.x + row.width * 0.6, y: fromY < Self.top - Self.rowHeight ? fromY + Self.rowHeight * 30 : fromY)
            let to = CGPoint(x: iconRect.minX + target.x * side, y: iconRect.minY + target.y * side)
            let lift = phase(t, 1.6, 1.9)
            guard lift > 0 else { continue }
            let fly = backOut(phase(t, 2.3 + Double(index) * 0.08, 2.75 + Double(index) * 0.08))
            let p = CGPoint(x: from.x + (to.x - from.x) * fly, y: from.y + (to.y - from.y) * fly)
            let d = 9 + (side * TerminalIconMark.dot - 9) * min(fly, 1)
            if fly < 1 {
                let glow = 22 * lift
                context.fill(Path(ellipseIn: CGRect(x: p.x - glow, y: p.y - glow, width: 2 * glow, height: 2 * glow)),
                             with: .radialGradient(Gradient(colors: [ink.opacity(0.25 * lift), .clear]),
                                                   center: p, startRadius: 0, endRadius: glow))
            }
            let dotPath = Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
            let strength = 0.4 + 0.6 * lift
            if whiten < 1 { context.fill(dotPath, with: .color(ink.opacity(strength * (1 - whiten)))) }
            if whiten > 0 { context.fill(dotPath, with: .color(Palette.TerminalIcon.dot.opacity(strength * whiten))) }
        }

        // 2.9 – 3.4 s: the cursor shoots in from the left and stops after the prompt; its afterimage fades in.
        let shoot = phase(t, 2.9, 3.3)
        if shoot > 0 {
            let d = side * TerminalIconMark.dot
            let to = CGPoint(x: iconRect.minX + TerminalIconMark.cursor.x * side, y: iconRect.minY + TerminalIconMark.cursor.y * side)
            let x = -40 + (to.x + 40) * CGFloat(easeOut(shoot))
            // The streak behind it while it moves.
            if shoot < 1 {
                let trail = CGRect(x: max(x - 120, 0), y: to.y - d / 2, width: min(120, x), height: d)
                context.fill(Path(roundedRect: trail, cornerRadius: d / 2),
                             with: .linearGradient(Gradient(colors: [Theme.coral.opacity(0), Theme.coral.opacity(0.5)]),
                                                   startPoint: CGPoint(x: trail.minX, y: to.y), endPoint: CGPoint(x: trail.maxX, y: to.y)))
            }
            context.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: to.y - d / 2, width: d, height: d)), with: .color(Theme.coral))
            let afterimage = phase(t, 3.25, 3.6)
            if afterimage > 0 {
                let dim = CGPoint(x: iconRect.minX + TerminalIconMark.cursorDim.x * side, y: to.y)
                context.fill(Path(ellipseIn: CGRect(x: dim.x - d / 2, y: dim.y - d / 2, width: d, height: d)),
                             with: .color(Theme.coral.opacity(0.45 * afterimage)))
            }
        }

        // 3.6 – 4.4 s: the black tile grows out from behind the dots and its rim catches the light; then a hold.
        if tileIn > 0 {
            let scale = 0.85 + 0.15 * easeOut(tileIn)
            let grown = CGRect(x: c.x - side * scale / 2, y: c.y - side * scale / 2, width: side * scale, height: side * scale)
            var under = context
            under.opacity = easeOut(tileIn)
            TerminalIconMark.draw(in: &under, rect: grown, tile: 1, dots: 0, cursor: 0, sweep: phase(t, 3.9, 4.35))
            // The dots and cursor again on top, so the tile reads as behind them.
            TerminalIconMark.draw(in: &context, rect: iconRect, tile: 0, dots: easeOut(tileIn), cursor: 1, sweep: nil)
        }
    }

    /// A row of dot-text: short rounded dashes with gaps, like a line of a terminal seen from far.
    private func drawDotText(_ context: inout GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, opacity: Double) {
        var cursor = x
        var seed = UInt64(width * 7 + x)
        while cursor < x + width {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let word = CGFloat(3 + (seed >> 40) % 9) * 4
            let w = min(word, x + width - cursor)
            context.fill(Path(roundedRect: CGRect(x: cursor, y: y - 1.5, width: w, height: 3), cornerRadius: 1.5),
                         with: .color(ink.opacity(opacity)))
            cursor += w + 6
        }
    }

    // MARK: Easing

    private func phase(_ t: Double, _ from: Double, _ to: Double) -> Double {
        min(max((t - from) / (to - from), 0), 1)
    }

    private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

    /// Ease out with a small overshoot (a spring of damping about 0.7).
    private func backOut(_ x: Double) -> Double {
        let s = 1.4
        let y = x - 1
        return 1 + (s + 1) * pow(y, 3) + s * pow(y, 2)
    }
}
