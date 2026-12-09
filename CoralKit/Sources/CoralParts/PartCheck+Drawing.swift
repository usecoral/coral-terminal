import CoralKit
import Foundation

/// The drawing-test rules (P3.10, from a test of agents drawing mods freely): what free drawing got wrong in the
/// gallery prompts and the check didn't see. Each reads the tree as the renderer draws it:
///
/// - a `loop` stands at `to` under Reduce Motion and in Low Power Mode, so a loop on `opacity` that rests low leaves
///   the words inside it that faint (Arcade r2: "INSERT COIN" at 0.15);
/// - every node clips to its own box, so a loop that moves `x` or `y` further than its own padding cuts what is
///   inside it, and stands cut when it doesn't run (Reef r1: the working fish);
/// - words in a token over a `#…` fill, or over a status color's fill, can't be read in one of the appearances: the
///   token changes with Light and Dark, the fill doesn't, or both are the same ink (Reef r1 and r2: names on the
///   sand; Wall r2: words on a full amber card).
///
/// A help, not a guard: where a node sits is a layout's to say, so a fill is taken as under the words when it is
/// drawn before them in a `layer`, or behind them as a parent's or their own `fill`.
extension PartCheck {
    /// A loop's rest under this hides words.
    static let faintestRest = 0.5
    /// A fill fainter than this is not taken as what words sit on.
    static let groundOpacity = 0.35
    /// A shape smaller than this on either side is a mark, not a ground.
    static let groundSide = 24.0
    /// WCAG AA: words, and large words (a title, or 18 points and up).
    static let contrastWords = 4.5, contrastLarge = 3.0
    /// The tokens that are ink: drawn as a fill under words, the words can't be read in one appearance or both.
    static let inkTokens: Set<String> = ["text", "textStrong", "textMuted", "textFaint", "accent", "needsYou", "working", "done",
                                         "error", "production"]

    func drawingFindings(_ root: PartNode, file: String, level: ManifestIssue.Level) -> [PartFinding] {
        var found: [PartFinding] = []
        var said: Set<String> = []
        func add(_ rule: PartFinding.Rule, _ level: ManifestIssue.Level, _ message: String) {
            guard said.insert(message).inserted else { return }
            found.append(PartFinding(rule, level, file: file, message))
        }

        /// - `rest`: the opacity the loops above leave at rest.
        /// - `ground`: the colors under this node, nearest first.
        func visit(_ node: PartNode, rest: Double, ground: [String]) {
            var rest = rest
            if node.type == PartPrimitive.loop.rawValue {
                let property = node["property"]?.string ?? ""
                if property == "opacity" {
                    let to = Self.clamped(node["to"], 0...1) ?? 1
                    let before = rest
                    rest *= to
                    if before >= Self.faintestRest, rest < Self.faintestRest, let words = Self.firstWords(in: node) {
                        add(.a11y, level, "a loop on opacity rests at \(Self.short(rest)) under Reduce Motion and in Low Power Mode, so \"\(PartFinding.plain(words, limit: 40))\" stays that faint: let it rest at \(Self.short(Self.faintestRest)) or more (to), or swing a shape behind the words")
                    }
                } else if property == "x" || property == "y" {
                    // Each way on its own side: a move toward +x needs room on the trailing side (SwiftUI turns the
                    // offset and the sides around together in a right-to-left window), toward +y at the bottom.
                    let ends = [Self.clamped(node["from"], -2_000...2_000) ?? 0, Self.clamped(node["to"], -2_000...2_000) ?? 0]
                    let (back, ahead) = property == "x" ? ("leading", "trailing") : ("top", "bottom")
                    for (side, reach) in [(ahead, max(ends.max() ?? 0, 0)), (back, max(-(ends.min() ?? 0), 0))]
                    where reach > Self.padding(node, side: side, axis: property) + 0.5 {
                        add(.tree, level, "a loop on \(property) moves what's inside up to \(Self.short(reach)) points past its \(side) edge, and every node clips to its box: it is drawn cut, and stays cut where it rests. Give the loop padding of \(Self.short(reach)) on that side (\(side)), or move it less")
                    }
                } else if property == "scale", max(Self.clamped(node["from"], 0.1...4) ?? 0.9, Self.clamped(node["to"], 0.1...4) ?? 1) > 1.001,
                          min(Self.padding(node, axis: "x"), Self.padding(node, axis: "y")) == 0 {
                    add(.tree, level, "a loop on scale grows what's inside past its own edge, and every node clips to its box: give the loop padding on every side, or keep scale at 1 or under")
                }
            }

            var ground = ground
            if let fill = Self.paint(ofBox: node) { ground = [fill] }
            if let color = Self.wordsColor(node) { groundFindings(words: color, node: node, ground: ground) }

            var under = ground
            for child in node.children {
                visit(child, rest: rest, ground: under)
                if node.type == PartPrimitive.layer.rawValue, let paint = Self.paint(of: child, opacity: 1) { under = paint }
            }
        }

        func groundFindings(words color: String, node: PartNode, ground: [String]) {
            let large = Self.isLarge(node)
            let words = node.isBlock ? "\(node.type)'s words" : "words in \(color)"
            for fill in ground {
                let fillRaw = Self.rgb(fill), wordsRaw = Self.rgb(color)
                if let fillRaw {
                    if let wordsRaw {
                        let ratio = Self.contrast(fillRaw, Self.blend(color, wordsRaw, over: fillRaw))
                        let least = large ? Self.contrastLarge : Self.contrastWords
                        if ratio < least {
                            add(.a11y, level, "words in \(color) over \(fill) have a contrast of \(Self.short(ratio)) to 1, under \(Self.short(least)): put the words on a surface or canvas plate over the picture")
                        }
                    } else {
                        add(.a11y, level, "\(words) over \(fill): the token follows Light and Dark and the fill doesn't, so in one of them they can't be read. Put the words on a surface or canvas plate over the picture")
                    }
                } else if Self.inkTokens.contains(fill) {
                    add(.a11y, level, "\(words) over a \(fill) fill can't be read in every appearance: put them on surface or canvas, and keep \(fill) for an edge, a dot or a faint wash")
                }
            }
        }

        visit(root, rest: 1, ground: [])
        // Figma B3.2: one lead headline per screen.
        let leads = Self.count(in: root) { $0.type == "coral/headline" && $0["lead"] == .bool(true) }
        if leads > 1 { add(.tree, .warning, "\(leads) headlines are lead: keep one, the rest plain") }
        return found
    }

    // MARK: Reading a node

    /// Blocks that draw their words on a ground of their own (a card, a wash, a code box): what is under them is not.
    static let ownGround: Set<String> = ["coral/status-card", "coral/banner", "coral/code", "coral/code-file", "coral/code-row"]

    static func count(in node: PartNode, where matches: (PartNode) -> Bool) -> Int {
        node.children.reduce(matches(node) ? 1 : 0) { $0 + count(in: $1, where: matches) }
    }

    /// The color a node's words are drawn in, when it holds words: a text's `color` (`text` when it says none), and a
    /// block's tokens, taken as `text`.
    static func wordsColor(_ node: PartNode) -> String? {
        if node.type == PartPrimitive.text.rawValue {
            guard !words(node["text"]).isEmpty || node["frames"] != nil else { return nil }
            return node["color"]?.string ?? "text"
        }
        if node.isBlock, node.type != PartTree.cutType, !CoralBlocks.pressable.contains(node.type), !ownGround.contains(node.type) { return "text" }
        return nil
    }

    /// The first words a node or anything inside it shows: a text's, or a block's title, label, name or line.
    static func firstWords(in node: PartNode) -> String? {
        if node.type == PartPrimitive.text.rawValue {
            let said = node["text"]?.string ?? node["frames"]?.array?.first?.string ?? ""
            if !said.trimmingCharacters(in: .whitespaces).isEmpty { return said }
        } else if node.isBlock, node.type != PartTree.cutType {
            for key in ["title", "label", "name", "line", "text", "value"] {
                if let said = node[key]?.string, !said.isEmpty { return said }
                if case .number(let n)? = node[key], n.isFinite { return String(format: "%g", n) }
            }
        } else if PartCheck.controls.contains(where: { $0.rawValue == node.type }), let label = node["label"]?.string, !label.isEmpty {
            return label
        }
        for child in node.children {
            if let said = firstWords(in: child) { return said }
        }
        return nil
    }

    /// What a node paints behind its own content (`fill`), when it is solid enough to be what words sit on.
    static func paint(ofBox node: PartNode) -> String? {
        // A herdr box (P8.9) says its paint inside `style`.
        if node.type == PartPrimitive.box.rawValue, case .object(let style)? = node["style"], let bg = style["bg"]?.string {
            return solid(bg) && (clamped(style["opacity"], 0...1) ?? 1) >= groundOpacity ? bg : nil
        }
        guard node.type != PartPrimitive.shape.rawValue, node.type != PartPrimitive.gradient.rawValue,
              let fill = node["fill"]?.string, solid(fill), (clamped(node["opacity"], 0...1) ?? 1) >= groundOpacity else { return nil }
        return fill
    }

    /// What a child of a layer leaves painted for the children after it: the last large fill drawn inside it (a
    /// shape's, a gradient's colors, a box's), at the opacity its parents and their loops' rests leave.
    static func paint(of node: PartNode, opacity: Double) -> [String]? {
        var opacity = opacity * (clamped(node["opacity"], 0...1) ?? 1)
        if node.type == PartPrimitive.loop.rawValue, node["property"]?.string == "opacity" { opacity *= clamped(node["to"], 0...1) ?? 1 }
        guard opacity >= groundOpacity else { return nil }
        for child in node.children.reversed() {
            if let paint = paint(of: child, opacity: opacity) { return paint }
        }
        let big = [node["width"], node["height"]].allSatisfy { value in
            guard case .number(let side)? = value else { return true }
            return side >= groundSide
        }
        switch node.type {
        case PartPrimitive.shape.rawValue:
            guard big, let fill = node["fill"]?.string, solid(fill) else { return nil }
            return [fill]
        case PartPrimitive.gradient.rawValue:
            let colors = (node["colors"]?.array ?? []).compactMap(\.string).filter(solid)
            return big && !colors.isEmpty ? colors : nil
        default:
            return big ? paint(ofBox: node).map { [$0] } : nil
        }
    }

    /// A color a fill can be read as: a token, or `#RRGGBB` (`#RRGGBBAA` at half its alpha or more).
    static func solid(_ color: String) -> Bool {
        if PartGuide.colorTokens.contains(color) { return color != "overlay" && color != "hairline" }
        guard color.hasPrefix("#"), color.count == 7 || color.count == 9, rgb(color) != nil else { return false }
        return color.count == 7 || (UInt8(color.suffix(2), radix: 16) ?? 0) >= 0x80
    }

    static func isLarge(_ node: PartNode) -> Bool {
        if node["style"]?.string == "title" { return true }
        if case .number(let size)? = node["size"] { return size >= 18 }
        return false
    }

    /// The room `padding` leaves on the narrower side of an axis, as the renderer reads it.
    static func padding(_ node: PartNode, axis: String) -> Double {
        axis == "x" ? min(padding(node, side: "leading", axis: axis), padding(node, side: "trailing", axis: axis))
            : min(padding(node, side: "top", axis: axis), padding(node, side: "bottom", axis: axis))
    }

    /// The room `padding` leaves on one side (`leading`, `trailing`, `top`, `bottom`), as the renderer reads it: the
    /// side's own number, else its axis's (`x`, `y`), else one number for all.
    static func padding(_ node: PartNode, side: String, axis: String) -> Double {
        if case .number(let all)? = node["padding"], all.isFinite { return min(max(all, 0), 200) }
        guard case .object(let sides)? = node["padding"] else { return 0 }
        for key in [side, axis] {
            if case .number(let n)? = sides[key], n.isFinite { return min(max(n, 0), 200) }
        }
        return 0
    }

    static func clamped(_ value: JSONValue?, _ range: ClosedRange<Double>) -> Double? {
        guard case .number(let n)? = value, n.isFinite else { return nil }
        return min(max(n, range.lowerBound), range.upperBound)
    }

    /// A number of the check's own (a rest, a reach, a ratio, all clamped), at most two decimals. Never a mod's raw
    /// number: `%g` keeps any finite value from trapping.
    static func short(_ n: Double) -> String {
        guard n.isFinite, abs(n) < 1e9 else { return String(format: "%g", n) }
        let rounded = (n * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    // MARK: Contrast

    /// `#RRGGBB` (or the color part of `#RRGGBBAA`) as 0...1 channels.
    static func rgb(_ color: String) -> (Double, Double, Double)? {
        guard color.hasPrefix("#"), color.count == 7 || color.count == 9 else { return nil }
        let hex = Array(color.dropFirst().prefix(6))
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        func channel(_ i: Int) -> Double { Double(UInt8(String(hex[i..<i + 2]), radix: 16) ?? 0) / 255 }
        return (channel(0), channel(2), channel(4))
    }

    /// Words in `#RRGGBBAA` as they show over the fill.
    static func blend(_ color: String, _ rgb: (Double, Double, Double), over fill: (Double, Double, Double)) -> (Double, Double, Double) {
        guard color.count == 9, let alpha = UInt8(color.suffix(2), radix: 16) else { return rgb }
        let a = Double(alpha) / 255
        return (rgb.0 * a + fill.0 * (1 - a), rgb.1 * a + fill.1 * (1 - a), rgb.2 * a + fill.2 * (1 - a))
    }

    /// WCAG 2 contrast ratio, 1 to 21.
    static func contrast(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func luminance(_ c: (Double, Double, Double)) -> Double { 0.2126 * linear(c.0) + 0.7152 * linear(c.1) + 0.0722 * linear(c.2) }
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
