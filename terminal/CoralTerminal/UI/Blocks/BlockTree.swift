import CoralKit
import CoralParts
import SwiftUI

/// A panel as data (P0.4, docs/36 §9.2; panels are built from blocks plus data sources): the named blocks it shows, in
/// order. Since P2.1 it
/// is a `PartNode` tree from `CoralParts`, the same plain JSON a Part's `view()` returns and the iPhone can draw: a
/// `stack` whose children are blocks from the catalog, each keyed by the id its panel opens or picks it by. A data
/// source makes one from what it reads; the panel draws each node with `BlockView` and keeps only its own frame around
/// them (a menu's rows, a field, a close button).
struct BlockTree: Equatable {
    /// The tree as it would cross XPC or the relay.
    private(set) var root = PartNode(PartPrimitive.stack.rawValue)

    init(nodes: [BlockNode] = []) {
        root.children = nodes.map(\.node)
    }

    /// The nodes, read back from the tree. A child that is no block this build knows is left out.
    var nodes: [BlockNode] { root.children.compactMap(BlockNode.init) }
    /// The nodes a person can pick (↑ ↓, a click, ↵), in order.
    var pickable: [BlockNode] { nodes.filter(\.pickable) }
    func node(_ id: String) -> BlockNode? { root.children.first { $0.key == id }.flatMap(BlockNode.init) }
}

/// One block in a tree, with the id its panel opens or picks it by. A source's own fixed nodes (a header, a hint) take
/// ids that start with "@", which no tab or entry id does, so `node(_:)` never mistakes a row for one.
struct BlockNode: Identifiable, Equatable {
    let id: String
    let value: BlockValue
    /// A row the panel lets you pick and open.
    var pickable = false

    init(id: String, value: BlockValue, pickable: Bool = false) {
        self.id = id
        self.value = value
        self.pickable = pickable
    }

    /// From a keyed node of the tree; nil when it has no key or isn't a block (or a value) the window draws.
    init?(_ node: PartNode) {
        guard let id = node.key, let value = BlockValue(node) else { return nil }
        self.init(id: id, value: value, pickable: node["pickable"]?.bool == true)
    }

    var node: PartNode {
        var node = value.node
        node.key = id
        if pickable { node.props["pickable"] = .bool(true) }
        return node
    }
}

/// What a node draws, typed: a catalog block (`CoralBlock`) and its inputs, or `loading`, the system spinner. It is
/// how the window writes and reads a `PartNode`; every value here is plain text, numbers and flags, and what a block
/// draws from them (syntax colors, a Markdown file's blocks) is made on this side (`BlockDerived`). The banner isn't
/// one yet (its answers are buttons, which a tree will name as actions once a panel needs it), and a stat here has no
/// dot.
enum BlockValue: Equatable {
    case header(title: String, count: Int?)
    case stat(value: Int, label: String)
    case listRow(value: String, label: String, note: String?)
    case agentRow(kind: AgentKind, status: AgentStatus, name: String, place: String?, placeColor: RGB?, line: String)
    case code(CodeContent)
    /// A file's text and the language its extension names; nil draws it plain.
    case codeFile(text: String, language: String?)
    case codeRow(language: String, line: String, place: String, strong: Bool)
    /// A Markdown file's text.
    case markdown(text: String)
    case note(text: String, style: NoteBlock.Style, numeric: Bool)
    case keyHints([KeyHintsBlock.Hint])
    case emptyState(title: String, line: String?, compact: Bool)
    /// A project's dot and name over its rows.
    case projectTitle(name: String, color: RGB?)
    /// P3.10 (Figma B3): an agent as a card, a headline, a row with its place.
    case statusCard(kind: AgentKind, status: AgentStatus, name: String, place: String?, line: String)
    case headline(title: String, kicker: String?, byline: String?, status: AgentStatus?, lead: Bool)
    case rankedRow(rank: Int, name: String, kind: AgentKind?, line: String?, value: String?, status: AgentStatus?)
    /// Still being read: the system spinner, small, centered. A primitive, not a block.
    case loading

    /// The catalog block it draws with; nil for the spinner.
    var block: CoralBlock? {
        switch self {
        case .header: .header
        case .stat: .stat
        case .listRow: .listRow
        case .agentRow: .agentRow
        case .code: .code
        case .codeFile: .codeFile
        case .codeRow: .codeRow
        case .markdown: .markdown
        case .note: .note
        case .keyHints: .keyHints
        case .emptyState: .emptyState
        case .projectTitle: .projectTitle
        case .statusCard: .statusCard
        case .headline: .headline
        case .rankedRow: .rankedRow
        case .loading: nil
        }
    }

    // MARK: As a node

    /// The node a Part would return for the same thing: the block's name and its inputs (`CoralBlocks`). Inputs left
    /// out are the ones that are nil or false.
    var node: PartNode {
        guard let block else { return PartNode(PartPrimitive.loading.rawValue) }
        var props: [String: JSONValue] = [:]
        func set(_ name: String, _ value: String?) { if let value { props[name] = .string(value) } }
        func flag(_ name: String, _ value: Bool) { if value { props[name] = .bool(true) } }
        switch self {
        case .header(let title, let count):
            set("title", title)
            if let count { props["count"] = .number(Double(count)) }
        case .stat(let value, let label):
            props["value"] = .number(Double(value))
            set("label", label)
        case .listRow(let value, let label, let note):
            set("value", value)
            set("label", label)
            set("note", note)
        case .agentRow(let kind, let status, let name, let place, let placeColor, let line):
            set("agent", kind.rawValue)
            set("status", status.rawValue)
            set("name", name)
            set("place", place)
            set("placeColor", placeColor?.hexText)
            set("line", line)
        case .code(let code):
            BlockDerived.remember(code)
            set("text", code.text)
            set("info", code.info)
        case .codeFile(let text, let language):
            set("text", text)
            set("language", language)
        case .codeRow(let language, let line, let place, let strong):
            set("language", language)
            set("line", line)
            set("place", place)
            flag("strong", strong)
        case .markdown(let text):
            set("text", text)
        case .note(let text, let style, let numeric):
            set("text", text)
            set("style", style == .small ? "small" : "body")
            flag("numeric", numeric)
        case .keyHints(let hints):
            props["hints"] = .array(hints.map { .object(["key": .string($0.key), "label": .string($0.label)]) })
        case .emptyState(let title, let line, let compact):
            set("title", title)
            set("line", line)
            flag("compact", compact)
        case .projectTitle(let name, let color):
            set("name", name)
            set("placeColor", color?.hexText)
        case .statusCard(let kind, let status, let name, let place, let line):
            set("agent", kind.rawValue)
            set("status", status.rawValue)
            set("name", name)
            set("place", place)
            set("line", line)
        case .headline(let title, let kicker, let byline, let status, let lead):
            set("title", title)
            set("kicker", kicker)
            set("byline", byline)
            set("status", status?.rawValue)
            flag("lead", lead)
        case .rankedRow(let rank, let name, let kind, let line, let value, let status):
            props["rank"] = .number(Double(rank))
            set("name", name)
            set("agent", kind?.rawValue)
            set("line", line)
            set("value", value)
            set("status", status?.rawValue)
        case .loading:
            break
        }
        return PartNode(block.name, props: props)
    }

    /// From a node; nil when its type is no block the window draws or an input it needs is missing or of another type.
    init?(_ node: PartNode) {
        if node.type == PartPrimitive.loading.rawValue {
            self = .loading
            return
        }
        guard let block = CoralBlock.allCases.first(where: { $0.name == node.type }) else { return nil }
        func text(_ name: String) -> String? { node[name]?.string }
        func flag(_ name: String) -> Bool { node[name]?.bool == true }
        func whole(_ name: String) -> Int? {
            guard case .number(let n)? = node[name], n == n.rounded(), abs(n) < 1e15 else { return nil }
            return Int(n)
        }
        switch block {
        case .header:
            guard let title = text("title") else { return nil }
            self = .header(title: title, count: whole("count"))
        case .stat:
            guard let value = whole("value"), let label = text("label") else { return nil }
            self = .stat(value: value, label: label)
        case .listRow:
            guard let value = text("value"), let label = text("label") else { return nil }
            self = .listRow(value: value, label: label, note: text("note"))
        case .agentRow:
            guard let kind = text("agent").flatMap(AgentKind.init), let status = text("status").flatMap(AgentStatus.init),
                  let name = text("name"), let line = text("line") else { return nil }
            self = .agentRow(kind: kind, status: status, name: name, place: text("place"),
                             placeColor: text("placeColor").flatMap(RGB.init(hexText:)), line: line)
        case .code:
            guard let code = text("text") else { return nil }
            self = .code(BlockDerived.code(code, info: text("info")))
        case .codeFile:
            guard let file = text("text") else { return nil }
            self = .codeFile(text: file, language: text("language"))
        case .codeRow:
            guard let language = text("language"), let line = text("line"), let place = text("place") else { return nil }
            self = .codeRow(language: language, line: line, place: place, strong: flag("strong"))
        case .markdown:
            guard let file = text("text") else { return nil }
            self = .markdown(text: file)
        case .note:
            guard let note = text("text") else { return nil }
            self = .note(text: note, style: text("style") == "small" ? .small : .body, numeric: flag("numeric"))
        case .keyHints:
            guard let hints = node["hints"]?.array else { return nil }
            self = .keyHints(hints.compactMap { hint in
                guard let key = hint["key"]?.string, let label = hint["label"]?.string else { return nil }
                return KeyHintsBlock.Hint(key: key, label: label)
            })
        case .emptyState:
            guard let title = text("title") else { return nil }
            self = .emptyState(title: title, line: text("line"), compact: flag("compact"))
        case .banner, .menuRow, .filterChip, .smallButton, .stripTabs, .stripButton:
            return nil
        case .projectTitle:
            guard let name = text("name") else { return nil }
            self = .projectTitle(name: name, color: text("placeColor").flatMap(RGB.init(hexText:)))
        case .statusCard:
            guard let kind = text("agent").flatMap(AgentKind.init), let status = text("status").flatMap(AgentStatus.init),
                  let name = text("name"), let line = text("line") else { return nil }
            self = .statusCard(kind: kind, status: status, name: name, place: text("place"), line: line)
        case .headline:
            guard let title = text("title") else { return nil }
            self = .headline(title: title, kicker: text("kicker"), byline: text("byline"),
                             status: text("status").flatMap(AgentStatus.init), lead: flag("lead"))
        case .rankedRow:
            // Any number the check passes is a rank: rounded to a whole place.
            guard case .number(let place)? = node["rank"], place.isFinite, abs(place) < 1e9, let name = text("name") else { return nil }
            let rank = Int(place.rounded())
            // The value is the mod's own: a number (in whole figures when it is one) or a short word.
            let value: String? = switch node["value"] {
            case .string(let word)?: word
            case .number(let n)? where n.isFinite: n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
            default: nil
            }
            self = .rankedRow(rank: rank, name: name, kind: text("agent").flatMap(AgentKind.init), line: text("line"),
                              value: value, status: text("status").flatMap(AgentStatus.init))
        }
    }
}

extension RGB {
    /// "#RRGGBB", as a tree carries a color.
    var hexText: String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    init?(hexText: String) {
        guard hexText.count == 7, hexText.hasPrefix("#"), let hex = UInt32(hexText.dropFirst(), radix: 16) else { return nil }
        self.init(hex: hex)
    }
}

/// Draws one node with its block.
struct BlockView: View {
    let value: BlockValue

    init(_ value: BlockValue) {
        self.value = value
    }

    var body: some View {
        switch value {
        case .header(let title, let count):
            HeaderBlock(title: title, count: count)
        case .stat(let value, let label):
            StatBlock(value: value, label: label)
        case .listRow(let value, let label, let note):
            ListRowBlock(value: value, label: label, note: note)
        case .agentRow(let kind, let status, let name, let place, let placeColor, let line):
            AgentRowBlock(kind: kind, status: status, name: name, place: place,
                          placeColor: placeColor.map { Color(rgb: $0) }, line: line)
        case .code(let code):
            CodeBlock(code: code)
        case .codeFile(let text, let language):
            CodeFileBlock(lines: BlockDerived.lines(text, language: language))
        case .codeRow(let language, let line, let place, let strong):
            CodeRowBlock(language: language, line: line, place: place, strong: strong)
        case .markdown(let text):
            MarkdownBlock(blocks: BlockDerived.markdown(text))
        case .note(let text, let style, let numeric):
            NoteBlock(text: text, style: style, numeric: numeric)
        case .keyHints(let hints):
            KeyHintsBlock(hints: hints)
        case .emptyState(let title, let line, let compact):
            EmptyStateBlock(title: title, line: line, compact: compact)
        case .projectTitle(let name, let color):
            ProjectTitleBlock(name: name, color: color.map { Color(rgb: $0) })
        case .statusCard(let kind, let status, let name, let place, let line):
            StatusCardBlock(kind: kind, status: status, name: name, place: place, line: line)
        case .headline(let title, let kicker, let byline, let status, let lead):
            HeadlineBlock(title: title, kicker: kicker, byline: byline, status: status, lead: lead)
        case .rankedRow(let rank, let name, let kind, let line, let value, let status):
            RankedRowBlock(rank: rank, name: name, kind: kind, line: line, value: value, status: status)
        case .loading:
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
