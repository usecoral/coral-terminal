import Foundation

extension PartSVG {
    /// Numbers, flags and words in an attribute's value, one byte at a time.
    struct Scan {
        let b: [UInt8]
        var i = 0
        /// A number past `Limits.number` either way, or not finite, was met: the file is refused.
        var tooLarge = false

        init(_ text: String) { b = Array(text.utf8) }

        var atEnd: Bool { i >= b.count }
        var peek: UInt8? { i < b.count ? b[i] : nil }

        mutating func skipSpace() { while i < b.count, XML.isSpace(b[i]) { i += 1 } }

        /// Space and at most one comma.
        mutating func skipSeparator() {
            skipSpace()
            if i < b.count, b[i] == UInt8(ascii: ",") { i += 1; skipSpace() }
        }

        static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

        /// SVG's number: a sign, digits with a point, an exponent. Nil, and nothing read, when there is none.
        mutating func number() -> Double? {
            let start = i
            if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
            var digits = 0
            while i < b.count, Self.isDigit(b[i]) { i += 1; digits += 1 }
            if i < b.count, b[i] == UInt8(ascii: ".") {
                let point = i
                i += 1
                var after = 0
                while i < b.count, Self.isDigit(b[i]) { i += 1; after += 1 }
                if after == 0 && digits == 0 { i = point }
                digits += after
            }
            guard digits > 0 else { i = start; return nil }
            if i < b.count, b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") {
                let mark = i
                i += 1
                if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
                var exponent = 0
                while i < b.count, Self.isDigit(b[i]) { i += 1; exponent += 1 }
                if exponent == 0 { i = mark }
            }
            guard let value = Double(String(decoding: b[start..<i], as: UTF8.self)), value.isFinite,
                  abs(value) <= Limits.number else {
                tooLarge = true
                return nil
            }
            return value
        }

        /// An arc's flag: one `0` or `1`, which may run straight into the next number.
        mutating func flag() -> Bool? {
            skipSeparator()
            guard let c = peek, c == UInt8(ascii: "0") || c == UInt8(ascii: "1") else { return nil }
            i += 1
            return c == UInt8(ascii: "1")
        }

        /// Letters, for a transform's name.
        mutating func word() -> String {
            let start = i
            while i < b.count, (b[i] | 0x20) >= 0x61, (b[i] | 0x20) <= 0x7A { i += 1 }
            return String(decoding: b[start..<i], as: UTF8.self)
        }

        var rest: String { String(decoding: b[i...], as: UTF8.self) }
    }

    static let tooLarge = Refusal("it has a number larger than \(Int(Limits.number)) either way")

    // MARK: Lengths and numbers

    /// A length in points: a plain number, `px`, `pt`, `pc`, `in`, `cm`, `mm`, `em` (16) or `ex` (8), or a percentage of
    /// `reference`. Nil for anything else, as if it were left out.
    static func length(_ text: String?, reference: Double) throws(Refusal) -> Double? {
        guard let text else { return nil }
        var scan = Scan(text)
        scan.skipSpace()
        guard let value = scan.number() else {
            if scan.tooLarge { throw tooLarge }
            return nil
        }
        let unit = scan.rest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let points: Double
        switch unit {
        case "", "px": points = value
        case "pt": points = value * 4 / 3
        case "pc": points = value * 16
        case "in": points = value * 96
        case "cm": points = value * 96 / 2.54
        case "mm": points = value * 96 / 25.4
        case "em": points = value * 16
        case "ex": points = value * 8
        case "%": points = value / 100 * reference
        default: return nil
        }
        guard points.isFinite, abs(points) <= Limits.number else { throw tooLarge }
        return points
    }

    /// A number or a percentage, as a fraction.
    static func fraction(_ text: String?) throws(Refusal) -> Double? {
        guard let text else { return nil }
        var scan = Scan(text)
        scan.skipSpace()
        guard let value = scan.number() else {
            if scan.tooLarge { throw tooLarge }
            return nil
        }
        scan.skipSpace()
        if scan.peek == UInt8(ascii: "%") { return value / 100 }
        return value
    }

    static func opacity(_ text: String?) throws(Refusal) -> Double? {
        try fraction(text).map { min(max($0, 0), 1) }
    }

    static func numbers(_ text: String?) throws(Refusal) -> [Double] {
        guard let text else { return [] }
        var scan = Scan(text)
        var out: [Double] = []
        scan.skipSpace()
        while let value = scan.number() {
            out.append(value)
            guard out.count <= Limits.commands else { throw Refusal("it has more than \(Limits.commands) points in one list") }
            scan.skipSeparator()
        }
        if scan.tooLarge { throw tooLarge }
        return out
    }

    // MARK: Transforms

    /// A `transform` list, the first one written applied last. An unreadable list is no transform, as in a browser.
    static func transform(_ text: String?) throws(Refusal) -> Affine {
        guard let text else { return .identity }
        var scan = Scan(text)
        var result = Affine.identity
        var count = 0
        while true {
            scan.skipSeparator()
            if scan.atEnd { break }
            let name = scan.word()
            scan.skipSpace()
            guard !name.isEmpty, scan.peek == UInt8(ascii: "(") else { return .identity }
            scan.i += 1
            var args: [Double] = []
            scan.skipSpace()
            while let value = scan.number() {
                args.append(value)
                guard args.count <= 6 else { return .identity }
                scan.skipSeparator()
            }
            if scan.tooLarge { throw tooLarge }
            scan.skipSpace()
            guard scan.peek == UInt8(ascii: ")") else { return .identity }
            scan.i += 1
            count += 1
            guard count <= Limits.transforms else { throw Refusal("a transform has more than \(Limits.transforms) steps") }
            guard let step = step(name, args) else { return .identity }
            result = step.concatenating(result)
        }
        return result
    }

    static func step(_ name: String, _ v: [Double]) -> Affine? {
        func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
        switch (name, v.count) {
        case ("matrix", 6): return Affine(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
        case ("translate", 1): return Affine(a: 1, b: 0, c: 0, d: 1, tx: v[0], ty: 0)
        case ("translate", 2): return Affine(a: 1, b: 0, c: 0, d: 1, tx: v[0], ty: v[1])
        case ("scale", 1): return Affine(a: v[0], b: 0, c: 0, d: v[0], tx: 0, ty: 0)
        case ("scale", 2): return Affine(a: v[0], b: 0, c: 0, d: v[1], tx: 0, ty: 0)
        case ("rotate", 1), ("rotate", 3):
            let angle = radians(v[0])
            let rotation = Affine(a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle), tx: 0, ty: 0)
            guard v.count == 3 else { return rotation }
            return Affine(a: 1, b: 0, c: 0, d: 1, tx: -v[1], ty: -v[2]).concatenating(rotation)
                .concatenating(Affine(a: 1, b: 0, c: 0, d: 1, tx: v[1], ty: v[2]))
        case ("skewX", 1): return Affine(a: 1, b: 0, c: tan(radians(v[0])), d: 1, tx: 0, ty: 0)
        case ("skewY", 1): return Affine(a: 1, b: tan(radians(v[0])), c: 0, d: 1, tx: 0, ty: 0)
        default: return nil
        }
    }

    // MARK: Colors

    /// What a `fill` or `stroke` says.
    indirect enum PaintSpec: Equatable {
        case none
        case color(RGBA)
        case current
        case reference(String, fallback: PaintSpec?)
    }

    static func paint(_ text: String) throws(Refusal) -> PaintSpec {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("url(") {
            guard let close = value.firstIndex(of: ")") else { throw Refusal("it has an unclosed url(") }
            var id = value[value.index(value.startIndex, offsetBy: 4)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
            id = id.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard id.hasPrefix("#") else { throw Refusal("it points outside its file (url(\(id.prefix(40))))") }
            let after = value[value.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines)
            // The fallback is a color, never another reference: no chain to follow.
            guard !after.isEmpty else { return .reference(String(id.dropFirst()), fallback: nil) }
            let fallback: PaintSpec
            switch after.lowercased() {
            case "none": fallback = .none
            case "currentcolor": fallback = .current
            default: fallback = .color(try color(after))
            }
            return .reference(String(id.dropFirst()), fallback: fallback)
        }
        switch value.lowercased() {
        case "none": return .none
        case "currentcolor": return .current
        default: return .color(try color(value))
        }
    }

    /// `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb(…)`, `rgba(…)`, `transparent` or a common color name.
    static func color(_ text: String) throws(Refusal) -> RGBA {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unknown = Refusal("it has a color Coral doesn't read (\(value.prefix(40))); use #RRGGBB or currentColor")
        if value.hasPrefix("#") {
            let hex = Array(value.dropFirst())
            guard [3, 4, 6, 8].contains(hex.count), let number = UInt64(String(hex), radix: 16) else { throw unknown }
            func short(_ shift: Int) -> Double { Double((number >> shift) & 0xF) * 17 / 255 }
            func long(_ shift: Int) -> Double { Double((number >> shift) & 0xFF) / 255 }
            switch hex.count {
            case 3: return RGBA(short(8), short(4), short(0))
            case 4: return RGBA(short(12), short(8), short(4), short(0))
            case 6: return RGBA(long(16), long(8), long(0))
            default: return RGBA(long(24), long(16), long(8), long(0))
            }
        }
        let hsl = value.hasPrefix("hsl(") || value.hasPrefix("hsla(")
        if value.hasPrefix("rgb(") || value.hasPrefix("rgba(") || hsl {
            guard let open = value.firstIndex(of: "("), value.hasSuffix(")") else { throw unknown }
            var scan = Scan(String(value[value.index(after: open)..<value.index(before: value.endIndex)]))
            var parts: [Double] = []
            scan.skipSpace()
            while parts.count < 4, let number = scan.number() {
                scan.skipSpace()
                let percent = scan.peek == UInt8(ascii: "%")
                if percent {
                    scan.i += 1
                } else if hsl, parts.isEmpty, scan.word() == "deg" {
                    scan.skipSpace()
                }
                // rgb's first three run to 255, hsl's hue to 360, an alpha to 1.
                let scale = parts.count == 3 ? 1 : hsl ? (parts.isEmpty ? 360 : 100) : 255
                parts.append(percent ? number / 100 : number / Double(scale))
                scan.skipSpace()
                if scan.peek == UInt8(ascii: ",") || scan.peek == UInt8(ascii: "/") { scan.i += 1 }
                scan.skipSpace()
            }
            if scan.tooLarge { throw tooLarge }
            guard scan.atEnd, parts.count == 3 || parts.count == 4 else { throw unknown }
            let alpha = parts.count == 4 ? min(max(parts[3], 0), 1) : 1
            guard hsl else {
                let c = parts.map { min(max($0, 0), 1) }
                return RGBA(c[0], c[1], c[2], alpha)
            }
            let hue = (parts[0].truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
            let saturation = min(max(parts[1], 0), 1), lightness = min(max(parts[2], 0), 1)
            let chroma = (1 - abs(2 * lightness - 1)) * saturation
            let second = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = lightness - chroma / 2
            let (r, g, b): (Double, Double, Double)
            switch Int(hue) {
            case 0: (r, g, b) = (chroma, second, 0)
            case 1: (r, g, b) = (second, chroma, 0)
            case 2: (r, g, b) = (0, chroma, second)
            case 3: (r, g, b) = (0, second, chroma)
            case 4: (r, g, b) = (second, 0, chroma)
            default: (r, g, b) = (chroma, 0, second)
            }
            return RGBA(r + m, g + m, b + m, alpha)
        }
        if value == "transparent" { return RGBA(0, 0, 0, 0) }
        guard let hex = names[value] else { throw unknown }
        return RGBA(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    static let names: [String: UInt32] = [
        "black": 0x000000, "white": 0xFFFFFF, "silver": 0xC0C0C0, "gray": 0x808080, "grey": 0x808080, "maroon": 0x800000,
        "red": 0xFF0000, "purple": 0x800080, "fuchsia": 0xFF00FF, "magenta": 0xFF00FF, "green": 0x008000, "lime": 0x00FF00,
        "olive": 0x808000, "yellow": 0xFFFF00, "navy": 0x000080, "blue": 0x0000FF, "teal": 0x008080, "aqua": 0x00FFFF,
        "cyan": 0x00FFFF, "orange": 0xFFA500, "pink": 0xFFC0CB, "gold": 0xFFD700, "brown": 0xA52A2A, "darkgray": 0xA9A9A9,
        "darkgrey": 0xA9A9A9, "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "dimgray": 0x696969, "dimgrey": 0x696969,
        "whitesmoke": 0xF5F5F5, "gainsboro": 0xDCDCDC, "indigo": 0x4B0082, "violet": 0xEE82EE, "coral": 0xFF7F50,
        "tomato": 0xFF6347, "crimson": 0xDC143C, "salmon": 0xFA8072, "orangered": 0xFF4500, "darkorange": 0xFF8C00,
        "skyblue": 0x87CEEB, "steelblue": 0x4682B4, "royalblue": 0x4169E1, "dodgerblue": 0x1E90FF, "deepskyblue": 0x00BFFF,
        "slategray": 0x708090, "slategrey": 0x708090, "darkslategray": 0x2F4F4F, "limegreen": 0x32CD32,
        "forestgreen": 0x228B22, "seagreen": 0x2E8B57, "darkgreen": 0x006400, "chartreuse": 0x7FFF00, "turquoise": 0x40E0D0,
        "hotpink": 0xFF69B4, "deeppink": 0xFF1493, "khaki": 0xF0E68C, "beige": 0xF5F5DC, "ivory": 0xFFFFF0, "tan": 0xD2B48C,
        "chocolate": 0xD2691E, "sienna": 0xA0522D, "goldenrod": 0xDAA520, "firebrick": 0xB22222, "darkred": 0x8B0000,
        "midnightblue": 0x191970, "lavender": 0xE6E6FA, "plum": 0xDDA0DD, "orchid": 0xDA70D6, "mediumpurple": 0x9370DB,
        "rebeccapurple": 0x663399, "darkblue": 0x00008B, "lightblue": 0xADD8E6, "lightgreen": 0x90EE90,
    ]

    // MARK: Path data

    /// SVG path data, every command made absolute: M L H V C S Q T A Z, either case. What follows the first mistake is
    /// left out, as a browser does. `commands` is the file's count so far.
    static func path(_ d: String, commands: inout Int) throws(Refusal) -> [Segment] {
        var scan = Scan(d)
        var out: [Segment] = []
        var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0
        // The last control point, for S and T.
        var lastCubic: (Double, Double)?
        var lastQuad: (Double, Double)?
        var command: UInt8?
        func count() throws(Refusal) {
            commands += 1
            guard commands <= Limits.commands else { throw Refusal("it has more than \(Limits.commands) path commands") }
        }
        loop: while true {
            scan.skipSeparator()
            guard let c = scan.peek else { break }
            if (c | 0x20) >= 0x61, (c | 0x20) <= 0x7A {
                command = c
                scan.i += 1
                scan.skipSpace()
            } else if command == nil || command == UInt8(ascii: "z") || command == UInt8(ascii: "Z") {
                break
            }
            guard let letter = command else { break }
            if out.isEmpty, letter != UInt8(ascii: "M"), letter != UInt8(ascii: "m") { break }
            let relative = letter >= 0x61
            let dx = relative ? x : 0, dy = relative ? y : 0
            func n() -> Double? { scan.skipSeparator(); return scan.number() }
            var cubicNext: (Double, Double)?
            var quadNext: (Double, Double)?
            switch letter | 0x20 {
            case UInt8(ascii: "m"):
                guard let px = n(), let py = n() else { break loop }
                x = px + dx; y = py + dy; startX = x; startY = y
                out.append(.move(x, y))
                // Pairs after a move are lines.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let px = n(), let py = n() else { break loop }
                x = px + dx; y = py + dy
                out.append(.line(x, y))
            case UInt8(ascii: "h"):
                guard let px = n() else { break loop }
                x = px + dx
                out.append(.line(x, y))
            case UInt8(ascii: "v"):
                guard let py = n() else { break loop }
                y = py + dy
                out.append(.line(x, y))
            case UInt8(ascii: "c"):
                guard let x1 = n(), let y1 = n(), let x2 = n(), let y2 = n(), let px = n(), let py = n() else { break loop }
                out.append(.cubic(x1 + dx, y1 + dy, x2 + dx, y2 + dy, px + dx, py + dy))
                cubicNext = (x2 + dx, y2 + dy)
                x = px + dx; y = py + dy
            case UInt8(ascii: "s"):
                guard let x2 = n(), let y2 = n(), let px = n(), let py = n() else { break loop }
                let x1 = lastCubic.map { 2 * x - $0.0 } ?? x, y1 = lastCubic.map { 2 * y - $0.1 } ?? y
                out.append(.cubic(x1, y1, x2 + dx, y2 + dy, px + dx, py + dy))
                cubicNext = (x2 + dx, y2 + dy)
                x = px + dx; y = py + dy
            case UInt8(ascii: "q"):
                guard let qx = n(), let qy = n(), let px = n(), let py = n() else { break loop }
                out.append(quadratic(x, y, qx + dx, qy + dy, px + dx, py + dy))
                quadNext = (qx + dx, qy + dy)
                x = px + dx; y = py + dy
            case UInt8(ascii: "t"):
                guard let px = n(), let py = n() else { break loop }
                let qx = lastQuad.map { 2 * x - $0.0 } ?? x, qy = lastQuad.map { 2 * y - $0.1 } ?? y
                out.append(quadratic(x, y, qx, qy, px + dx, py + dy))
                quadNext = (qx, qy)
                x = px + dx; y = py + dy
            case UInt8(ascii: "a"):
                guard let rx = n(), let ry = n(), let angle = n(), let large = scan.flag(), let sweep = scan.flag(),
                      let px = n(), let py = n() else { break loop }
                out.append(contentsOf: arc(x, y, rx, ry, angle, large, sweep, px + dx, py + dy))
                x = px + dx; y = py + dy
            case UInt8(ascii: "z"):
                out.append(.close)
                x = startX; y = startY
            default:
                break loop
            }
            lastCubic = cubicNext
            lastQuad = quadNext
            try count()
        }
        if scan.tooLarge { throw tooLarge }
        return out
    }

    static func quadratic(_ x0: Double, _ y0: Double, _ qx: Double, _ qy: Double, _ x: Double, _ y: Double) -> Segment {
        .cubic(x0 + 2 / 3 * (qx - x0), y0 + 2 / 3 * (qy - y0), x + 2 / 3 * (qx - x), y + 2 / 3 * (qy - y), x, y)
    }

    /// An elliptical arc from (x1, y1) to (x2, y2) as at most four cubics (SVG 1.1 appendix F.6).
    static func arc(_ x1: Double, _ y1: Double, _ rxIn: Double, _ ryIn: Double, _ degrees: Double, _ large: Bool, _ sweep: Bool,
                    _ x2: Double, _ y2: Double) -> [Segment] {
        if x1 == x2 && y1 == y2 { return [] }
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0 else { return [.line(x2, y2)] }
        let phi = degrees * .pi / 180, cosPhi = cos(phi), sinPhi = sin(phi)
        let hx = (x1 - x2) / 2, hy = (y1 - y2) / 2
        let x1p = cosPhi * hx + sinPhi * hy, y1p = -sinPhi * hx + cosPhi * hy
        let lambda = x1p * x1p / (rx * rx) + y1p * y1p / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let numerator = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coefficient = denominator > 0 ? max(0, numerator / denominator).squareRoot() : 0
        if large == sweep { coefficient = -coefficient }
        let cxp = coefficient * rx * y1p / ry, cyp = -coefficient * ry * x1p / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) / 2, cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double { atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
        let theta = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        guard delta.isFinite, cx.isFinite, cy.isFinite else { return [.line(x2, y2)] }
        let pieces = max(1, min(4, Int((abs(delta) / (.pi / 2)).rounded(.up))))
        let step = delta / Double(pieces), t = 4 / 3 * tan(step / 4)
        func point(_ a: Double) -> (Double, Double) {
            (cx + rx * cos(a) * cosPhi - ry * sin(a) * sinPhi, cy + rx * cos(a) * sinPhi + ry * sin(a) * cosPhi)
        }
        func tangent(_ a: Double) -> (Double, Double) {
            (-rx * sin(a) * cosPhi - ry * cos(a) * sinPhi, -rx * sin(a) * sinPhi + ry * cos(a) * cosPhi)
        }
        var out: [Segment] = []
        for k in 0..<pieces {
            let a1 = theta + Double(k) * step, a2 = a1 + step
            let p1 = point(a1), p2 = k == pieces - 1 ? (x2, y2) : point(a2), d1 = tangent(a1), d2 = tangent(a2)
            out.append(.cubic(p1.0 + t * d1.0, p1.1 + t * d1.1, p2.0 - t * d2.0, p2.1 - t * d2.1, p2.0, p2.1))
        }
        return out
    }

    /// A length along segments, by their control points: a bound on the true length, for capping dashes.
    static func roughLength(_ segments: [Segment]) -> Double {
        var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0, total = 0.0
        func hop(_ nx: Double, _ ny: Double) { total += hypot(nx - x, ny - y); x = nx; y = ny }
        for segment in segments {
            switch segment {
            case let .move(mx, my): x = mx; y = my; startX = mx; startY = my
            case let .line(lx, ly): hop(lx, ly)
            case let .cubic(x1, y1, x2, y2, ex, ey): hop(x1, y1); hop(x2, y2); hop(ex, ey)
            case .close: hop(startX, startY)
            }
        }
        return total
    }
}
