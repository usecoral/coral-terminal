import CoralParts
import Foundation

/// What a command, a view's button or a drag changed over the layout's file (P4.2 L3, L4 and L10, `docs/36` §10.1,
/// §10.10, §10.12): a node or a floating mod shown or hidden, a stack turned to another child, a node's size, a
/// floating mod's spot. herdr's `layout.show`, `hide`, `toggle`, `select` and `resize`, by a node's `id`, the lines
/// between a row's or a column's children, dragged, and a floating mod dragged to another spot.
///
/// The file is not written: these lie over it, and are kept beside the layouts across restarts
/// (`layouts/.state/<name>.json`, `kept` and `init(kept:over:)`), as herdr keeps its clicks.
/// An edit to the file wins: a click stays only while the file still says what it said when the click was made.
struct LayoutClicks: Equatable {
    /// A node shown or hidden: what it was set to, and what the file said then.
    struct Shown: Equatable {
        var hidden: Bool
        var file: Bool
    }

    /// A stack's child that shows: which, and the one the file showed then (its `active`, else its first).
    struct Face: Equatable {
        var child: String
        var file: String?
    }

    /// A node's size: what it was set to, and what the file said then (nothing, for one that had no size).
    struct Sized: Equatable {
        var size: LayoutSize
        var file: LayoutSize?
    }

    /// A floating mod's spot (L10): where it was dragged to, and where the file put it then.
    struct Spot: Equatable {
        var edge: LayoutFloat.Edge
        var align: LayoutFloat.Align
        var file: Place

        struct Place: Hashable {
            var edge: LayoutFloat.Edge
            var align: LayoutFloat.Align
        }
    }

    /// By the node's or the floating entry's id.
    private(set) var shown: [String: Shown] = [:]
    private(set) var faces: [String: Face] = [:]
    /// By the node's key: its `id`, or where it is for one that has none (`key(id:path:)`).
    private(set) var sizes: [String: Sized] = [:]
    /// The file's tree as it was when a node with no `id` was sized. Such a node is known only by where it is, so
    /// its size stands only while the whole tree is the one it was made over.
    private(set) var placed: LayoutNode?
    /// By the floating entry's id.
    private(set) var spots: [String: Spot] = [:]

    var isEmpty: Bool { shown.isEmpty && faces.isEmpty && sizes.isEmpty && spots.isEmpty }

    /// What a click names a node by: its `id`, else `_` and which child of which it is (`_1_3`), which no id can be.
    static func key(id: String?, path: [Int]) -> String { LayoutFrames.Block.key(id: id, path: path) }

    private static func isPlace(_ key: String) -> Bool { key.hasPrefix("_") }

    enum Change: Equatable, Sendable {
        case show(String)
        case hide(String)
        case toggle(String)
        case select(stack: String, child: String)
        /// herdr's `layout.resize`: a node's room along its row or its column, in points or as a share.
        case resize(String, LayoutSize)
        /// A floating mod dragged to another spot (L10). Only a drag makes it, never a mod's button.
        case place(String, LayoutFloat.Edge, LayoutFloat.Align)

        /// From a view's button (`{ action: "layout.toggle", args: { id: "logs" } }`): herdr's own names and
        /// arguments. Nil for any other action, and for an id that isn't one.
        init?(_ action: PartAction) {
            func id(_ key: String) -> String? { action.args[key]?.string.flatMap { PartFiles.isID($0) ? $0 : nil } }
            switch action.action {
            case "layout.show": guard let node = id("id") else { return nil }
                self = .show(node)
            case "layout.hide": guard let node = id("id") else { return nil }
                self = .hide(node)
            case "layout.toggle": guard let node = id("id") else { return nil }
                self = .toggle(node)
            case "layout.select": guard let stack = id("stack"), let child = id("child") else { return nil }
                self = .select(stack: stack, child: child)
            case "layout.resize":
                // herdr's own arguments: `{ id, px }` or `{ id, weight }`, one of the two.
                guard let node = id("id") else { return nil }
                func number(_ key: String) -> Double? {
                    if case .number(let value)? = action.args[key] { value } else { nil }
                }
                switch (number("px"), number("weight")) {
                case (let points?, nil): self = .resize(node, .px(points))
                case (nil, let share?): self = .resize(node, .weight(share))
                default: return nil
                }
            default: return nil
            }
        }

        /// The actions a view's button runs with nothing granted. They change only what the window shows, are held to
        /// every rule a layout file is (what always shows stays), and run on a person's press.
        static let actions = ["layout.show", "layout.hide", "layout.toggle", "layout.select", "layout.resize"]
    }

    enum Failure: Error, Equatable {
        case unknown(String)
        case notStack(String)
        case notFloating(String)
        case notChild(stack: String, child: String)
        case size(String)

        var words: String {
            switch self {
            case .unknown(let id): "no node of this layout is called \"\(id)\""
            case .notStack(let id): "\"\(id)\" is not a stack"
            case .notFloating(let id): "\"\(id)\" is not a floating mod"
            case .notChild(let stack, let child): "\"\(child)\" is not a child of the stack \"\(stack)\""
            case .size(let why): why
            }
        }
    }

    /// A size as a file may say it (`LayoutSize.problem`).
    static func problem(_ size: LayoutSize) -> String? { size.problem }

    /// Takes a change in, over what the file says. One that sets a node back to what the file says is forgotten.
    mutating func record(_ change: Change, over file: CoralLayout) throws(Failure) {
        func node(_ id: String) throws(Failure) -> LayoutNode {
            // The window a list means (`api: 1`) has ids of Coral's own making, not the file's: nothing there
            // answers to a name.
            guard !file.isLists, let node = file.root.node(id: id) else { throw .unknown(id) }
            return node
        }
        func set(_ id: String, hidden: (Bool) -> Bool) throws(Failure) {
            // A floating mod answers to show, hide and toggle as a node does (herdr's own).
            let filed = file.isLists ? nil : file.root.float(id: id)?.hidden
            let was: Bool
            if let filed { was = filed } else { was = try node(id).hidden }
            let now = shown[id].flatMap { $0.file == was ? $0.hidden : nil } ?? was
            let next = hidden(now)
            shown[id] = next == was ? nil : Shown(hidden: next, file: was)
        }
        switch change {
        case .show(let id): try set(id) { _ in false }
        case .hide(let id): try set(id) { _ in true }
        case .toggle(let id): try set(id) { !$0 }
        case .select(let stack, let child):
            let node = try node(stack)
            guard case .stack(let children) = node.kind else { throw .notStack(stack) }
            guard children.contains(where: { $0.id == child }) else { throw .notChild(stack: stack, child: child) }
            let fileFace = node.face
            faces[stack] = child == fileFace ? nil : Face(child: child, file: fileFace)
        case .resize(let id, let size):
            let node = try node(id)
            if let problem = Self.problem(size) { throw .size(problem) }
            sizes[id] = size == node.size ? nil : Sized(size: size, file: node.size)
        case .place(let id, let edge, let align):
            guard !file.isLists, let float = file.root.float(id: id) else { throw .notFloating(id) }
            let filed = Spot.Place(edge: float.edge, align: float.align)
            spots[id] = filed == Spot.Place(edge: edge, align: align) ? nil : Spot(edge: edge, align: align, file: filed)
        }
    }

    /// Takes the sizes a dragged line gives (`LayoutResize.sizes`), each for the node at its path in the file's tree.
    /// One that sets a node back to what the file says is forgotten.
    mutating func resize(_ changes: [LayoutResize.Change], over file: CoralLayout) {
        for change in changes {
            guard let node = file.root.node(at: change.path), Self.problem(change.size) == nil else { continue }
            let key = Self.key(id: node.id, path: change.path)
            sizes[key] = change.size == node.size ? nil : Sized(size: change.size, file: node.size)
            if Self.isPlace(key) { placed = file.root }
        }
        if !sizes.keys.contains(where: Self.isPlace) { placed = nil }
    }

    /// Forgets what was set for the nodes at `paths`: each is the size its file says again (a double-click on the
    /// line between them).
    mutating func forgetSizes(at paths: [[Int]], over file: CoralLayout) {
        for path in paths {
            guard let node = file.root.node(at: path) else { continue }
            sizes[Self.key(id: node.id, path: path)] = nil
        }
        if !sizes.keys.contains(where: Self.isPlace) { placed = nil }
    }

    /// Whether a size set for a node known by its place still stands over this file: only over the very tree it was
    /// made over.
    private func stands(_ key: String, over file: CoralLayout) -> Bool {
        !Self.isPlace(key) || placed == file.root
    }

    /// The file's layout with the clicks that still stand over it.
    func applied(to file: CoralLayout) -> CoralLayout {
        guard !isEmpty else { return file }
        var layout = file
        layout.root = file.root.mapped { node, path in
            if let click = sizes[Self.key(id: node.id, path: path)], click.file == node.size,
               stands(Self.key(id: node.id, path: path), over: file) {
                node.size = click.size
            }
            for index in node.floating.indices {
                let id = node.floating[index].id
                if let click = shown[id], click.file == node.floating[index].hidden { node.floating[index].hidden = click.hidden }
                if let spot = spots[id], spot.file == Spot.Place(edge: node.floating[index].edge, align: node.floating[index].align) {
                    node.floating[index].edge = spot.edge
                    node.floating[index].align = spot.align
                }
            }
            guard let id = node.id else { return }
            if let click = shown[id], click.file == node.hidden { node.hidden = click.hidden }
            if case .stack(let children) = node.kind, let face = faces[id], face.file == node.face,
               children.contains(where: { $0.id == face.child }) {
                node.active = face.child
            }
        }
        return layout
    }

    /// Forgets the clicks the file has overtaken: its node is gone, or the file says something else there now.
    mutating func prune(for file: CoralLayout) {
        shown = shown.filter { id, click in (file.root.node(id: id)?.hidden ?? file.root.float(id: id)?.hidden) == click.file }
        spots = spots.filter { id, spot in
            file.root.float(id: id).map { Spot.Place(edge: $0.edge, align: $0.align) == spot.file } ?? false
        }
        faces = faces.filter { id, face in
            guard let node = file.root.node(id: id), case .stack(let children) = node.kind else { return false }
            return node.face == face.file && children.contains { $0.id == face.child }
        }
        sizes = sizes.filter { key, click in
            guard stands(key, over: file), let node = file.root.node(key: key) else { return false }
            return node.size == click.file
        }
        if !sizes.keys.contains(where: Self.isPlace) { placed = nil }
    }

    /// Keeps the clicks the window can still show over this file, and forgets the rest: the ones the file overtook,
    /// then, when what is left can't be shown (the file now needs a node a click hides), each one that can't stand
    /// with the others.
    @MainActor mutating func settle(over file: CoralLayout) {
        prune(for: file)
        // The window an `api: 1` file means stays that window: only a width on its sidebar or its inspector lies over
        // it. Its own nodes answer to no name, by a command or by what was kept (`record`, `init(kept:over:)`).
        if file.isLists, !isEmpty, !applied(to: file).isLists { self = LayoutClicks() }
        // Too many to try one by one (a kept file may name every node): what can't stand whole goes whole.
        guard shown.count + faces.count + sizes.count + spots.count <= Self.settledAlone || Self.problem(applied(to: file), over: file) == nil else {
            self = LayoutClicks()
            return
        }
        guard !isEmpty, Self.problem(applied(to: file), over: file) != nil else { return }
        let all = self
        self = LayoutClicks()
        for (id, click) in all.shown.sorted(by: { $0.key < $1.key }) {
            shown[id] = click
            if Self.problem(applied(to: file), over: file) != nil { shown[id] = nil }
        }
        for (id, face) in all.faces.sorted(by: { $0.key < $1.key }) {
            faces[id] = face
            if Self.problem(applied(to: file), over: file) != nil { faces[id] = nil }
        }
        placed = all.placed
        for (key, size) in all.sizes.sorted(by: { $0.key < $1.key }) {
            sizes[key] = size
            if Self.problem(applied(to: file), over: file) != nil { sizes[key] = nil }
        }
        if !sizes.keys.contains(where: Self.isPlace) { placed = nil }
        for (id, spot) in all.spots.sorted(by: { $0.key < $1.key }) {
            spots[id] = spot
            if Self.problem(applied(to: file), over: file) != nil { spots[id] = nil }
        }
    }

    /// Why the window can't show a layout a click would make: every rule a file is held to, in a file's own words.
    /// `file`: the layout the clicks lie over. Its floor (P8.11) is the smallest window the clicks are held to: a
    /// click never makes the window need more than the file does.
    @MainActor static func problem(_ layout: CoralLayout, over file: CoralLayout? = nil) -> String? {
        do {
            try layout.check()
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "it is not a layout this Coral reads"
        }
        let least = file.flatMap { LayoutRoom.floor($0) } ?? LayoutRoom.smallest
        guard least != LayoutRoom.smallest else { return LayoutRoom.problem(layout) }
        return LayoutRoom.problem(layout, least: least,
                                  said: "in this layout's smallest window (\(Int(least.width)) × \(Int(least.height)))")
    }
}

extension LayoutNode {
    /// A stack's child that shows, by id: the one `active` names, else its first.
    var face: String? {
        guard case .stack(let children) = kind else { return nil }
        return children.first { $0.id != nil && $0.id == active }?.id ?? children.first?.id
    }

    /// The node with this id, anywhere under this one.
    func node(id: String) -> LayoutNode? {
        if self.id == id { return self }
        for child in children {
            if let found = child.node(id: id) { return found }
        }
        return nil
    }

    /// The width a row's own block of the sidebar or the inspector is given in points, held to what it is read at
    /// (`LayoutFrames.sideWidths`). Nil when it has none, or is in no row.
    func sideWidth(of element: LayoutElement) -> CGFloat? {
        if case .row(let children) = kind, let side = children.first(where: { $0.kind == .block(element) }) {
            guard case .px(let points)? = side.size else { return nil }
            return LayoutFrames.sideWidth(CGFloat(points))
        }
        for child in children {
            if let width = child.sideWidth(of: element) { return width }
        }
        return nil
    }

    /// Which child of which a place's key says (`_1_3`); nil for an id, and for what is no place.
    func place(key: String) -> [Int]? {
        guard key.hasPrefix("_") else { return nil }
        if key == "_" { return [] }
        let places = key.dropFirst().split(separator: "_", omittingEmptySubsequences: false).map { Int($0) }
        guard !places.contains(nil), places.count <= LayoutNode.depthLimit else { return nil }
        return places.compactMap { $0 }
    }

    /// The node a click names (`LayoutClicks.key`): by its id, or by where it is.
    func node(key: String) -> LayoutNode? {
        guard key.hasPrefix("_") else { return node(id: key) }
        guard let places = place(key: key) else { return nil }
        let found = node(at: places)
        // A node with an id is known by it, never by its place.
        return found?.id == nil ? found : nil
    }

    /// The node at `path`: which child of which, from this one.
    func node(at path: [Int]) -> LayoutNode? {
        guard let first = path.first else { return self }
        return children.indices.contains(first) ? children[first].node(at: Array(path.dropFirst())) : nil
    }

    /// The tree with `change` run on every node, parents before children, each with which child of which it is.
    func mapped(path: [Int] = [], _ change: (inout LayoutNode, [Int]) -> Void) -> LayoutNode {
        var node = self
        change(&node, path)
        func each(_ children: [LayoutNode]) -> [LayoutNode] {
            children.enumerated().map { $1.mapped(path: path + [$0], change) }
        }
        switch node.kind {
        case .row(let children): node.kind = .row(each(children))
        case .column(let children): node.kind = .column(each(children))
        case .stack(let children): node.kind = .stack(each(children))
        case .block: break
        }
        return node
    }
}

// MARK: Kept beside the layouts (L4)

extension LayoutClicks {
    /// The clicks as `layouts/.state/<name>.json` holds them: each node by its key with what was set and, under
    /// `was`, what the file said then, and a hash of the file's own tree for the nodes known by their place.
    ///
    ///     { "api": 1, "tree": "9f2c…", "nodes": {
    ///         "logs": { "hidden": true, "was": { "hidden": false } },
    ///         "side": { "size": { "px": 300 }, "was": {} },
    ///         "board": { "active": "shift", "was": { "active": "now" } },
    ///         "queue": { "edge": "left", "align": "end", "was": { "edge": "right", "align": "center" } } } }
    private struct Kept: Codable {
        var api = 1
        var tree: String?
        var nodes: [String: Node] = [:]

        struct Node: Codable {
            var size: Size?
            var hidden: Bool?
            var active: String?
            /// A floating mod's spot (L10).
            var edge: String?
            var align: String?
            var was = Was()
        }

        struct Was: Codable {
            var size: Size?
            var hidden: Bool?
            var active: String?
            var edge: String?
            var align: String?
        }

        struct Size: Codable {
            var px: Double?
            var weight: Double?

            init(_ size: LayoutSize) {
                switch size {
                case .px(let points): px = points
                case .weight(let share): weight = share
                }
            }

            var size: LayoutSize? {
                switch (px, weight) {
                case (let points?, nil): .px(points)
                case (nil, let share?): .weight(share)
                default: nil
                }
            }
        }
    }

    /// How large the file may be, and how many nodes it names: a layout's tree holds 64, and as many floating mods
    /// as it has views.
    static let keptBytes = 64 * 1024
    static let keptNodes = LayoutNode.nodeLimit + LayoutNode.viewLimit
    /// How many clicks are each tried alone when the set can't stand whole: each try solves the tree 32 times.
    static let settledAlone = 24

    /// What tells one tree of a file from another: sizes of nodes known by their place stand over one tree only.
    private static func hash(_ root: LayoutNode) -> String {
        DotfileWriter.sha256(Data(root.fileText(indent: "").utf8))
    }

    /// The file's bytes; nil when there is nothing to keep.
    var kept: Data? {
        guard !isEmpty else { return nil }
        var kept = Kept()
        kept.tree = placed.map(Self.hash)
        for (id, click) in shown {
            kept.nodes[id, default: .init()].hidden = click.hidden
            kept.nodes[id, default: .init()].was.hidden = click.file
        }
        for (id, face) in faces {
            kept.nodes[id, default: .init()].active = face.child
            kept.nodes[id, default: .init()].was.active = face.file
        }
        for (key, click) in sizes {
            kept.nodes[key, default: .init()].size = .init(click.size)
            kept.nodes[key, default: .init()].was.size = click.file.map(Kept.Size.init)
        }
        for (id, spot) in spots {
            kept.nodes[id, default: .init()].edge = spot.edge.rawValue
            kept.nodes[id, default: .init()].align = spot.align.rawValue
            kept.nodes[id, default: .init()].was.edge = spot.file.edge.rawValue
            kept.nodes[id, default: .init()].was.align = spot.file.align.rawValue
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(kept)).map { $0 + Data("\n".utf8) }
    }

    /// Reads what was kept for the layout whose file is `file`. The bytes are whatever is in the folder, so nothing
    /// in them is taken as it is: a name is an id or a place, a size is one a file may say, and what the file has
    /// overtaken since is dropped (`prune`); whether the window can show the rest is `settle`'s. Empty for bytes
    /// that are not this.
    init(kept data: Data, over file: CoralLayout) {
        self.init()
        guard data.count <= Self.keptBytes, let kept = try? JSONDecoder().decode(Kept.self, from: data), kept.api == 1,
              kept.nodes.count <= Self.keptNodes else { return }
        let sameTree = kept.tree != nil && kept.tree == Self.hash(file.root)
        for (key, node) in kept.nodes {
            if Self.isPlace(key) {
                // Only a size is kept by a place, only over the tree it was made over, and by the one name a place
                // has (`_02_0` and `_+2_0` are no names for `_2_0`).
                guard sameTree, let found = file.root.place(key: key), file.root.node(key: key) != nil,
                      Self.key(id: nil, path: found) == key,
                      let size = node.size?.size, Self.problem(size) == nil, size != node.was.size?.size else { continue }
                sizes[key] = Sized(size: size, file: node.was.size?.size)
                placed = file.root
                continue
            }
            // The window an `api: 1` file means answers to no name, here as to a command.
            guard PartFiles.isID(key), !file.isLists else { continue }
            // A click that says what the file said is no click.
            if let hidden = node.hidden, let was = node.was.hidden, hidden != was { shown[key] = Shown(hidden: hidden, file: was) }
            if let child = node.active, PartFiles.isID(child), child != node.was.active { faces[key] = Face(child: child, file: node.was.active) }
            if let size = node.size?.size, Self.problem(size) == nil, size != node.was.size?.size {
                sizes[key] = Sized(size: size, file: node.was.size?.size)
            }
            if let edge = node.edge.flatMap(LayoutFloat.Edge.init), let align = node.align.flatMap(LayoutFloat.Align.init),
               let wasEdge = node.was.edge.flatMap(LayoutFloat.Edge.init), let wasAlign = node.was.align.flatMap(LayoutFloat.Align.init),
               (edge, align) != (wasEdge, wasAlign) {
                spots[key] = Spot(edge: edge, align: align, file: .init(edge: wasEdge, align: wasAlign))
            }
        }
        prune(for: file)
    }
}
