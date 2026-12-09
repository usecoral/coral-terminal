import CoreGraphics
import Foundation

// Ported from app/Coral/Companion/SVGPath.swift (the path parser only; the terminal has no use for SVGTransform).
/// SVG path data → `CGPath`, for the agent logos drawn from SVG path strings.
enum SVGPath {
    /// Parses SVG path data into a CGPath in the same coordinate space. Returns an empty path for "" or malformed input (never crashes).
    static func parse(_ d: String) -> CGPath {
        var parser = Parser(Array(d.utf8))
        return parser.run() ?? CGMutablePath()
    }

    private struct Parser {
        private var scanner: Scanner
        private let path = CGMutablePath()
        private var current = CGPoint.zero
        private var start = CGPoint.zero

        init(_ bytes: [UInt8]) { scanner = Scanner(bytes) }

        /// nil when the data is malformed.
        mutating func run() -> CGPath? {
            var command: UInt8?
            var sawMove = false
            while true {
                scanner.skipSeparators()
                if scanner.atEnd { break }
                if let letter = scanner.command() {
                    command = letter
                } else if command == nil || command == UInt8(ascii: "z") || command == UInt8(ascii: "Z") {
                    return nil  // numbers with no command to repeat
                }
                guard let c = command else { return nil }
                if !sawMove && c != UInt8(ascii: "M") && c != UInt8(ascii: "m") { return nil }
                sawMove = true
                guard apply(c) else { return nil }
                // Implicit repeats after a moveto are linetos.
                if c == UInt8(ascii: "M") { command = UInt8(ascii: "L") }
                if c == UInt8(ascii: "m") { command = UInt8(ascii: "l") }
            }
            return path.copy()
        }

        private mutating func apply(_ c: UInt8) -> Bool {
            let relative = c >= UInt8(ascii: "a")
            let base = relative ? current : .zero
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: base.x + x, y: base.y + y) }

            switch c | 0x20 {  // lowercase
            case UInt8(ascii: "m"):
                guard let x = scanner.number(), let y = scanner.number() else { return false }
                current = pt(x, y); start = current
                path.move(to: current)
            case UInt8(ascii: "l"):
                guard let x = scanner.number(), let y = scanner.number() else { return false }
                current = pt(x, y)
                path.addLine(to: current)
            case UInt8(ascii: "h"):
                guard let x = scanner.number() else { return false }
                current = CGPoint(x: (relative ? current.x : 0) + x, y: current.y)
                path.addLine(to: current)
            case UInt8(ascii: "v"):
                guard let y = scanner.number() else { return false }
                current = CGPoint(x: current.x, y: (relative ? current.y : 0) + y)
                path.addLine(to: current)
            case UInt8(ascii: "c"):
                guard let x1 = scanner.number(), let y1 = scanner.number(), let x2 = scanner.number(),
                      let y2 = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return false }
                let end = pt(x, y)
                path.addCurve(to: end, control1: pt(x1, y1), control2: pt(x2, y2))
                current = end
            case UInt8(ascii: "q"):
                guard let x1 = scanner.number(), let y1 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return false }
                let end = pt(x, y)
                path.addQuadCurve(to: end, control: pt(x1, y1))
                current = end
            case UInt8(ascii: "a"):
                guard let rx = scanner.number(), let ry = scanner.number(), let rot = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(),
                      let x = scanner.number(), let y = scanner.number() else { return false }
                let end = pt(x, y)
                Arc.add(to: path, from: current, to: end, rx: rx, ry: ry, rotation: rot, largeArc: large, sweep: sweep)
                current = end
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start
            default:
                return false
            }
            return true
        }
    }

    /// Byte-level tokenizer: commands, numbers (`.85`, `-1.7`, `1e-3`, `1.5.5`) and single-digit arc flags.
    private struct Scanner {
        let bytes: [UInt8]
        var i = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool { i >= bytes.count }

        mutating func skipSeparators() {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x2C || (0x09...0x0D).contains(bytes[i]) { i += 1 }
        }

        mutating func command() -> UInt8? {
            guard i < bytes.count else { return nil }
            let b = bytes[i]
            guard "MmLlHhVvCcQqAaZz".utf8.contains(b) else { return nil }
            i += 1
            return b
        }

        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < bytes.count, bytes[i] == UInt8(ascii: "0") || bytes[i] == UInt8(ascii: "1") else { return nil }
            defer { i += 1 }
            return bytes[i] == UInt8(ascii: "1")
        }

        mutating func number() -> Double? {
            skipSeparators()
            let begin = i
            func digits() -> Int {
                let s = i
                while i < bytes.count, (0x30...0x39).contains(bytes[i]) { i += 1 }
                return i - s
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
            var count = digits()
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                count += digits()
            }
            guard count > 0 else { i = begin; return nil }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                let mark = i
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                if digits() == 0 { i = mark }
            }
            guard let s = String(bytes: bytes[begin..<i], encoding: .ascii), let v = Double(s), v.isFinite else {
                i = begin
                return nil
            }
            return v
        }
    }

    /// Elliptical arcs per SVG 1.1 implementation notes F.6.5 and F.6.6, drawn as cubic Béziers.
    private enum Arc {
        static func add(to path: CGMutablePath, from p0: CGPoint, to p1: CGPoint,
                        rx rxIn: Double, ry ryIn: Double, rotation: Double, largeArc: Bool, sweep: Bool) {
            if p0 == p1 { return }
            var rx = abs(rxIn), ry = abs(ryIn)
            if rx == 0 || ry == 0 { path.addLine(to: p1); return }

            let phi = rotation * .pi / 180
            let cosPhi = cos(phi), sinPhi = sin(phi)
            // F.6.5.1
            let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
            let x1p = cosPhi * dx + sinPhi * dy
            let y1p = -sinPhi * dx + cosPhi * dy
            // F.6.6 radius correction
            let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
            if lambda > 1 { let s = lambda.squareRoot(); rx *= s; ry *= s }
            // F.6.5.2
            let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
            let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
            var coef = den == 0 ? 0 : (max(0, num) / den).squareRoot()
            if largeArc == sweep { coef = -coef }
            let cxp = coef * rx * y1p / ry
            let cyp = -coef * ry * x1p / rx
            // F.6.5.3
            let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
            let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
            // F.6.5.5–6
            func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
                atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            }
            let ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry
            let vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry
            let theta1 = angle(1, 0, ux, uy)
            var delta = angle(ux, uy, vx, vy)
            if !sweep && delta > 0 { delta -= 2 * .pi }
            if sweep && delta < 0 { delta += 2 * .pi }

            let segments = max(1, Int((abs(delta) / (.pi / 2) - 1e-9).rounded(.up)))
            let step = delta / Double(segments)
            let k = 4.0 / 3.0 * tan(step / 4)
            func point(_ t: Double) -> CGPoint {
                let x = rx * cos(t), y = ry * sin(t)
                return CGPoint(x: cx + cosPhi * x - sinPhi * y, y: cy + sinPhi * x + cosPhi * y)
            }
            func derivative(_ t: Double) -> CGPoint {
                let x = -rx * sin(t), y = ry * cos(t)
                return CGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
            }
            var t = theta1
            for i in 0..<segments {
                let t2 = t + step
                let a = point(t), b = i == segments - 1 ? p1 : point(t2)
                let da = derivative(t), db = derivative(t2)
                path.addCurve(to: b,
                              control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                              control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
                t = t2
            }
        }
    }
}
