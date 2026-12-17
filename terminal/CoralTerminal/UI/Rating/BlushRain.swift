import SwiftUI

/// 4 or 5 stars (Figma RV3a): about 24 real 🥰 fall over the whole window for 1.6 s. Starts are staggered over the
/// first 0.5 s, each falls with gravity (ease-in), sways ±8 pt and turns ±25°, sized 20 to 44 pt, and fades over the
/// bottom third. One Canvas and one drawn symbol, so it stays cheap; it never takes a click or a key. Never shown
/// under Reduce Motion (the card's title gets one 🥰 instead).
struct BlushRain: View {
    /// When it started; the layer removes it after `duration`.
    let start: Date
    /// A different fall each time.
    let seed: UInt64

    static let duration: TimeInterval = 1.6
    static let count = 24

    #if DEBUG
    /// `-CoralTerminalSampleRain 0.8`: the rain held at that second, for a capture.
    static let heldAt: Double? = LaunchArgument.string("CoralTerminalSampleRain").flatMap(Double.init)
    #else
    static let heldAt: Double? = nil
    #endif

    private struct Drop {
        let x: Double
        let delay: Double
        let fall: Double
        let size: Double
        let sway: Double
        let swayPhase: Double
        let spin: Double
    }

    private var drops: [Drop] {
        var rng = SplitMix(seed: seed)
        return (0..<Self.count).map { _ in
            Drop(x: rng.unit(), delay: rng.unit() * 0.5, fall: 1.0 + rng.unit() * 0.1,
                 size: 20 + rng.unit() * 24, sway: (rng.unit() * 2 - 1) * 8, swayPhase: rng.unit() * .pi * 2,
                 spin: (rng.unit() * 2 - 1) * 25)
        }
    }

    var body: some View {
        Group {
            if let held = Self.heldAt {
                canvas(at: held)
            } else {
                TimelineView(.animation) { timeline in
                    canvas(at: timeline.date.timeIntervalSince(start))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(at elapsed: TimeInterval) -> some View {
        let drops = self.drops
        return Canvas { context, size in
            guard let face = context.resolveSymbol(id: 0) else { return }
            for drop in drops {
                let t = (elapsed - drop.delay) / drop.fall
                guard t > 0, t < 1 else { continue }
                // Gravity: slow at the top, fast at the bottom.
                let y = -drop.size + (size.height + drop.size * 2) * t * t
                let x = drop.x * size.width + drop.sway * sin(drop.swayPhase + t * .pi * 2)
                // Fades over the bottom third of the window.
                let fade = min(max((size.height - y) / (size.height / 3), 0), 1)
                var c = context
                c.opacity = fade
                c.translateBy(x: x, y: y)
                c.rotate(by: .degrees(drop.spin * t))
                c.scaleBy(x: drop.size / 44, y: drop.size / 44)
                c.draw(face, at: .zero)
            }
        } symbols: {
            Text("🥰").font(.system(size: 44)).tag(0)
        }
    }
}

/// A small seeded generator: the same seed, the same fall.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// The card at the window's top right under the bar (Figma placement A) and the rain over the window. The card slides
/// in 12 pt from the right on a short spring and fades in; it fades out in 160 ms. Reduce Motion: fades only.
struct RatingLayer: View {
    let ui: WorkspaceUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let ask = ui.ratingAsk {
                RatingCard(ask: ask)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ui.ratingFrame = $0 }
                    .padding(.top, TopBar.height + 8)
                    .padding(.trailing, 16)
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)),
                        removal: .opacity))
                    .id(ask.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .animation(ui.ratingAsk == nil ? .easeOut(duration: 0.16)
                   : reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.05),
                   value: ui.ratingAsk?.id)
        .onChange(of: ui.ratingAsk == nil) { _, gone in if gone { ui.ratingFrame = .zero } }
    }
}

/// The rain, over everything, while it falls.
struct RatingRainLayer: View {
    let ui: WorkspaceUI

    var body: some View {
        if let rain = ui.ratingRain {
            BlushRain(start: rain.start, seed: rain.seed)
                .ignoresSafeArea()
                .task(id: rain.start) {
                    guard BlushRain.heldAt == nil else { return }
                    try? await Task.sleep(for: .seconds(BlushRain.duration + 0.1))
                    if ui.ratingRain?.start == rain.start { ui.ratingRain = nil }
                }
        }
    }
}
