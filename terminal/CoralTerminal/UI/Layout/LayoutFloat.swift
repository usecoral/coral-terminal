import CoralKit
import CoralParts
import CoreGraphics

/// A mod floating over a node of the tree (L10, `docs/36` §10.12, Figma L10.1 to L10.3), in herdr's own words:
///
///     "floating": [ { "id": "queue", "content": { "mod": "cockpit", "props": { "app": "queue" } },
///                     "edge": "right", "align": "center", "peek": 44 } ]
///
/// It sits on one `edge` of its node and at the `start`, `center` or `end` of that edge, 12 points in, as large as
/// what it draws. Dragged anywhere, it springs to the nearest edge and third, and the spot is kept over the file as a
/// click is. With `peek` on the left or right edge it is a drawer: only that many points next to the edge show until
/// it is pointed at.
struct LayoutFloat: Equatable, Sendable {
    /// What a command and a kept spot name it by, and its copy of the mod. Unique among the tree's ids.
    var id: String
    var view: LayoutView
    var edge = Edge.right
    var align = Align.center
    /// On the left or right edge: a drawer showing this many points of the mod next to the edge until pointed at.
    var peek: Double?
    /// Not shown until something shows it (`layout.show`, herdr's own).
    var hidden = false

    /// Which side of its node it sits on. herdr's own words and default.
    enum Edge: String, CaseIterable, Sendable {
        case top, right, bottom, left

        /// Left and right: the mod lays out down, and a drawer can peek.
        var isSide: Bool { self == .left || self == .right }
    }

    /// Where along its edge it sits. herdr's own words and default.
    enum Align: String, CaseIterable, Sendable {
        case start, center, end
    }

    /// How far in from its node's edges, as herdr's.
    static let margin: CGFloat = 12
    /// How far a press moves before it is a drag, as herdr's.
    static let dragStart: CGFloat = 4
    /// How long the spring to a spot takes, as herdr's.
    static let snapSeconds = 0.36
    /// How many float over one node, and the least and the most a drawer peeks.
    static let perNode = 4
    static let peeks: ClosedRange<Double> = 8...240
    /// The keys a floating entry says.
    static let keys = ["id", "content", "edge", "align", "peek", "hidden"]

    /// Whether the drawer form applies: `peek` said, on a side edge. On the top or the bottom `peek` is ignored, as
    /// herdr does.
    var isDrawer: Bool { peek != nil && edge.isSide }

    /// The key the mod's copy is held by (`PartPlace.block`): its id, which no node's id can share.
    var place: PartPlace { PartPlace(id: view.part, block: id) }
}

// MARK: Where it sits

extension LayoutFloat {
    /// Where a mod `size` large rests over a node whose room is `node`: on its edge and its third, `margin` in. A
    /// mod larger than the room is held to it.
    static func frame(size: CGSize, edge: Edge, align: Align, in node: CGRect) -> CGRect {
        let room = node.insetBy(dx: margin, dy: margin)
        let size = CGSize(width: max(min(size.width, room.width), 0), height: max(min(size.height, room.height), 0))
        func along(_ start: CGFloat, _ length: CGFloat, _ own: CGFloat) -> CGFloat {
            switch align {
            case .start: start
            case .center: start + (length - own) / 2
            case .end: start + length - own
            }
        }
        let x: CGFloat, y: CGFloat
        switch edge {
        case .left: (x, y) = (room.minX, along(room.minY, room.height, size.height))
        case .right: (x, y) = (room.maxX - size.width, along(room.minY, room.height, size.height))
        case .top: (x, y) = (along(room.minX, room.width, size.width), room.minY)
        case .bottom: (x, y) = (along(room.minX, room.width, size.width), room.maxY - size.height)
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height).integral
    }

    /// Where a mod dropped with its center at `center` settles over a node whose room is `node`: the nearest edge,
    /// by its share of the node so a wide window doesn't favor the top and the bottom, and the third along it. herdr's
    /// own rule (`snap`).
    static func snap(_ center: CGPoint, in node: CGRect) -> (Edge, Align) {
        let x = min(max(center.x - node.minX, 0), node.width), y = min(max(center.y - node.minY, 0), node.height)
        let fx = x / max(node.width, 1), fy = y / max(node.height, 1)
        let edge = [(Edge.left, fx), (.right, 1 - fx), (.top, fy), (.bottom, 1 - fy)].min { $0.1 < $1.1 }?.0 ?? .right
        let along = edge.isSide ? fy : fx
        return (edge, along < 1.0 / 3 ? .start : along > 2.0 / 3 ? .end : .center)
    }

    /// How wide a drawer `width` wide shows: `peek` closed, all of it open, and between while it slides.
    static func cut(width: CGFloat, peek: CGFloat, open: CGFloat) -> CGFloat {
        guard peek < width else { return width }
        return peek + (width - peek) * min(max(open, 0), 1)
    }
}

// MARK: As a file

extension LayoutFloat {
    /// Reads one entry of a node's `floating`, strictly: a key this build doesn't know is an error, said in the
    /// file's own words.
    init(_ said: JSONValue) throws(LayoutPaintProblem) {
        guard case .object(let fields) = said else {
            throw LayoutPaintProblem(words: "a floating entry is { \"id\": …, \"content\": { \"mod\": … }, \"edge\": …, \"align\": … }")
        }
        if let unknown = fields.keys.sorted().first(where: { !Self.keys.contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a floating entry says: \(Self.keys.joined(separator: ", "))")
        }
        guard case .string(let id)? = fields["id"] else { throw LayoutPaintProblem(words: "a floating entry needs \"id\": a name in quotes") }
        guard PartFiles.isID(id) else {
            throw LayoutPaintProblem(words: "a floating entry's id is lowercase letters, digits and dashes, 40 at most")
        }
        let plain = PartFinding.plain(id, limit: 60)
        guard case .object(let content)? = fields["content"] else {
            throw LayoutPaintProblem(words: "the floating \"\(plain)\" needs \"content\": { \"mod\": \"<folder>\" }; only a mod floats")
        }
        if let unknown = content.keys.sorted().first(where: { !["mod", "part", "props"].contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a floating entry's content says: mod, props")
        }
        guard !(content["mod"] != nil && content["part"] != nil) else {
            throw LayoutPaintProblem(words: "a floating entry's content says \"mod\" once, not \"part\" too")
        }
        guard case .string(let part)? = content["mod"] ?? content["part"] else {
            throw LayoutPaintProblem(words: "the floating \"\(plain)\" needs \"mod\": its folder's name")
        }
        guard PartFiles.isID(part) else {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(part, limit: 60))\" is not a mod's name: lowercase letters, digits and dashes")
        }
        var props: JSONValue?
        if let said = content["props"] {
            guard case .object = said else { throw LayoutPaintProblem(words: "props is { … }: what this place of the mod is for") }
            guard said.depth(limit: LayoutNode.propsDepth + 1) <= LayoutNode.propsDepth else {
                throw LayoutPaintProblem(words: "props nests more than \(LayoutNode.propsDepth) deep")
            }
            props = said
        }
        self.init(id: id, view: LayoutView(part, props: props))
        if let said = fields["edge"] {
            guard case .string(let word) = said, let edge = Edge(rawValue: word) else {
                throw LayoutPaintProblem(words: "edge is top, right, bottom or left")
            }
            self.edge = edge
        }
        if let said = fields["align"] {
            guard case .string(let word) = said, let align = Align(rawValue: word) else {
                throw LayoutPaintProblem(words: "align is start, center or end")
            }
            self.align = align
        }
        if let said = fields["peek"] {
            guard case .number(let points) = said, Self.peeks.contains(points) else {
                throw LayoutPaintProblem(words: "peek is a number of points, \(Int(Self.peeks.lowerBound)) to \(Int(Self.peeks.upperBound))")
            }
            peek = points
        }
        if let said = fields["hidden"] {
            guard case .bool(let hidden) = said else { throw LayoutPaintProblem(words: "hidden is true or false") }
            self.hidden = hidden
        }
    }

    /// As a file says it: what was said, and the defaults left out but `edge`, which every entry of herdr's says.
    var json: JSONValue {
        var content: [String: JSONValue] = ["mod": .string(view.part)]
        if let props = view.props { content["props"] = props }
        var fields: [String: JSONValue] = ["id": .string(id), "content": .object(content), "edge": .string(edge.rawValue),
                                           "align": .string(align.rawValue)]
        if let peek { fields["peek"] = .number(peek) }
        if hidden { fields["hidden"] = .bool(true) }
        return .object(fields)
    }
}

// MARK: In the tree

extension LayoutNode {
    /// Every floating entry of the tree, with the node it floats over, in reading order.
    var floats: [(path: [Int], float: LayoutFloat)] {
        var floats: [(path: [Int], float: LayoutFloat)] = []
        func walk(_ node: LayoutNode, _ path: [Int]) {
            floats += node.floating.map { (path, $0) }
            for (index, child) in node.children.enumerated() { walk(child, path + [index]) }
        }
        walk(self, [])
        return floats
    }

    /// The floating entry with this id, anywhere under this node.
    func float(id: String) -> LayoutFloat? {
        floats.first { $0.float.id == id }?.float
    }
}

extension CoralLayout {
    /// The layout without the floating entry `id`. Nil when no entry has that id.
    func removingFloat(_ id: String) -> CoralLayout? {
        guard root.float(id: id) != nil else { return nil }
        var layout = self
        layout.root = root.mapped { node, _ in node.floating.removeAll { $0.id == id } }
        return layout
    }
}
