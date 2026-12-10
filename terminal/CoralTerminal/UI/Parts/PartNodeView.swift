import CoralKit
import CoralParts
import SwiftUI

/// Draws one node of a Part's tree, and through it everything under it (P2.3, docs/36 §9): a primitive with Coral's
/// tokens, or one of the catalog's blocks with the view the window itself uses. Everything here is plain values in,
/// native views out; what a person does goes to the host as a `PartSignal`.
///
/// A `sheet` takes no room where it stands in the tree: `PartSurface` draws the first one over the Part's area
/// (`PartSheetLayer`). `PartNotes.undrawn` lists what a tree asks for that isn't drawn.
struct PartNodeView: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partFieldsTakeKeys) private var fieldsTakeKeys

    var body: some View {
        content
            // A field drawn faint, blurred, placed over others or moving can't take keys or a paste (K13 review).
            .environment(\.partFieldsTakeKeys, fieldsTakeKeys && !PartFieldGuard.hides(node))
    }

    @ViewBuilder private var content: some View {
        // A node that draws nothing is no view at all: no room taken, nothing for VoiceOver to land on.
        if Self.draws(node, hasPicture: { host?.picture($0) != nil }) {
            if node.isBlock {
                PartBlockView(node: node).modifier(PartBox(node: node))
            } else if let primitive = PartPrimitive(rawValue: node.type) {
                switch primitive {
                case .shape, .gradient:
                    PartPaint(node: node, gradient: primitive == .gradient).modifier(PartBox(node: node, paints: false))
                default:
                    PartPrimitiveView(node: node, primitive: primitive).modifier(PartBox(node: node))
                }
            }
        }
    }

    /// Whether this build draws the node: a primitive that isn't held, a picture the host has, a catalog block with
    /// its inputs, or a block this build lacks (its children show).
    static func draws(_ node: PartNode, hasPicture: (String) -> Bool) -> Bool {
        if node.isBlock {
            // Coral's own tab strip's blocks are drawn by the strip itself (`TabStrip.pieces`), never as a node: here
            // they are nothing, with no room, no box and nothing for VoiceOver.
            guard !TabStripPiece.blockNames.contains(node.type) else { return false }
            return BlockValue(node) != nil || (node.type == CoralBlock.banner.name && node.text("title") != nil)
                || PartBlockView.control(node) != nil || CoralBlocks.catalog.block(node.type) == nil
        }
        guard let primitive = PartPrimitive(rawValue: node.type), !PartNotes.held.contains(node.type), primitive != .sheet, primitive != .chip else { return false }
        return primitive != .image || hasPicture(node.text("src") ?? "")
    }
}

/// A node's children, each with its identity across draws and the way it comes and goes.
struct PartChildren: View {
    let node: PartNode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partFieldsTakeKeys) private var fieldsTakeKeys

    var body: some View {
        let children = PartChild.children(of: node)
        // In a layer every child but the last may have another drawn over it: no field under one takes keys.
        let covered = node.type == PartPrimitive.layer.rawValue ? Set(children.dropLast().map(\.id)) : []
        ForEach(children) { child in
            if child.node.type == PartPrimitive.spacer.rawValue {
                // A spacer is a bare `Spacer`, so the stack it is in sees one: it takes what is left after its siblings,
                // along that stack only. Wrapped in a node's view it was offered a share first and grew both ways (V1.5:
                // a "title, spacer, counts" row in a growing stack took half the pane). A spacer has `size` only.
                Spacer(minLength: child.node.number("size", in: 0...4_000) ?? 0)
                    .transition(PartMotion.transition(child.node, reduceMotion: reduceMotion))
            } else {
                PartNodeView(node: child.node)
                    .environment(\.partFieldsTakeKeys, fieldsTakeKeys && !covered.contains(child.id))
                    .transition(PartMotion.transition(child.node, reduceMotion: reduceMotion))
            }
        }
    }
}

private struct PartPrimitiveView: View {
    let node: PartNode
    let primitive: PartPrimitive

    var body: some View {
        switch primitive {
        case .stack:
            if PartReorderList.applies(to: node) {
                PartReorderList(node: node)
            } else {
                VStack(alignment: node.horizontalAlignment, spacing: node.gap) { PartChildren(node: node) }
                    .modifier(PartGroup(node: node))
            }
        case .row:
            HStack(alignment: node.verticalAlignment, spacing: node.gap) { PartChildren(node: node) }
                .modifier(PartGroup(node: node))
        case .grid:
            let columns = Int(node.number("columns", in: 1...12) ?? 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: node.gap, alignment: .topLeading), count: columns),
                      alignment: .leading, spacing: node.gap) { PartChildren(node: node) }
                .modifier(PartGroup(node: node))
        case .layer:
            ZStack(alignment: Alignment(horizontal: node.horizontalAlignment, vertical: .center)) { PartChildren(node: node) }
                .modifier(PartGroup(node: node))
        case .scroll:
            if node.text("axis") == "horizontal" {
                ScrollView(.horizontal) {
                    HStack(alignment: node.verticalAlignment, spacing: node.gap) { PartChildren(node: node) }
                }
                .modifier(PartGroup(node: node))
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: node.horizontalAlignment, spacing: node.gap) { PartChildren(node: node) }
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: node.horizontalAlignment, vertical: .top))
                }
                .modifier(PartGroup(node: node))
            }
        case .text:
            PartText(node: node)
        case .box:
            PartFlexBox(node: node)
        case .image:
            PartImage(node: node)
        case .button:
            PartButton(node: node)
        case .toggle:
            PartToggle(node: node)
        case .input:
            PartInput(node: node)
        case .select:
            PartSelect(node: node)
        case .divider:
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
        case .spacer:
            Spacer(minLength: node.number("size", in: 0...4_000) ?? 0)
        case .loading:
            ProgressView().controlSize(.small).accessibilityLabel(node.props["label"] == nil ? "Loading" : node.label("label"))
        case .canvas:
            PartCanvas(node: node)
        case .loop:
            PartLoop(node: node)
        case .editor:
            PartEditor(node: node)
        case .shape, .gradient, .sheet, .chip:
            // Shapes and gradients are `PartPaint`; a sheet is drawn over the area by `PartSurface`, and a chip in
            // the top bar by its slot (`YoursChip`).
            EmptyView()
        }
    }
}

/// A container with a `label` is one thing to VoiceOver, with its children inside ("PR 12, group").
struct PartGroup: ViewModifier {
    let node: PartNode

    func body(content: Content) -> some View {
        let label = node.label("label")
        if !label.isEmpty {
            content.accessibilityElement(children: .contain).accessibilityLabel(label)
        } else {
            content
        }
    }
}

struct PartText: View {
    let node: PartNode
    /// The look of the layout around the view (L7): its `ui_font` is the font of a view's words.
    @Environment(\.look) private var look
    @Environment(\.partRunsFrames) private var runsFrames
    /// A herdr box's hover or pressed text color over its words (P8.9).
    @Environment(\.partFlexColor) private var flexColor

    var body: some View {
        // Past the tree's limit a text with frames is plain text: no timeline is built for it.
        if runsFrames, let frames = PartFramesModel(node) {
            PartFramesText(node: node, model: frames)
        } else {
            Self.styled(Text(String((node.text("text") ?? "").prefix(PartLimits.text))), node: node, family: look?.uiFont, over: flexColor)
        }
    }

    /// A text's words with the node's look: its style, size, weight, color, lines and alignment.
    /// `over`: a herdr box's hover or pressed color, over the words' own (P8.9).
    static func styled(_ text: Text, node: PartNode, family: String?, over: Color? = nil) -> some View {
        let style = PartTextStyle.of(node)
        return text
            .font(PartTextStyle.font(node, family: family))
            .foregroundStyle(over ?? PartColor.color(node["color"], as: .text) ?? style.color)
            .lineLimit(node.number("lines", in: 1...200).map { Int($0) })
            .multilineTextAlignment(alignment(node))
            .modifier(PartLineHeight(extra: PartTextStyle.lineExtra(node)))
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .accessibilityAddTraits(style == .title || style == .section ? .isHeader : [])
    }

    private static func alignment(_ node: PartNode) -> TextAlignment {
        switch node.text("align") {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
    }
}

/// herdr's line height (P8.9 S2): the room between lines, and half of it above the first and below the last, as gpui
/// centers a line in its height.
private struct PartLineHeight: ViewModifier {
    let extra: CGFloat?
    func body(content: Content) -> some View {
        // Never less than the font's own: a line drawn outside its room could lie over something else.
        if let extra, extra > 0 { content.lineSpacing(extra).padding(.vertical, extra / 2) } else { content }
    }
}

private struct PartButton: View {
    let node: PartNode
    @Environment(\.partHost) private var host

    var body: some View {
        let label = node.label("label")
        CTButton(label, style: style) {
            if let signal = node.signal("onPress") { host?.activate(signal, .press) }
        }
        .disabled(node.flag("disabled"))
        .opacity(node.flag("disabled") ? 0.45 : 1)
        .accessibilityLabel(label.isEmpty ? "Button" : label)
    }

    private var style: CTButton.Style {
        switch node.text("style") {
        case "primary": .primary
        case "accent": .coral
        case "destructive": .destructive
        default: .standard
        }
    }
}

/// A switch, 26 by 16, coral when on, with its label beside it. The Part holds its value: a click says the new one
/// (`onChange`, `{ value }`), and the switch moves when the next tree says so.
private struct PartToggle: View {
    let node: PartNode
    @Environment(\.partHost) private var host

    var body: some View {
        let on = node.flag("value")
        let label = node.label("label")
        Button {
            if let signal = node.signal("onChange", payload: node.change(.bool(!on))) { host?.activate(signal, .press) }
        } label: {
            HStack(spacing: 8) {
                Capsule()
                    .fill(on ? Theme.coral : Theme.overlay(0.2))
                    .frame(width: 26, height: 16)
                    .overlay {
                        Circle()
                            .fill(Theme.knob)
                            .frame(width: 12, height: 12)
                            .shadow(color: Theme.knobShadow, radius: 1, y: 0.5)
                            .offset(x: on ? 5 : -5)
                    }
                if !label.isEmpty {
                    Text(label).font(TypeScale.body).foregroundStyle(Theme.textPrimary)
                }
            }
            .frame(minHeight: 28)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(node.flag("disabled"))
        .opacity(node.flag("disabled") ? 0.45 : 1)
        .animation(Motion.standard, value: on)
        .accessibilityLabel(label.isEmpty ? "Switch" : label)
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A text field. The native control holds what is typed, so typing never waits for the Part (§8.2); each change is
/// told to the Part (`onChange`, `{ value }`), Return too (`onSubmit`). The tree's `value` replaces the text only
/// when the Part set it to something the field didn't just say (clearing it after a submit), never when it is an
/// older draw catching up with the typing.
/// A field's look: Coral's own, or herdr's unstyled one (`plain`, P8.9 S2: the words in the mod's size, family and
/// color, no fill, no edge, no room around them; the box around it draws what the mod drew).
private struct PartFieldLook: ViewModifier {
    let node: PartNode
    let focused: Bool

    /// herdr's unstyled look, only for words that can be seen and that aren't one of Coral's asks; else Coral's own.
    static func plain(_ node: PartNode) -> Bool {
        node.flag("plain") && ["value", "placeholder", "label"].allSatisfy { PartCheck.trustWord(in: node.text($0)) == nil }
    }

    /// A plain field's words: a text token, or a color nearly opaque (S2's security review: never see-through).
    static func ink(_ node: PartNode) -> Color {
        guard let said = node.text("color") else { return Theme.textPrimary }
        if ["text", "textStrong", "textMuted", "accent"].contains(said) { return PartColor.color(node["color"], as: .text) ?? Theme.textPrimary }
        guard let color = PartColor.raw(said), let rgb = NSColor(color).usingColorSpace(.sRGB), rgb.alphaComponent >= 0.9 else {
            return Theme.textPrimary
        }
        return color
    }

    func body(content: Content) -> some View {
        if Self.plain(node) {
            content
                .font(PartTextStyle.font(node))
                .foregroundStyle(Self.ink(node))
                // Coral's own edge while it has the keyboard, so typing always goes into a field a person can see.
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(focused ? Theme.coralHairline : .clear, lineWidth: 1).padding(-3))
        } else {
            content
                .font(node.text("font") == "mono" ? TypeScale.mono(13) : TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
                .animation(Motion.hover, value: focused)
        }
    }
}

private struct PartInput: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @State private var text = ""
    /// What the field told the Part and hasn't seen come back yet.
    @State private var said: [String] = []
    @FocusState private var focused: Bool
    @Environment(\.partFieldFocus) private var fieldFocus
    @Environment(\.partFieldsTakeKeys) private var takesKeys
    @Environment(\.partClip) private var clip
    /// Where it stands in the area: enough of it must show through the boxes around it (`PartFieldGuard.seen`).
    @State private var frame: CGRect?

    private var seen: Bool { frame.map { PartFieldGuard.seen($0, through: clip) } ?? true }

    private static let limit = 10_000

    /// The tree's own value, no longer than the field lets a person type.
    private var value: String { String((node.text("value") ?? "").prefix(Self.limit)) }

    @Environment(\.partDrawsStill) private var drawsStill

    var body: some View {
        let label = node.label("label")
        if drawsStill {
            Text(value.isEmpty ? node.label("placeholder") : value)
                .foregroundStyle(value.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(PartFieldLook(node: node, focused: false))
        } else {
            field(label)
        }
    }

    private func field(_ label: String) -> some View {
        TextField(node.props["placeholder"] == nil ? label : node.label("placeholder"), text: $text)
            .textFieldStyle(.plain)
            .modifier(PartFieldLook(node: node, focused: focused))
            .focused($focused)
            .onChange(of: focused) { _, has in fieldFocus?.has = has }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PartSurface.space)) } action: { frame = $0 }
            // Hidden in any way the guard knows: no keys, no paste (K13 review).
            .disabled(node.flag("disabled") || !takesKeys || !seen)
            .accessibilityLabel(label.isEmpty ? "Text field" : label)
            .onAppear { text = value }
            .onChange(of: text) { _, new in
                // Not the tree's own value just taken up, and not said already.
                guard !(said.isEmpty && new == value), said.last != new else { return }
                if new.count > Self.limit {
                    text = String(new.prefix(Self.limit))
                    return
                }
                said.append(new)
                if said.count > 32 { said.removeFirst(said.count - 32) }
                if let signal = node.signal("onChange", payload: node.change(.string(new))) { host?.send(signal) }
            }
            .onChange(of: value) { _, value in
                if let echo = said.firstIndex(of: value) {
                    said.removeSubrange(...echo)
                } else if value != text {
                    said = []
                    text = value
                }
            }
            .onSubmit {
                if let signal = node.signal("onSubmit", payload: node.change(.string(text))) { host?.activate(signal, .submit) }
            }
    }
}

/// A menu of choices: `options` as words, or `{ value, label }`. The Part holds which one is picked.
private struct PartSelect: View {
    let node: PartNode
    @Environment(\.partHost) private var host

    private struct Option: Identifiable {
        let id: String
        let label: String
    }

    private var options: [Option] {
        var seen: Set<String> = []
        return (node["options"]?.array ?? []).prefix(200).compactMap { option -> Option? in
            guard let value = option.string ?? option["value"]?.string, value.utf8.count <= PartLimits.other else { return nil }
            // A value named twice is one choice.
            guard seen.insert(value).inserted else { return nil }
            return Option(id: value, label: String((option["label"]?.string ?? value).prefix(PartLimits.label)))
        }
    }

    var body: some View {
        let label = node.label("label")
        Picker(label, selection: Binding(
            get: { node.text("value") ?? "" },
            set: { new in
                if let signal = node.signal("onChange", payload: node.change(.string(new))) { host?.activate(signal, .press) }
            })) {
            ForEach(options) { Text($0.label).tag($0.id) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .disabled(node.flag("disabled"))
        .accessibilityLabel(label.isEmpty ? "Choice" : label)
    }
}

/// One of the catalog's blocks, drawn by the view the window uses for it. A banner's children are its answers. A
/// block this build doesn't have (`coral/list`, a newer one) draws its children in a stack, so what is inside still
/// shows; a Coral block without its inputs draws nothing (`PartNotes` says which).
private struct PartBlockView: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partRowList) private var rowList

    var body: some View {
        if let control = Self.control(node) {
            switch control {
            case .menuRow:
                // In a list of Coral's own the lit row is Coral's to say, by key; anywhere else the node's own.
                MenuRowBlock(selected: rowList.map { node.key != nil && node.key == $0.selected } ?? node.flag("selected"),
                             action: press, hovered: hovered) {
                    HStack(spacing: node.gap) { PartChildren(node: node) }
                }
                .modifier(PartRowLabel(label: node.label("label")))
                // The list around it scrolls a lit row into view by its key.
                .modifier(PartRowID(key: node.key))
            case .filterChip:
                FilterChipBlock(title: node.label("label"), on: node.flag("on"), tip: node.text("tip").map { String($0.prefix(PartLimits.label)) },
                                action: press)
                    .accessibilityLabel(node.label("label"))
            default:
                SmallButtonBlock(title: node.label("label"), tip: node.text("tip").map { String($0.prefix(PartLimits.label)) }, action: press)
                    .accessibilityLabel(node.label("label"))
            }
        } else if node.type == CoralBlock.header.name, !node.children.isEmpty, let title = node.text("title") {
            // A header's children sit on its right, where a panel of Coral's has its own control (the Servers filter).
            HeaderBlock(title: title) {
                HStack(spacing: 6) {
                    if case .header(_, let count?)? = BlockValue(node) { NeedsPill(count: count) }
                    PartChildren(node: node)
                }
            }
        } else if let value = BlockValue(node) {
            BlockView(value)
        } else if node.type == CoralBlock.banner.name, let title = node.text("title") {
            BannerBlock(tint: Theme.needs, title: title, line: node.text("line") ?? "") {
                HStack(spacing: 6) { PartChildren(node: node) }
            }
        } else if CoralBlocks.catalog.block(node.type) == nil {
            VStack(alignment: .leading, spacing: node.number("gap", in: 0...200) ?? 0) { PartChildren(node: node) }
        }
    }
}

extension PartBlockView {
    /// The block a person presses that this node draws, when it has its inputs; nil for any other node.
    static func control(_ node: PartNode) -> CoralBlock? {
        guard let block = CoralBlock.controls.first(where: { $0.name == node.type }),
              CoralBlocks.catalog.block(node.type)?.problems(withPanelNode: node.plain).isEmpty == true else { return nil }
        return block
    }

    private func press() {
        if let signal = node.signal("onPress") { host?.activate(signal, .press) }
    }

    /// Only a list of Coral's own follows the pointer over its rows (`partRowList`), by the row's key.
    private var hovered: (() -> Void)? {
        guard let rowList, let key = node.key else { return nil }
        return { rowList.hover(key) }
    }
}

/// A row with a `label` is one thing to VoiceOver, its buttons inside it.
private struct PartRowLabel: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        if label.isEmpty { content } else { content.accessibilityElement(children: .contain).accessibilityLabel(label) }
    }
}

/// A row's identity for the list scrolling to it, only when it has a key.
private struct PartRowID: ViewModifier {
    let key: String?

    func body(content: Content) -> some View {
        if let key { content.id(key) } else { content }
    }
}

/// A list of Coral's own drawn from a file (Running servers, P4.6): which `coral/menu-row` is lit, by key, from Coral's
/// own state, and what the pointer moving over a row does (makes it the selection, as over Coral's own rows).
struct PartRowList {
    let selected: String?
    let hover: (String) -> Void
}

extension EnvironmentValues {
    /// Set by a list of Coral's own drawn from a file. Nil everywhere else: a row is lit by its own `selected`.
    @Entry var partRowList: PartRowList? = nil
}
