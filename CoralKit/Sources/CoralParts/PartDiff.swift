import CoralKit
import Foundation

/// One change between two trees a Part drew (docs/36 §8.2: "the host … diffs the tree and draws natively"). A node is
/// named by its path: the index of each child on the way down from the root, in the **new** tree. Changes are listed
/// parents first, so applying them in order is always valid.
public enum PartPatch: Equatable, Sendable, Codable {
    /// Where a node's new child comes from.
    public enum Child: Equatable, Sendable, Codable {
        /// The old child at this index, kept with its state (it may have moved).
        case kept(Int)
        case new(PartNode)
    }

    /// A different node now stands here (its type or key changed): draw it fresh.
    case replace(path: [Int], node: PartNode)
    /// The same node with other values.
    case props(path: [Int], set: [String: JSONValue], remove: [String])
    /// The node's children, in their new order. Old children not named are gone.
    case children(path: [Int], children: [Child])
}

public enum PartDiff {
    /// The changes that turn `old` into `new`. Empty when they are equal.
    public static func changes(from old: PartNode, to new: PartNode) -> [PartPatch] {
        var patches: [PartPatch] = []
        diff(old, new, path: [], into: &patches)
        return patches
    }

    private static func diff(_ old: PartNode, _ new: PartNode, path: [Int], into patches: inout [PartPatch]) {
        guard old != new else { return }
        guard old.type == new.type, old.key == new.key else {
            patches.append(.replace(path: path, node: new))
            return
        }
        if old.props != new.props {
            let set = new.props.filter { old.props[$0.key] != $0.value }
            let remove = old.props.keys.filter { new.props[$0] == nil }.sorted()
            patches.append(.props(path: path, set: set, remove: remove))
        }
        guard old.children != new.children else { return }

        // Match each new child to an old one that is the same node: same type and key, or for unkeyed nodes the same
        // type and the same place among the unkeyed nodes of that type. A key used twice matches in order.
        var unused: [Identity: [Int]] = [:]
        var seen: [String: Int] = [:]
        for (index, child) in old.children.enumerated() {
            unused[identity(child, seen: &seen), default: []].append(index)
        }
        seen = [:]
        var matches: [Int?] = []
        for child in new.children {
            let id = identity(child, seen: &seen)
            if var indexes = unused[id], !indexes.isEmpty {
                matches.append(indexes.removeFirst())
                unused[id] = indexes
            } else {
                matches.append(nil)
            }
        }
        if matches != old.children.indices.map(Optional.some) {
            patches.append(.children(path: path, children: zip(matches, new.children).map { match, child in
                match.map(PartPatch.Child.kept) ?? .new(child)
            }))
        }
        for (index, match) in matches.enumerated() {
            if let match { diff(old.children[match], new.children[index], path: path + [index], into: &patches) }
        }
    }

    private struct Identity: Hashable {
        var type: String
        var key: String?
        /// For a node with no key: which one of its type it is, counting from the first.
        var place: Int
    }

    private static func identity(_ node: PartNode, seen: inout [String: Int]) -> Identity {
        guard node.key == nil else { return Identity(type: node.type, key: node.key, place: 0) }
        let place = seen[node.type, default: 0]
        seen[node.type] = place + 1
        return Identity(type: node.type, key: nil, place: place)
    }

    public struct Misapplied: Error, Equatable {}

    /// Patches from their JSON bytes, held to the same byte and nesting limits as a tree.
    public static func read(_ data: Data, limits: PartTreeLimits = PartTreeLimits()) throws -> [PartPatch] {
        guard data.count <= limits.bytes else { throw PartTree.TooLarge() }
        try PartTree.guardNesting(data, limits: limits)
        return try JSONDecoder().decode([PartPatch].self, from: data)
    }

    /// `tree` with the changes made, held to `limits` like any tree: too deep is refused, too many nodes are cut.
    /// Throws when a change names a node that isn't there, which means the two sides lost step and the whole tree
    /// must be sent again.
    public static func apply(_ patches: [PartPatch], to tree: PartNode, limits: PartTreeLimits) throws -> PartNode {
        let result = try apply(patches, to: tree)
        guard PartTree.depth(of: result) <= limits.depth else { throw PartTree.TooDeep() }
        return PartTree.cut(result, to: limits.nodes)
    }

    /// `tree` with the changes made and no limits: for patches this side made itself.
    public static func apply(_ patches: [PartPatch], to tree: PartNode) throws -> PartNode {
        var result = tree
        for patch in patches {
            switch patch {
            case .replace(let path, let node):
                try change(&result, at: path[...]) { $0 = node }
            case .props(let path, let set, let remove):
                try change(&result, at: path[...]) { node in
                    for key in remove { node.props[key] = nil }
                    node.props.merge(set) { $1 }
                }
            case .children(let path, let children):
                try change(&result, at: path[...]) { node in
                    let old = node.children
                    var used: Set<Int> = []
                    node.children = try children.map { child in
                        switch child {
                        case .new(let node): return node
                        case .kept(let index):
                            guard old.indices.contains(index), used.insert(index).inserted else { throw Misapplied() }
                            return old[index]
                        }
                    }
                }
            }
        }
        return result
    }

    private static func change(_ node: inout PartNode, at path: ArraySlice<Int>, _ body: (inout PartNode) throws -> Void) throws {
        guard let index = path.first else { return try body(&node) }
        guard node.children.indices.contains(index) else { throw Misapplied() }
        try change(&node.children[index], at: path.dropFirst(), body)
    }
}
