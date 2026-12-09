import CoralKit
import Foundation

/// One node of what a Part draws (docs/36 §8.2, §9): a primitive (`stack`, `text`) or a block (`coral/list`,
/// `you/pr-card`), its plain values and its children. Nothing in it is code: a button's handler is an action by name
/// (`PartAction`), so the same tree crosses XPC from the runner, is drawn natively by the Mac, and travels to the
/// iPhone (§18).
public struct PartNode: Equatable, Sendable, Codable {
    /// `stack`, or `author/name` for a block.
    public var type: String
    /// Tells this node from its siblings across draws, so a list keeps each row's state when rows move. Optional:
    /// without one a node is matched by its type and place.
    public var key: String?
    public var props: [String: JSONValue]
    public var children: [PartNode]

    public init(_ type: String, key: String? = nil, props: [String: JSONValue] = [:], children: [PartNode] = []) {
        self.type = type
        self.key = key
        self.props = props
        self.children = children
    }

    public var isBlock: Bool { type.contains("/") }

    /// This node and everything under it.
    public var count: Int { children.reduce(1) { $0 + $1.count } }

    public subscript(prop: String) -> JSONValue? { props[prop] }

    /// The first node with this key, this one included, in tree order.
    public func node(key: String) -> PartNode? {
        if self.key == key { return self }
        for child in children {
            if let found = child.node(key: key) { return found }
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case type, key, props, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        props = try c.decodeIfPresent([String: JSONValue].self, forKey: .props) ?? [:]
        children = try c.decodeIfPresent([PartNode].self, forKey: .children) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(key, forKey: .key)
        if !props.isEmpty { try c.encode(props, forKey: .props) }
        if !children.isEmpty { try c.encode(children, forKey: .children) }
    }
}

/// What a button, a menu item or a row does when used: a named action and its values (docs/36 §6, §8.2), or an event
/// handed back to the Part's own `onEvent`. Plain data, checked against the Part's powers by the host when it fires.
public struct PartAction: Equatable, Sendable {
    public var action: String
    public var args: [String: JSONValue]

    public init(_ action: String, args: [String: JSONValue] = [:]) {
        self.action = action
        self.args = args
    }

    /// From a prop: `{ "action": "url.open", "args": { … } }`.
    public init?(_ value: JSONValue?) {
        guard case .object(let object)? = value, let action = object["action"]?.string, !action.isEmpty else { return nil }
        self.action = action
        if case .object(let args)? = object["args"] { self.args = args } else { self.args = [:] }
    }

    public var value: JSONValue {
        args.isEmpty ? .object(["action": .string(action)]) : .object(["action": .string(action), "args": .object(args)])
    }

    /// What a press with a list of actions sends (`action: [{ action, args }, …]`, docs/39 section 1.1): one action of
    /// this name whose `list` holds them, run in order by the host, its layout changes as one.
    public static let listName = "actions"
    /// The most a list may hold.
    public static let listLimit = 8

    /// From a prop holding a list: 1 to `listLimit` actions, each `{ action, args? }` with a name, none itself a list.
    /// Nil for anything else, so a list that is not one runs nothing.
    public static func list(_ value: JSONValue?) -> PartAction? {
        guard case .array(let items)? = value else { return nil }
        let action = PartAction(listName, args: ["list": .array(items)])
        return action.listProblem == nil ? action : nil
    }

    /// What a press with `action: [ … ]` sends, a list that is not one included, so the host says why it ran nothing
    /// (`listProblem`). Nil when the prop holds no list.
    public static func pressed(list value: JSONValue?) -> PartAction? {
        guard case .array(let items)? = value else { return nil }
        return PartAction(listName, args: ["list": .array(items)])
    }

    /// Why this is not a list of actions that may run; nil when it is one, or no list at all.
    public var listProblem: String? {
        guard action == Self.listName else { return nil }
        guard case .array(let items)? = args["list"] else { return "a list of actions is an array of { action, args }" }
        guard (1...Self.listLimit).contains(items.count) else { return "a list holds 1 to \(Self.listLimit) actions, not \(items.count)" }
        for (i, item) in items.enumerated() {
            guard let one = PartAction(item) else { return "item \(i + 1) of the list is not { action, args }" }
            if one.action == Self.listName { return "item \(i + 1) of the list is a list" }
        }
        return nil
    }

    /// The actions a list holds (`list(_:)`), in order; nil when this is no list.
    public var listed: [PartAction]? {
        guard action == Self.listName, listProblem == nil, case .array(let items)? = args["list"] else { return nil }
        let actions = items.compactMap(PartAction.init)
        return actions.count == items.count ? actions : nil
    }
}

/// The primitives of the free-drawing layer (docs/36 §9.1). A node whose type is neither one of these nor a block name
/// is drawn as nothing, and the check says so.
public enum PartPrimitive: String, CaseIterable, Sendable {
    case stack, row, grid, layer, scroll, text, image, shape, gradient, button, toggle, input, select, divider, spacer
    case sheet, canvas, loop
    /// What the view's chip in the top bar says while it sits there (docs/36 §10.2 `topbar`). Takes no room in the tree.
    case chip
    /// Still being read: the system spinner.
    case loading
    /// An editable code box (K13, docs/39 section 15): holds its own text while typing, tells the mod in pauses.
    case editor
    /// herdr's element (P8.9, docs/36 §17.8): a flex box with herdr's style read into plain values, a hover and a pressed
    /// style, and a press. Made only by a herdr mod's entry (`HerdrMod.entry`), so it is not among `allCases`, the
    /// primitives a mod's author writes with (the guide, `coral/primitives`).
    case box

    /// The primitives a mod's author writes with. Every case but `box`.
    public static let allCases: [PartPrimitive] = [
        .stack, .row, .grid, .layer, .scroll, .text, .image, .shape, .gradient, .button, .toggle, .input, .select, .divider,
        .spacer, .sheet, .canvas, .loop, .chip, .loading, .editor,
    ]
}

/// The limits a tree from a Part is held to (docs/36 §8.3). The runner is sandboxed but its output is not trusted.
public struct PartTreeLimits: Equatable, Sendable {
    public var nodes = 2_000
    public var depth = 64
    /// Room for one whole file as text (the file pane shows up to 2 MB) once JSON has escaped it.
    public var bytes = 6 * 1024 * 1024
    /// Values in the JSON altogether, props included. The node limit doesn't see inside props, and a prop holding
    /// two million small values costs seconds and a gigabyte to decode.
    public var values = 100_000

    public init() {}
}

public enum PartTree {
    /// What a cut tree ends with, so the person sees that something is missing.
    public static let cutType = "coral/cut"

    public struct TooDeep: Error, Equatable {}
    public struct TooLarge: Error, Equatable {}

    /// A tree from its JSON bytes. Refuses bytes over the limit and nesting past the depth limit; a tree with too many
    /// nodes is cut (`cut(_:to:)`), not refused, so one long list doesn't blank the Part.
    public static func read(_ data: Data, limits: PartTreeLimits = PartTreeLimits()) throws -> PartNode {
        guard data.count <= limits.bytes else { throw TooLarge() }
        try guardNesting(data, limits: limits)
        let node = try JSONDecoder().decode(PartNode.self, from: data)
        guard depth(of: node) <= limits.depth else { throw TooDeep() }
        return cut(node, to: limits.nodes)
    }

    /// Checked on the bytes, before any decoder recurses into them. UTF-8 only: a NUL byte means UTF-16 or UTF-32,
    /// which the decoder would read and the scan below would not. Each level of the tree is two levels of JSON (the
    /// node and its children), with a little room for values inside props.
    static func guardNesting(_ data: Data, limits: PartTreeLimits) throws {
        guard !data.contains(0) else { throw TooDeep() }
        let shape = shape(of: data)
        guard shape.nesting <= limits.depth * 2 + 16 else { throw TooDeep() }
        guard shape.values <= limits.values else { throw TooLarge() }
    }

    public static func write(_ node: PartNode) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(node)
    }

    public static func depth(of node: PartNode) -> Int {
        1 + (node.children.map(depth(of:)).max() ?? 0)
    }

    /// The tree with at most `limit` nodes, in tree order; where nodes were dropped, the parent ends with one
    /// `coral/cut` node saying how many (itself counted in the limit).
    public static func cut(_ node: PartNode, to limit: Int) -> PartNode {
        guard node.count > limit else { return node }
        var left = max(limit, 1) - 1
        return cutChildren(node, left: &left)
    }

    /// `node` with as many of its children as `left` nodes allow. `node` itself is already paid for.
    private static func cutChildren(_ node: PartNode, left: inout Int) -> PartNode {
        var result = node
        result.children = []
        // Each child's size once, and what remains from each child on.
        let sizes = node.children.map(\.count)
        var remaining = sizes.reduce(0, +)
        for (index, child) in node.children.enumerated() {
            if remaining <= left {
                // Everything that remains fits.
                result.children.append(contentsOf: node.children[index...])
                left -= remaining
                return result
            }
            // One node is kept back for the marker that stands for the siblings after this one.
            let isLast = index + 1 == node.children.count
            let reserve = isLast ? 0 : 1
            if sizes[index] <= left - reserve {
                result.children.append(child)
                left -= sizes[index]
                remaining -= sizes[index]
                continue
            }
            // Doesn't fit whole: keep its start when there is room for it, one of its children and its own marker.
            if left - reserve >= 3 {
                left -= 1 + reserve
                result.children.append(cutChildren(child, left: &left))
                left += reserve
            }
            break
        }
        let dropped = node.children.count - result.children.count
        if dropped > 0, left >= 1 {
            left -= 1
            result.children.append(PartNode(cutType, props: ["dropped": .number(Double(dropped))]))
        }
        return result
    }

    /// The deepest `[`/`{` nesting in JSON bytes, strings skipped.
    static func nesting(of data: Data) -> Int { shape(of: data).nesting }

    /// The deepest nesting and (about) how many values JSON bytes hold, strings skipped: every container and every
    /// comma counts one, which is within one per container of the true number.
    static func shape(of data: Data) -> (nesting: Int, values: Int) {
        var depth = 0, deepest = 0, values = 1
        var inString = false, escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                values += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
            case UInt8(ascii: ","): values += 1
            default: break
            }
        }
        return (deepest, values)
    }
}
