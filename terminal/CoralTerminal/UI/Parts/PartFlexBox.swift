import CoralKit
import CoralParts
import SwiftUI

/// herdr's element as Coral draws it (P8.9, docs/36 §17.8): a `box` node whose `style` the herdr mod's entry read from
/// its chain into plain values. Its children are laid out by herdr's flexbox (`FlexLayout`, S2); it paints its fill,
/// its edge (each side its own width), its corners, its shadow and its opacity; scrolls when it says so; changes on
/// hover and press; eases what its `transition` names; and runs its `loop` and `spin` in Coral, not in the mod. Every
/// value comes from a mod, so each is held to a range.
struct PartFlexBox: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partFlexAxis) private var parentAxis
    @Environment(\.partFieldsTakeKeys) private var fieldsTakeKeys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partDrawsStill) private var drawsStill
    @State private var hovering = false
    @State private var pressing = false

    var body: some View {
        let style = FlexStyle(node.props["style"])
        let delta = pressing ? FlexDelta(node.props["active"]) ?? FlexDelta(node.props["hover"]) : hovering ? FlexDelta(node.props["hover"]) : nil
        let press = node.signal("onPress")
        let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
        let inBox = parentAxis != nil
        laidOut(style, mode: inBox ? .item : .root)
            .background { (delta?.bg ?? style.bg).map { shape.fill($0) } }
            .overlay { FlexEdge(border: style.border, color: delta?.borderColor, shape: shape) }
            .modifier(FlexClip(clips: style.clip || style.scroll != nil, shape: shape))
            // One shadow for the box as a whole, not one under each word inside it.
            .modifier(FlexShadow(level: style.shadow))
            .opacity(delta?.opacity ?? style.opacity)
            .modifier(FlexWordsColor(color: delta?.color))
            // The box itself takes the pointer and the press, never the room its margin keeps around it.
            .contentShape(Rectangle())
            .onHover { inside in
                guard node.props["hover"] != nil || press != nil else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hovering = inside }
            }
            .modifier(FlexPress(shape: shape, pressing: $pressing, keys: !PartFieldGuard.holdsField(node),
                                action: press.map { press in { host?.activate(press, .press) } }))
            .accessibilityElement(children: press == nil ? .contain : .combine)
            .modifier(FlexLabel(label: Self.spoken(node)))
            // herdr's `role("button")` says it too, pressed or not.
            .accessibilityAddTraits(press != nil || node.text("role") == "button" ? .isButton : [])
            // VoiceOver's press, only on what can be pressed: an action that does nothing would say it can be.
            .modifier(FlexSpokenPress(action: press.map { press in { host?.activate(press, .press) } }))
            .offset(x: style.offset.width, y: style.offset.height)
            .modifier(FlexTransitions(style: style, reduceMotion: reduceMotion))
            .modifier(FlexLoops(motion: style.motion, absolute: style.absolute, offset: style.offset))
            // Inside another box the parent keeps the margin; anywhere else it is room around the box.
            .padding(inBox ? EdgeInsets() : style.margin)
    }

    /// VoiceOver's name for the box: its label as one plain line, never the words of Coral's own asks, nil when it says
    /// nothing (then VoiceOver reads the words inside).
    static func spoken(_ node: PartNode) -> String? {
        guard let said = node.text("label") else { return nil }
        let plain = PartFinding.plain(said, limit: PartLimits.label).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty || PartCheck.trustWord(in: plain) != nil ? nil : plain
    }

    /// The children in herdr's flexbox, drawn in the tree's order as gpui draws them (an absolute one first is under the
    /// rest: the gallery's drawn frames behind a card's content).
    @ViewBuilder private func laidOut(_ style: FlexStyle, mode: FlexLayout.Mode) -> some View {
        let children = PartChild.children(of: node)
        // Children are drawn in order, so anything placed, moved or moving anywhere inside the box may lie over a field
        // drawn before it: no field in such a box takes keys (`PartFieldGuard`, S2's security review).
        let clear = fieldsTakeKeys && !children.contains { Self.mayCover($0.node) }
        Group {
            if style.scroll != nil, drawsStill {
                FlexLayout(style: style.scrollFrame, mode: mode) {
                    FlexUnbounded { FlexLayout(style: style.scrollContent, mode: .item) { kids(children) } }
                        .flexItem(FlexStyle.scrollItem)
                }
            } else if let axes = style.scroll {
                // The box is the window onto its scrolled content: its edge and size outside, its padding inside.
                FlexLayout(style: style.scrollFrame, mode: mode) {
                    ScrollView(axes) {
                        FlexLayout(style: style.scrollContent, mode: .item) { kids(children) }
                    }
                    .flexItem(FlexStyle.scrollItem)
                }
            } else {
                FlexLayout(style: style, mode: mode) { kids(children) }
            }
        }
        .environment(\.partFieldsTakeKeys, clear)
    }

    /// Each child with its place: a herdr box takes the size it is given; anything else (words, a picture) is wrapped
    /// so it does too, its words at the top of the room, as CSS sets text in a stretched box.
    private func kids(_ children: [PartChild]) -> some View {
        let dir = FlexStyle(node.props["style"]).dir
        return ForEach(children) { child in
            Group {
                if child.node.type == PartPrimitive.box.rawValue {
                    PartNodeView(node: child.node)
                } else {
                    // In a row herdr's words keep their whole line and run past the box; in a column they wrap,
                    // never inside a word. Words cut with an ellipsis shrink either way.
                    let whole = dir == .row && child.node.number("lines", in: 1...200) != 1 && child.node.type == PartPrimitive.text.rawValue
                    PartNodeView(node: child.node)
                        .fixedSize(horizontal: whole, vertical: false)
                        .frame(minWidth: whole ? nil : PartTextStyle.longestWord(child.node), maxWidth: .infinity, maxHeight: .infinity,
                               alignment: Self.placed(child.node))
                }
            }
            .flexItem(FlexItem(child.node))
        }
        .environment(\.partFlexAxis, dir)
    }

    /// Whether the node or anything inside it can be drawn outside its own place: placed, moved, looping, spinning.
    static func mayCover(_ node: PartNode, depth: Int = 0) -> Bool {
        if node.type == PartPrimitive.box.rawValue, case .object(let s)? = node.props["style"],
           ["absolute", "offset", "loop", "spin"].contains(where: { s[$0] != nil }) { return true }
        if node.type == PartPrimitive.loop.rawValue || node.props["x"] != nil || node.props["y"] != nil { return true }
        return depth < 64 && node.children.contains { mayCover($0, depth: depth + 1) }
    }

    private static func placed(_ node: PartNode) -> Alignment {
        if node.type == PartPrimitive.image.rawValue { return .center }
        return switch node.text("align") {
        case "center": .top
        case "end": .topTrailing
        default: .topLeading
        }
    }
}

/// What a scroll area holds, drawn still (`partDrawsStill`): as tall as it wants, from the top, as a scroll view
/// would lay it out.
private struct FlexUnbounded: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let inner = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? inner.width, height: proposal.height ?? inner.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        let size = first.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        first.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}

/// The axis of the box a node sits in; nil outside a herdr box.
private struct PartFlexAxisKey: EnvironmentKey { static let defaultValue: FlexStyle.Axis? = nil }
/// The text color a hover or a press gives the words under it.
private struct PartFlexColorKey: EnvironmentKey { static let defaultValue: Color? = nil }

/// A hover's or a press's words color, set only when it says one: a box under it that isn't hovered keeps it.
private struct FlexWordsColor: ViewModifier {
    let color: Color?
    func body(content: Content) -> some View {
        if let color { content.environment(\.partFlexColor, color) } else { content }
    }
}

/// VoiceOver's name for a box, only when the mod said one: an empty one would hide the words under a pressable box.
private struct FlexLabel: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label, !label.isEmpty { content.accessibilityLabel(label) } else { content }
    }
}

extension EnvironmentValues {
    /// A picture of a tree (the tests' renders): a scroll area is drawn as its content at the top, clipped, and a field
    /// as its words, since SwiftUI's image renderer draws neither a scroll view nor a text field.
    @Entry var partDrawsStill = false

    var partFlexAxis: FlexStyle.Axis? {
        get { self[PartFlexAxisKey.self] }
        set { self[PartFlexAxisKey.self] = newValue }
    }
    var partFlexColor: Color? {
        get { self[PartFlexColorKey.self] }
        set { self[PartFlexColorKey.self] = newValue }
    }
}

/// herdr clips a box's children to its edges only when it says `overflow_hidden` (or scrolls); its corners round its
/// paint either way.
private struct FlexClip: ViewModifier {
    let clips: Bool
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        if clips { content.clipShape(shape) } else { content }
    }
}

/// The edge: one width all round follows the corners; sides of their own are drawn as four bars, inside the box, as
/// gpui draws them.
private struct FlexEdge: View {
    let border: FlexStyle.Border?
    let color: Color?
    let shape: RoundedRectangle

    var body: some View {
        if let border {
            let ink = color ?? border.color
            let w = border.widths
            if w.top == w.leading, w.top == w.bottom, w.top == w.trailing {
                shape.strokeBorder(ink, lineWidth: w.top)
            } else {
                ZStack {
                    VStack(spacing: 0) { ink.frame(height: w.top); Spacer(minLength: 0); ink.frame(height: w.bottom) }
                    HStack(spacing: 0) { ink.frame(width: w.leading); Spacer(minLength: 0); ink.frame(width: w.trailing) }
                }
                .clipShape(shape)
            }
        }
    }
}

/// gpui's `shadow_sm` to `shadow_2xl`, in Coral's own shadow color.
private struct FlexShadow: ViewModifier {
    let level: Int

    func body(content: Content) -> some View {
        if level > 0 {
            let radius: CGFloat = [0, 2, 6, 12, 20, 32][min(level, 5)]
            content.compositingGroup().shadow(color: Theme.cardShadow, radius: radius, y: radius / 3)
        } else {
            content
        }
    }
}

/// herdr's `transition(property, ms)`: a later change of that property eases there. None under Reduce Motion.
private struct FlexTransitions: ViewModifier {
    let style: FlexStyle
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let t = style.motion.transitions
        func curve(_ name: String) -> Animation? { reduceMotion ? nil : t[name]?.animation }
        return content
            .animation(curve("opacity"), value: style.opacity)
            .animation(curve("width"), value: style.w)
            .animation(curve("height"), value: style.h)
            .animation(curve("left"), value: style.absolute?.left ?? style.offset.width)
            .animation(curve("top"), value: style.absolute?.top ?? style.offset.height)
    }
}

/// herdr's `loop(property, { from, to, period })` and `spin(ms)`: run by Coral at 30 frames a second at most, only
/// while the window shows; standing still under Reduce Motion, in Low Power Mode and past the tree's loops
/// (`PartLoopModel.limit`, counted with the `loop` nodes).
private struct FlexLoops: ViewModifier {
    let motion: FlexStyle.Motion
    let absolute: FlexStyle.Absolute?
    let offset: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partRunsLoops) private var allowed
    @State private var seen = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    func body(content: Content) -> some View {
        if motion.loops.isEmpty, motion.spin == nil {
            content
        } else {
            let runs = PartLoop.runs(reduceMotion: reduceMotion, allowed: allowed, seen: seen, lowPower: lowPower)
            TimelineView(.animation(minimumInterval: 1 / PartLoopModel.framesPerSecond, paused: !runs)) { timeline in
                let now: Double? = runs ? timeline.date.timeIntervalSinceReferenceDate : nil
                content.modifier(FlexLoopFrame(motion: motion, absolute: absolute, offset: offset, now: now))
            }
            .background(PartSeen { seen = $0 }.frame(width: 0, height: 0))
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}

/// One frame of a box's loops: each at its value now, or at rest (`to`, the full form; a spin unturned).
private struct FlexLoopFrame: ViewModifier {
    let motion: FlexStyle.Motion
    let absolute: FlexStyle.Absolute?
    /// Where a relative box already stands: a `left` loop is its place, not a second move on top of it.
    let offset: CGSize
    let now: Double?

    func body(content: Content) -> some View {
        func value(_ name: String) -> Double? {
            guard let loop = motion.loops.first(where: { $0.property == name }) else { return nil }
            return now.map(loop.value(at:)) ?? loop.to
        }
        let turn = motion.spin.flatMap { period in now.map { ($0 / period).truncatingRemainder(dividingBy: 1) * 360 } } ?? 0
        return content
            .frame(width: value("width").map { CGFloat($0) }, height: value("height").map { CGFloat($0) }, alignment: .topLeading)
            .rotationEffect(.degrees(turn))
            .offset(x: value("left").map { CGFloat($0) - (absolute.map { $0.left ?? 0 } ?? offset.width) } ?? 0,
                    y: value("top").map { CGFloat($0) - (absolute.map { $0.top ?? 0 } ?? offset.height) } ?? 0)
            .opacity(value("opacity") ?? 1)
    }
}

/// A press: drawn pressed while held, run on release inside the box, as a button. Full Keyboard Access reaches it as
/// it does a button, with the system's ring, and Space or Return presses it; the keys held with a modifier are not its.
struct FlexPress: ViewModifier {
    let shape: RoundedRectangle
    @Binding var pressing: Bool
    /// Whether Space and Return press it: not a box around a field, whose typing is the field's.
    let keys: Bool
    let action: (() -> Void)?
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        if let action {
            content
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressing { pressing = true } }
                    .onEnded { value in
                        pressing = false
                        // Released far from where it was pressed: a drag, not a press.
                        if abs(value.translation.width) < 6, abs(value.translation.height) < 6 { action() }
                    })
                .contentShape(.focusEffect, shape)
                .focusable(keys && enabled, interactions: .activate)
                .onKeyPress(phases: .down) { key in
                    guard keys, enabled, Self.presses(key.key, key.modifiers) else { return .ignored }
                    action()
                    return .handled
                }
        } else {
            content
        }
    }

    static func presses(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> Bool {
        (key == .space || key == .return) && modifiers.isDisjoint(with: [.command, .control, .option, .shift])
    }
}

/// VoiceOver's press of a box.
private struct FlexSpokenPress: ViewModifier {
    let action: (() -> Void)?
    func body(content: Content) -> some View {
        if let action { content.accessibilityAction { action() } } else { content }
    }
}

/// herdr's style as a box reads it. Out of range or of the wrong kind is as if left out.
struct FlexStyle: Equatable {
    enum Axis: Equatable { case row, column }
    enum Items: Equatable { case start, center, end, stretch }
    enum Justify: Equatable { case start, center, end, between, around, evenly }
    enum Length: Equatable {
        /// Unsaid: the content's size (or, as a basis, the size said).
        case none
        case points(CGFloat)
        /// A share of the parent's inside: `w_full()` is 1, gpui's `relative(0.5)` a half.
        case fraction(CGFloat)
        var points: CGFloat? { if case .points(let p) = self { p } else { nil } }
    }
    struct Border: Equatable { var widths: EdgeInsets; var color: Color }
    struct Absolute: Equatable {
        var top: CGFloat?, left: CGFloat?, right: CGFloat?, bottom: CGFloat?
    }
    /// What moves on its own or eases (S2): herdr's `transition`, `loop` and `spin`.
    struct Motion: Equatable {
        struct Curve: Equatable {
            var duration: Double, delay: Double, easing: String
            var animation: Animation {
                let base: Animation = switch easing {
                case "linear": .linear(duration: duration)
                case "ease-in": .easeIn(duration: duration)
                case "ease-in-out": .easeInOut(duration: duration)
                default: .easeOut(duration: duration)
                }
                return base.delay(delay)
            }
        }
        struct Loop: Equatable {
            var property: String
            var from: Double, to: Double
            /// Seconds there and back.
            var period: Double
            var linear: Bool
            func value(at seconds: Double) -> Double {
                let phase = (seconds / period).truncatingRemainder(dividingBy: 1)
                let swing = linear ? 1 - abs(1 - 2 * phase) : (1 - cos(phase * 2 * .pi)) / 2
                return from + (to - from) * swing
            }
        }
        var transitions: [String: Curve] = [:]
        var loops: [Loop] = []
        /// Seconds a turn.
        var spin: Double?
        static let properties = ["opacity", "width", "height", "left", "top"]
    }

    var dir: Axis = .column
    var wrap = false
    var gapX: CGFloat = 0
    var gapY: CGFloat = 0
    var padding = EdgeInsets()
    var margin = EdgeInsets()
    var w: Length = .none
    var h: Length = .none
    var basis: Length = .none
    var minW: CGFloat?, minH: CGFloat?, maxW: CGFloat?, maxH: CGFloat?
    var grow: CGFloat = 0
    var shrink: CGFloat = 1
    var items: Items = .stretch
    var alignSelf: Items?
    var justify: Justify = .start
    var bg: Color?
    var border: Border?
    var radius: CGFloat = 0
    var opacity: Double = 1
    var shadow = 0
    var clip = false
    var scroll: SwiftUI.Axis.Set?
    var absolute: Absolute?
    /// `relative()` with a `top` or `left`: moved from its place, taking its room where it was, as CSS's relative.
    var offset = CGSize.zero
    var motion = Motion()

    static let most: CGFloat = 10_000
    /// The longest a transition's duration or delay may be, in ms.
    static let longestTransition: Double = 1_000

    init(_ value: JSONValue?) {
        guard case .object(let s)? = value else { return }
        func number(_ key: String, _ range: ClosedRange<CGFloat> = 0...FlexStyle.most) -> CGFloat? {
            guard case .number(let n)? = s[key], n.isFinite else { return nil }
            return min(max(CGFloat(n), range.lowerBound), range.upperBound)
        }
        func length(_ key: String) -> Length {
            if s[key]?.string == "full" { return .fraction(1) }
            if case .object(let o)? = s[key], case .number(let f)? = o["fraction"], f.isFinite { return .fraction(min(max(CGFloat(f), 0), 10)) }
            return number(key).map { .points($0) } ?? .none
        }
        func insets(_ key: String, most: CGFloat = 2_000) -> EdgeInsets {
            guard case .array(let v)? = s[key], v.count == 4 else { return EdgeInsets() }
            let n = v.map { item -> CGFloat in if case .number(let x) = item, x.isFinite { min(max(CGFloat(x), 0), most) } else { 0 } }
            return EdgeInsets(top: n[0], leading: n[3], bottom: n[2], trailing: n[1])
        }
        func items(_ word: String?) -> Items? {
            switch word { case "start": .start; case "center": .center; case "end": .end; case "stretch": .stretch; default: nil }
        }
        dir = s["dir"]?.string == "row" ? .row : .column
        wrap = s["wrap"]?.bool == true
        let gap = number("gap", 0...2_000) ?? 0
        gapX = number("gapX", 0...2_000) ?? gap
        gapY = number("gapY", 0...2_000) ?? gap
        padding = insets("padding")
        margin = insets("margin")
        w = length("w")
        h = length("h")
        basis = length("basis")
        minW = number("minW"); minH = number("minH")
        // As in CSS, the least wins over the most.
        maxW = number("maxW").map { max($0, minW ?? 0) }; maxH = number("maxH").map { max($0, minH ?? 0) }
        grow = number("grow", 0...100) ?? 0
        shrink = number("shrink", 0...100) ?? 1
        self.items = items(s["items"]?.string) ?? .stretch
        alignSelf = items(s["self"]?.string)
        justify = switch s["justify"]?.string {
        case "center": .center; case "end": .end; case "between": .between; case "around": .around; case "evenly": .evenly; default: .start
        }
        bg = PartColor.color(s["bg"], as: .fill)
        if case .object(let b)? = s["border"], let color = PartColor.color(b["color"], as: .fill) {
            var widths = EdgeInsets()
            if case .number(let width)? = b["width"], width.isFinite {
                let one = min(max(CGFloat(width), 0), 16)
                widths = EdgeInsets(top: one, leading: one, bottom: one, trailing: one)
            } else if case .array(let v)? = b["width"], v.count == 4 {
                // `[top, right, bottom, left]`, as gpui's `border_t_1()` and its kin say them.
                let n = v.map { item -> CGFloat in if case .number(let x) = item, x.isFinite { min(max(CGFloat(x), 0), 16) } else { 0 } }
                widths = EdgeInsets(top: n[0], leading: n[3], bottom: n[2], trailing: n[1])
            }
            if widths.top + widths.leading + widths.bottom + widths.trailing > 0 { border = Border(widths: widths, color: color) }
        }
        radius = number("radius", 0...999) ?? 0
        opacity = Double(number("opacity", 0...1) ?? 1)
        shadow = Int(number("shadow", 0...5) ?? 0)
        clip = s["clip"]?.bool == true
        scroll = switch s["scroll"]?.string { case "x": .horizontal; case "y": .vertical; case "both": [.horizontal, .vertical]; default: nil }
        if case .object(let a)? = s["absolute"] {
            func edge(_ key: String) -> CGFloat? { if case .number(let n)? = a[key], n.isFinite { min(max(CGFloat(n), -2_000), 2_000) } else { nil } }
            absolute = Absolute(top: edge("top"), left: edge("left"), right: edge("right"), bottom: edge("bottom"))
        }
        if case .object(let o)? = s["offset"] {
            func edge(_ key: String) -> CGFloat { if case .number(let n)? = o[key], n.isFinite { min(max(CGFloat(n), -2_000), 2_000) } else { 0 } }
            offset = CGSize(width: edge("left") - edge("right"), height: edge("top") - edge("bottom"))
        }
        motion = Self.motion(s)
    }

    private init() {}

    private static func motion(_ s: [String: JSONValue]) -> Motion {
        var motion = Motion()
        if case .object(let t)? = s["transition"] {
            for name in Motion.properties {
                guard case .object(let c)? = t[name], case .number(let ms)? = c["duration"], ms.isFinite else { continue }
                let delay = c["delay"].flatMap { if case .number(let d) = $0, d.isFinite { d } else { nil } } ?? 0
                // Short, as herdr's are: a long or late fade can't keep a field faint while it takes keys.
                motion.transitions[name] = .init(duration: min(max(ms, 0), Self.longestTransition) / 1_000,
                                                 delay: min(max(delay, 0), Self.longestTransition) / 1_000,
                                                 easing: c["easing"]?.string ?? "ease-out")
            }
        }
        if case .array(let loops)? = s["loop"] {
            for case .object(let l) in loops.prefix(Motion.properties.count) {
                guard let property = l["property"]?.string, Motion.properties.contains(property),
                      !motion.loops.contains(where: { $0.property == property }),
                      case .number(let from)? = l["from"], case .number(let to)? = l["to"], from.isFinite, to.isFinite else { continue }
                let range: ClosedRange<Double> = switch property {
                case "opacity": 0...1
                case "width", "height": 0...Double(FlexStyle.most)
                default: -2_000...2_000
                }
                // Never faster than 2.5 times a second, whatever swings: under the three flashes a second that can harm.
                let least: Double = 400
                let period = l["period"].flatMap { if case .number(let p) = $0, p.isFinite { p } else { nil } } ?? 1_000
                motion.loops.append(.init(property: property, from: min(max(from, range.lowerBound), range.upperBound),
                                          to: min(max(to, range.lowerBound), range.upperBound),
                                          period: min(max(period, least), 60_000) / 1_000, linear: l["easing"]?.string == "linear"))
            }
        }
        if case .number(let ms)? = s["spin"], ms.isFinite { motion.spin = min(max(ms, 100), 60_000) / 1_000 }
        return motion
    }

    /// The border's widths, nothing when there is none.
    var borderInsets: EdgeInsets { border?.widths ?? EdgeInsets() }

    /// Where the children start: the padding inside the edge.
    var insets: EdgeInsets {
        let b = borderInsets
        return EdgeInsets(top: padding.top + b.top, leading: padding.leading + b.leading,
                          bottom: padding.bottom + b.bottom, trailing: padding.trailing + b.trailing)
    }

    /// A box that scrolls, as the frame around its scroll area: its size and edge, one stretched child.
    var scrollFrame: FlexStyle {
        var frame = self
        frame.dir = .column
        frame.wrap = false
        frame.padding = EdgeInsets()
        frame.gapX = 0; frame.gapY = 0
        frame.items = .stretch
        frame.justify = .start
        return frame
    }

    /// What scrolls inside it: its children, its padding and gaps, no size or edge of its own.
    var scrollContent: FlexStyle {
        var content = FlexStyle()
        content.dir = dir; content.wrap = wrap; content.gapX = gapX; content.gapY = gapY; content.padding = padding
        content.items = items; content.justify = justify
        return content
    }

    /// The scroll area's place in its frame: all of it, and nothing of its content's least.
    static let scrollItem: FlexItem = {
        var item = FlexItem()
        item.grow = 1
        item.clips = true
        return item
    }()
}

/// A hover's or a press's change to a box.
struct FlexDelta {
    var bg: Color?
    var color: Color?
    var opacity: Double?
    var borderColor: Color?

    init?(_ value: JSONValue?) {
        guard case .object(let s)? = value else { return nil }
        bg = PartColor.color(s["bg"], as: .fill)
        color = PartColor.color(s["color"], as: .text)
        if case .number(let n)? = s["opacity"], n.isFinite { opacity = min(max(n, 0), 1) }
        borderColor = PartColor.color(s["borderColor"], as: .fill)
        if bg == nil, color == nil, opacity == nil, borderColor == nil { return nil }
    }
}
