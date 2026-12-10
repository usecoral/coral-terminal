import CoralKit
import CoralParts
import SwiftUI

// How a node's plain values become what a view draws with (P2.3, docs/36 §9.1, §9.3). A tree comes from a Part, so
// nothing in it is trusted: every number is held to a range, and a value of the wrong kind is as if it were left out.

extension PartNode {
    func number(_ name: String, in range: ClosedRange<Double>) -> CGFloat? {
        guard case .number(let n)? = props[name], n.isFinite else { return nil }
        return CGFloat(min(max(n, range.lowerBound), range.upperBound))
    }

    func text(_ name: String) -> String? { props[name]?.string }
    /// A short text Coral's own controls show or VoiceOver says (a button's label, a picture's alt): at most 200
    /// characters, empty when left out.
    func label(_ name: String) -> String { String((props[name]?.string ?? "").prefix(PartLimits.label)) }
    func flag(_ name: String) -> Bool { props[name]?.bool == true }

    /// The space between children: `gap`, 8 when left out.
    var gap: CGFloat { number("gap", in: 0...200) ?? 8 }

    /// What using this node does. `action` (a named action the host runs, §6) comes first; else the handler the Part
    /// named in `prop` (`onPress: "merge"`), which reaches its own `onEvent`.
    func signal(_ prop: String, payload: JSONValue? = nil) -> PartSignal? {
        // A list of actions runs in order, its layout changes as one (docs/39 section 1.1).
        // One that isn't a list of actions still goes, so the host writes why it ran nothing.
        if prop == "onPress", let action = PartAction(props["action"]) ?? PartAction.pressed(list: props["action"]) { return .action(action) }
        guard let name = text(prop), !name.isEmpty, name.count <= 64 else { return nil }
        return .event(name, payload: payload ?? props["payload"] ?? .null)
    }

    /// A control's new value for the Part: `{ value }`, with the node's own `payload` beside it when it has one.
    func change(_ value: JSONValue) -> JSONValue {
        var object = ["value": value]
        if let payload = props["payload"] { object["payload"] = payload }
        return .object(object)
    }
}

/// A color in a tree: one of Coral's tokens by name, which follows Light, Dark and Increase Contrast, or a raw
/// `#RRGGBB` / `#RRGGBBAA`, which follows nothing (the check warns about those in a shared Part, §9.5).
enum PartColor {
    /// Where the color goes: the status tokens have a darker form for words, so they read on a light canvas.
    enum Use { case text, fill }

    /// One list for the renderer and the guide.
    static let tokens = PartGuide.colorTokens

    static func color(_ value: JSONValue?, as use: Use) -> Color? {
        guard let name = value?.string else { return nil }
        return token(name, as: use) ?? raw(name)
    }

    static func token(_ name: String, as use: Use) -> Color? {
        switch name {
        case "canvas": Theme.canvas
        case "surface": Theme.card
        case "text": Theme.textPrimary
        case "textStrong": Theme.textStrong
        case "textMuted": Theme.textSecondary
        case "textFaint": Theme.textTertiary
        case "accent": use == .text ? Theme.coralText : Theme.coral
        case "needsYou": use == .text ? Theme.needsText : Theme.needs
        case "working": use == .text ? Theme.workingText : Theme.working
        case "done": use == .text ? Theme.doneText : Theme.done
        case "error": Theme.failure
        // In a Part's own area only; the trust layer draws its own (§9.3, §11).
        case "production": AskStyle.production
        case "hairline": Theme.canvasHairline
        case "overlay": Theme.overlay(0.06)
        default: nil
        }
    }

    static func raw(_ text: String) -> Color? {
        guard text.hasPrefix("#"), text.count == 7 || text.count == 9, let rgb = RGB(hexText: String(text.prefix(7))) else { return nil }
        guard text.count == 9 else { return Color(rgb: rgb) }
        guard let alpha = UInt8(text.suffix(2), radix: 16) else { return nil }
        return Color(rgb: rgb).opacity(Double(alpha) / 255)
    }
}

/// A `text` node's look: `style` names one of the type scale's steps; `size`, `weight` and `font` change it.
enum PartTextStyle: String, CaseIterable {
    case title, body, caption, small, section, chip, mono

    private var base: (size: CGFloat, weight: Font.Weight, mono: Bool) {
        switch self {
        case .title: (15, .semibold, false)
        case .body: (13, .regular, false)
        case .caption: (12, .regular, false)
        case .small: (11, .regular, false)
        case .section: (11.5, .semibold, false)
        case .chip: (12, .semibold, false)
        case .mono: (13, .regular, true)
        }
    }

    var color: Color {
        switch self {
        case .title, .body, .mono, .chip: Theme.textPrimary
        case .caption, .section: Theme.textSecondary
        case .small: Theme.textTertiary
        }
    }

    static func weight(_ name: String?) -> Font.Weight? {
        switch name {
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: nil
        }
    }

    static func of(_ node: PartNode) -> PartTextStyle { node.text("style").flatMap(PartTextStyle.init) ?? .body }

    /// `family`: the font a layout's look gives its views' words (`ui_font`, L7); nil for the system's. Code and
    /// anything a node asks to be `mono` stay in the system's monospaced font.
    static func font(_ node: PartNode, family: String? = nil) -> Font {
        let base = of(node).base
        let mono = node.text("font").map { $0 == "mono" } ?? base.mono
        let size = node.number("size", in: 9...72) ?? base.size, weight = weight(node.text("weight")) ?? base.weight
        // herdr's `font_family(name)` (P8.9 S2): that family when this Mac has it, else the system's, as herdr does
        // (the whole text is one name: "JetBrains Mono, Menlo" is no font).
        if let named = node.text("family") {
            if let installed = installedFamily(named) { return .custom(installed, fixedSize: size).weight(weight) }
            // The three herdr ships, as the system's nearest; any other it lacks, herdr draws plain in its own.
            if herdrMono.contains(named) { return .system(size: size, weight: weight, design: .monospaced) }
            return .system(size: size, weight: named == "Geist" ? weight : .regular)
        }
        if let family, !mono { return .custom(family, fixedSize: size).weight(weight) }
        return .system(size: size, weight: weight, design: mono ? .monospaced : .default)
    }

    /// herdr's own monospaced families (it ships them with Geist): Coral draws them in the system's monospaced font.
    static let herdrMono: Set = ["JetBrains Mono", "Geist Mono"]

    /// A font family this Mac has, by its exact name.
    static func installedFamily(_ name: String) -> String? {
        name.count <= 64 && installedFamilies.contains(name) ? name : nil
    }
    private static let installedFamilies = Set(NSFontManager.shared.availableFontFamilies)

    /// The width of the text's longest word in its system font (P8.9 S2): CSS's least width for words that wrap, so a
    /// herdr box never squeezes a word into pieces. Nil for words on one line (they are cut with an ellipsis instead).
    static func longestWord(_ node: PartNode) -> CGFloat? {
        guard node.number("lines", in: 1...200) != 1, let text = node.text("text") else { return nil }
        let font = appKitFont(node)
        let words = text.prefix(PartLimits.text).split(whereSeparator: \.isWhitespace).prefix(200)
        let widest = words.map { ($0.prefix(80) as Substring).description }
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return widest > 0 ? ceil(widest) + 1 : nil
    }

    /// herdr's line height (P8.9 S2): what a line of this text adds to or takes from its font's own, in points; nil
    /// when the node says none. A number up to 4 is times the size, more is points.
    static func lineExtra(_ node: PartNode) -> CGFloat? {
        guard let said = node.number("lineHeight", in: 0.5...200) else { return nil }
        let font = appKitFont(node)
        let natural = ceil(font.ascender - font.descender + font.leading)
        let target = said <= 4 ? said * font.pointSize : said
        return max(target - natural, -natural / 2)
    }

    /// The text's font as AppKit measures it, the same choice `font` makes.
    static func appKitFont(_ node: PartNode) -> NSFont {
        let base = of(node).base
        let mono = node.text("font").map { $0 == "mono" } ?? base.mono
        let size = node.number("size", in: 9...72) ?? base.size
        // Coral's weights are regular, medium, semibold and bold (`PartTextStyle.weight`).
        let said = weight(node.text("weight")) ?? base.weight
        let weight: NSFont.Weight = said == .bold ? .bold : said == .semibold ? .semibold : said == .medium ? .medium : .regular
        let family = node.text("family")
        // NSFontManager's weights: 5 regular, 6 medium, 8 semibold, 9 bold.
        let managerWeight = weight == .bold ? 9 : weight == .semibold ? 8 : weight == .medium ? 6 : 5
        let named = family.flatMap(installedFamily).flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: managerWeight, size: size) }
        let monospaced = family.map { herdrMono.contains($0) } ?? mono
        let plain = family != nil && !monospaced && family != "Geist" && named == nil
        return named ?? (monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                                    : NSFont.systemFont(ofSize: size, weight: plain ? .regular : weight))
    }
}

extension PartNode {
    /// `align`: where children sit across a stack ("start", "center", "end").
    var horizontalAlignment: HorizontalAlignment {
        switch text("align") {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
    }

    /// `align` across a row: "start" is its top.
    var verticalAlignment: VerticalAlignment {
        switch text("align") {
        case "start": .top
        case "end": .bottom
        default: .center
        }
    }

    /// `padding`: one number for every side, or `{ x, y, top, bottom, leading, trailing }`.
    var padding: EdgeInsets {
        if let all = number("padding", in: 0...200) { return EdgeInsets(top: all, leading: all, bottom: all, trailing: all) }
        guard case .object(let sides)? = props["padding"] else { return EdgeInsets() }
        func side(_ name: String, _ axis: String) -> CGFloat {
            for key in [name, axis] {
                if case .number(let n)? = sides[key], n.isFinite { return CGFloat(min(max(n, 0), 200)) }
            }
            return 0
        }
        return EdgeInsets(top: side("top", "y"), leading: side("leading", "x"), bottom: side("bottom", "y"), trailing: side("trailing", "x"))
    }
}

/// Tells the fields inside a box what it clips to, only in a tree that has fields.
private struct PartClips: ViewModifier {
    @Environment(\.partHasFields) private var hasFields
    @Environment(\.partClip) private var outer
    @State private var frame: CGRect?

    func body(content: Content) -> some View {
        if hasFields {
            content
                .environment(\.partClip, frame.map { frame in outer.map { $0.intersection(frame) } ?? frame } ?? outer)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PartSurface.space)) } action: { frame = $0 }
        } else {
            content
        }
    }
}

/// What every primitive and block may carry around itself: `padding`, `width`, `height`, `grow`, and, when it
/// `paints`, `fill`, `radius`, `stroke`; then `shadow`, `blur`, `opacity`. A shape and a gradient use fill, stroke and
/// radius for themselves.
struct PartBox: ViewModifier {
    let node: PartNode
    var paints = true

    func body(content: Content) -> some View {
        let radius = paints ? node.number("radius", in: 0...200) ?? 0 : 0
        let fill = paints ? PartColor.color(node["fill"], as: .fill) : nil
        let stroke = paints ? PartColor.color(node["stroke"], as: .fill) : nil
        let shadow = node.number("shadow", in: 0...40) ?? 0
        content
            .padding(node.padding)
            .frame(width: node.number("width", in: 0...4_000), height: node.number("height", in: 0...4_000))
            .frame(maxWidth: node.flag("grow") ? .infinity : nil,
                   alignment: Alignment(horizontal: node.horizontalAlignment, vertical: .center))
            .background { if let fill { RoundedRectangle(cornerRadius: radius).fill(fill) } }
            .overlay {
                if let stroke {
                    RoundedRectangle(cornerRadius: radius).strokeBorder(stroke, lineWidth: node.number("strokeWidth", in: 0.5...12) ?? 1)
                }
            }
            .clipShape(.rect(cornerRadius: radius))
            .modifier(PartClips())
            .shadow(color: shadow > 0 ? Theme.cardShadow : .clear, radius: shadow, y: shadow / 3)
            .blur(radius: node.number("blur", in: 0...40) ?? 0)
            .opacity(node.number("opacity", in: 0...1) ?? 1)
            .modifier(PartPointer(node: node))
            .modifier(PartWheel(node: node))
            .modifier(PartDrop(node: node))
            .modifier(PartTooltip(node: node))
            .modifier(PartMenu(node: node))
            .modifier(PartHidden(hidden: Self.passedBy(node)))
    }

    /// What VoiceOver passes by: a node marked `decorative`, and space, lines and paint that carry no `label`.
    static func passedBy(_ node: PartNode) -> Bool {
        if node.flag("decorative") { return true }
        switch PartPrimitive(rawValue: node.type) {
        case .spacer, .divider: return true
        case .shape, .gradient: return (node.text("label") ?? "").isEmpty
        default: return false
        }
    }
}

/// Hidden from VoiceOver, or left exactly as it is: a modifier that says "not hidden" would make an element of
/// every node.
private struct PartHidden: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden { content.accessibilityHidden(true) } else { content }
    }
}

/// How a node comes and goes (§9.4): the Part names it, the host runs it. Reduce Motion: a fade, whatever was asked.
enum PartMotion {
    static func transition(_ node: PartNode, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch node.text("transition") {
        case "slide": return .move(edge: .top).combined(with: .opacity)
        case "spring": return .scale(scale: 0.92).combined(with: .opacity)
        default: return .opacity
        }
    }

    /// What a new tree animates with.
    static func change(reduceMotion: Bool) -> Animation { reduceMotion ? Motion.hover : Motion.standard }
}

/// Which child is which across draws, by `PartDiff`'s rule: the same type and key, or without a key the same type
/// and the same place among the unkeyed children of that type. So a moved row keeps its view (and what its field
/// holds), and one whose key changed is drawn fresh.
struct PartChild: Identifiable {
    /// A type, a key and which one of those it is: three values, so no choice of type or key makes two alike.
    struct ID: Hashable {
        var type: String
        var key: String?
        /// A key used twice, or unkeyed nodes of one type, are told apart by order, as the diff does.
        var place: Int
    }

    let id: ID
    let node: PartNode

    static func children(of node: PartNode) -> [PartChild] {
        var seen: [ID: Int] = [:]
        return node.children.map { child in
            let name = ID(type: child.type, key: child.key, place: 0)
            let count = seen[name, default: 0]
            seen[name] = count + 1
            return PartChild(id: ID(type: child.type, key: child.key, place: count), node: child)
        }
    }
}

/// What a tree may ask of the window beyond `PartTree`'s own limits (nodes, depth, bytes): how long its texts are and
/// how many nodes blur or cast a shadow. `held` is applied once to each tree as it arrives (`PartsManager`), so no
/// view ever lays out a megabyte of text or a thousand offscreen passes.
enum PartLimits {
    static let label = 200
    /// A `text` node, an input's value, a path's `d`.
    static let text = 20_000
    /// A block's `text` (a Markdown or code file).
    static let blockText = 200_000
    /// Any other string in a node's props, at any depth.
    static let other = 2_000
    /// Nodes that may carry `blur` or `shadow`; past these the two are dropped.
    static let effects = 16

    /// The longest start of `text` within `bytes` of UTF-8, whole characters only.
    static func prefix(_ text: String, bytes: Int) -> String {
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            used += text[index].utf8.count
            guard used <= bytes else { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    static func held(_ tree: PartNode) -> PartNode {
        var effects = 0
        return held(tree, effects: &effects)
    }

    private static func held(_ node: PartNode, effects: inout Int) -> PartNode {
        var node = node
        for (name, value) in node.props {
            // An editor's value is held by its own rule (K13): bytes and escaped size, cut at whole characters.
            let editor = name == "value" && node.type == PartPrimitive.editor.rawValue
            let limit = editor ? PartEditorSpec.escapedBytes : name == "text" ? (node.isBlock ? blockText : text) : name == "value" || name == "d" ? text : other
            node.props[name] = held(value, limit: limit)
        }
        if node.props["blur"] != nil || node.props["shadow"] != nil {
            effects += 1
            if effects > Self.effects {
                node.props["blur"] = nil
                node.props["shadow"] = nil
            }
        }
        // A herdr box's shadow and see-through paint cost a pass of their own too (P8.9 S2): counted the same, and
        // past the limit dropped (the box then shows whole, never more hidden).
        if node.type == PartPrimitive.box.rawValue, case .object(var s)? = node.props["style"] {
            func faintIn(_ o: [String: JSONValue]) -> Bool { if case .number(let n)? = o["opacity"], n < 1 { true } else { false } }
            let fades = ["hover", "active"].contains { if case .object(let o)? = node.props[$0] { faintIn(o) } else { false } }
            let faint = faintIn(s) || fades
            if s["shadow"] != nil || faint {
                effects += 1
                if effects > Self.effects {
                    s["shadow"] = nil
                    s["opacity"] = nil
                    node.props["style"] = .object(s)
                }
            }
        }
        node.children = node.children.map { held($0, effects: &effects) }
        return node
    }

    private static func held(_ value: JSONValue, limit: Int) -> JSONValue {
        switch value {
        case .string(let text): text.utf8.count > limit ? .string(prefix(text, bytes: limit)) : value
        case .array(let items): .array(items.map { held($0, limit: min(limit, other)) })
        case .object(let fields): .object(fields.mapValues { held($0, limit: min(limit, other)) })
        default: value
        }
    }
}

/// What a tree asks for that this build doesn't draw, in plain lines for the Part's log: anything held until its
/// design is approved (nothing now; the check has the list), a type that is nothing, a Coral block without its
/// inputs, a list to reorder whose rows have no keys, a loop of nothing Coral runs.
enum PartNotes {
    static let held = Set(PartCheck.heldPrimitives.map(\.rawValue))
    static let heldProps = PartCheck.heldProps

    static func undrawn(_ tree: PartNode) -> [String] {
        var notes: Set<String> = []
        func walk(_ node: PartNode) {
            if held.contains(node.type) {
                notes.insert("\(node.type) is not drawn yet")
            } else if node.isBlock {
                if let block = CoralBlocks.catalog.block(node.type) {
                    let problems = block.problems(withPanelNode: node.plain)
                    if !problems.isEmpty { notes.insert("\(node.type) is not drawn: \(problems.joined(separator: "; "))") }
                } else if node.type.hasPrefix("coral/") {
                    notes.insert("\(node.type) is no block of this build; its children are drawn in a stack")
                }
            } else if PartPrimitive(rawValue: node.type) == nil {
                notes.insert("\(node.type) is no primitive and no block: nothing is drawn")
            }
            for prop in heldProps where node.props[prop] != nil { notes.insert("\(prop) is not drawn yet") }
            if node.type == PartPrimitive.stack.rawValue, node.props["reorder"] != nil, !PartReorderList.applies(to: node), !node.children.isEmpty {
                notes.insert("reorder needs a key of its own on every child; the list is drawn as it is")
            }
            if let sheet = PartSheetModel(node), let refusal = sheet.refusal { notes.insert("sheet is not drawn: \(refusal)") }
            if node.type == PartPrimitive.chip.rawValue, YoursChipModel(node) == nil {
                notes.insert("chip is not used: it needs words, and not the words of Coral's own asks")
            }
            if (node.props["menu"]?.array ?? []).contains(where: { PartCheck.trustWord(in: $0["label"]?.string) != nil }) {
                notes.insert("a menu item is left out: it uses the words of Coral's own asks")
            }
            if node.type == PartPrimitive.loop.rawValue, PartLoopModel(node) == nil {
                notes.insert("loop needs a property: \(PartLoopModel.Property.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            node.children.forEach(walk)
        }
        walk(tree)
        return notes.sorted()
    }
}

extension PartNode {
    /// The node with only its block's own inputs: what `PartBox` reads is the host's.
    var plain: PartNode {
        var node = self
        for prop in PartBox.props { node.props[prop] = nil }
        return node
    }
}

extension PartBox {
    /// One list for the renderer and the check.
    nonisolated static let props = PartCheck.boxProps
}
