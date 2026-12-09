import CoreGraphics

/// Antigravity's own mark, shared by Coral Terminal, Coral for the notch and the iPhone app: an arch (an "A" with no
/// crossbar) in a 16×16 viewBox, filled with a wheel of hues that fades into blue toward its middle. Fitted to the
/// maker's colored icon (2026-12-08): the outline within about 1px at 540px (the feet's lowest point set flat by hand), the colors within about 9/255 a channel.
/// Each app draws it with its own view: a fill of `blue`, then the `hues` as a conic gradient around `center`,
/// masked by a radial fade that is clear at the centre and opaque at `radius` (smoothstep, `fade`).
public enum AntigravityLogo {
    public static let box: CGFloat = 16

    /// The arch's left half, top to inner apex, as cubic segments (control 1, control 2, end); the right half mirrors
    /// it about x = 8.
    private static let start = CGPoint(x: 8, y: 1.124)
    private static let left: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: 5.475, y: 1.124), CGPoint(x: 4.731, y: 4.297), CGPoint(x: 3.866, y: 7.295)),
        (CGPoint(x: 3.445, y: 8.755), CGPoint(x: 2.718, y: 11.946), CGPoint(x: 1.057, y: 13.607)),
        (CGPoint(x: 0.151, y: 14.512), CGPoint(x: 0.523, y: 14.913), CGPoint(x: 1.020, y: 14.913)),
        (CGPoint(x: 1.560, y: 14.913), CGPoint(x: 1.950, y: 14.640), CGPoint(x: 2.319, y: 14.329)),
        (CGPoint(x: 3.838, y: 13.145), CGPoint(x: 4.530, y: 11.548), CGPoint(x: 5.347, y: 10.265)),
        (CGPoint(x: 6.264, y: 8.823), CGPoint(x: 7.177, y: 8.541), CGPoint(x: 8, y: 8.541)),
    ]

    /// The whole arch, closed, in the 16 viewBox. Built once and never changed: a CGPath that nothing mutates is
    /// safe to share across threads.
    public nonisolated(unsafe) static let path: CGPath = {
        let p = CGMutablePath()
        p.move(to: start)
        for (c1, c2, end) in left { p.addCurve(to: end, control1: c1, control2: c2) }
        // Back up the right half: each left segment reversed and mirrored.
        func m(_ q: CGPoint) -> CGPoint { CGPoint(x: box - q.x, y: q.y) }
        var from = left.map(\.2)
        from.insert(start, at: 0)
        for i in stride(from: left.count - 1, through: 0, by: -1) {
            let (c1, c2, _) = left[i]
            p.addCurve(to: m(from[i]), control1: m(c2), control2: m(c1))
        }
        p.closeSubpath()
        return p
    }()

    /// The base under the wheel, 0xRRGGBB.
    public static let blue: UInt32 = 0x3A98FA
    /// The wheel's hues by angle in degrees: 0 points right and grows clockwise (y down), as SwiftUI's conic
    /// gradient does.
    public static let hues: [(degrees: Double, rgb: UInt32)] = [
        (0, 0x8A96E2), (22, 0x5FA0FC), (90, 0x3B9AFA), (160, 0x389CF0), (192, 0x4FB5BC), (222, 0x84C47E),
        (247, 0xE6B936), (270, 0xF5922E), (296, 0xF5584C), (325, 0xC47898), (360, 0x8A96E2),
    ]
    /// The wheel's centre, and where its hues reach full strength, in the 16 viewBox.
    public static let center = CGPoint(x: 8, y: 7.65)
    public static let radius: CGFloat = 6.7
    /// The fade's opacity by fraction of `radius`: a smoothstep from all blue to all wheel.
    public static let fade: [(location: Double, opacity: Double)] = [
        (0, 0), (0.3, 0.16), (0.5, 0.5), (0.7, 0.84), (1, 1),
    ]

    /// 0xRRGGBB as red, green and blue from 0 to 1.
    public static func components(_ rgb: UInt32) -> (red: Double, green: Double, blue: Double) {
        (Double((rgb >> 16) & 255) / 255, Double((rgb >> 8) & 255) / 255, Double(rgb & 255) / 255)
    }
}
