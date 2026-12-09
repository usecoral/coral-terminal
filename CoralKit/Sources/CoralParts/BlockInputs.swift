import CoralKit
import Foundation

/// The type of one input of a block, as `block.json` writes it (docs/36 §7.4): `text`, `number`, `bool`, `initials`,
/// `action`, `any` (a plain value the block reads its own way), a choice (`pass|fail|pending`), a list
/// (`list<text>`), and any of them with `?` for "may be left out".
public struct BlockInputType: Hashable, Sendable, Codable, CustomStringConvertible {
    public indirect enum Kind: Hashable, Sendable {
        case text, number, bool
        /// One or two letters for an avatar.
        case initials
        /// `{ action, args }`: what happens when the block's control is used.
        case action
        /// Any plain value: for inputs a block reads in its own way.
        case any
        case oneOf([String])
        case list(Kind)
    }

    public var kind: Kind
    public var optional: Bool

    public init(_ kind: Kind, optional: Bool = false) {
        self.kind = kind
        self.optional = optional
    }

    public init?(_ text: String) {
        let optional = text.hasSuffix("?")
        guard let kind = BlockInputType.kind(optional ? String(text.dropLast()) : text, depth: 0) else { return nil }
        self.init(kind, optional: optional)
    }

    private static func kind(_ text: String, depth: Int) -> Kind? {
        switch text {
        case "text": return .text
        case "number": return .number
        case "bool": return .bool
        case "initials": return .initials
        case "action": return .action
        case "any": return .any
        default: break
        }
        if text.hasPrefix("list<"), text.hasSuffix(">"), depth < 3 {
            return kind(String(text.dropFirst(5).dropLast()), depth: depth + 1).map(Kind.list)
        }
        let choices = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard choices.count >= 2, Set(choices).count == choices.count, choices.allSatisfy(ArgvTemplate.isChoice) else { return nil }
        return .oneOf(choices)
    }

    /// Whether `value` is of this type. A missing value passes only an optional input.
    public func accepts(_ value: JSONValue?) -> Bool {
        guard let value, value != .null else { return optional }
        return BlockInputType.accepts(value, as: kind)
    }

    private static func accepts(_ value: JSONValue, as kind: Kind) -> Bool {
        switch (kind, value) {
        case (.any, _), (.text, .string), (.number, .number), (.bool, .bool): true
        case (.initials, .string(let s)): (1...2).contains(s.count)
        case (.action, _): PartAction(value) != nil
        case (.oneOf(let choices), .string(let s)): choices.contains(s)
        case (.list(let element), .array(let values)): values.allSatisfy { accepts($0, as: element) }
        default: false
        }
    }

    public var description: String { BlockInputType.text(kind) + (optional ? "?" : "") }

    private static func text(_ kind: Kind) -> String {
        switch kind {
        case .text: "text"
        case .number: "number"
        case .bool: "bool"
        case .initials: "initials"
        case .action: "action"
        case .any: "any"
        case .oneOf(let choices): choices.joined(separator: "|")
        case .list(let element): "list<\(text(element))>"
        }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let type = BlockInputType(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\"\(text)\" is not an input type"))
        }
        self = type
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

extension ArgvTemplate {
    /// One word of a choice: letters, digits, dashes and underscores.
    static func isChoice(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 40 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// What a catalog says about one block (docs/36 §9.2, §18.4): its name, version and inputs. The Mac, the iPhone and
/// the check all read the same descriptor; each surface brings its own view for it.
public struct BlockDescriptor: Equatable, Sendable {
    /// `coral/stat`.
    public var name: String
    public var version: PartVersion
    /// What it shows, in one line.
    public var summary: String
    public var inputs: [String: BlockInputType]

    public init(name: String, version: PartVersion = PartVersion(1), summary: String, inputs: [String: BlockInputType]) {
        self.name = name
        self.version = version
        self.summary = summary
        self.inputs = inputs
    }

    /// From a block's own manifest.
    public init?(_ manifest: PartManifest) {
        guard manifest.kind == .block else { return nil }
        self.init(name: manifest.id, version: manifest.version, summary: manifest.name, inputs: manifest.inputs)
    }

    /// What is wrong with a node drawn with this block: a missing or mistyped input, or one the block doesn't have.
    public func problems(with node: PartNode) -> [String] {
        var found: [String] = []
        for (name, type) in inputs.sorted(by: { $0.key < $1.key }) where !type.accepts(node.props[name]) {
            found.append(node.props[name] == nil ? "\(self.name) needs \(name) (\(type))" : "\(self.name): \(name) must be \(type)")
        }
        for name in node.props.keys.sorted() where inputs[name] == nil {
            found.append("\(self.name) has no input \(name)")
        }
        return found
    }
}

/// The blocks a surface can draw, by name, each in the versions it has. Coral can serve two major versions of a block
/// side by side (§16.3).
public struct BlockCatalogIndex: Sendable {
    private var blocks: [String: [BlockDescriptor]] = [:]

    public init(_ descriptors: [BlockDescriptor] = []) {
        for descriptor in descriptors { add(descriptor) }
    }

    public mutating func add(_ descriptor: BlockDescriptor) {
        blocks[descriptor.name, default: []].removeAll { $0.version == descriptor.version }
        blocks[descriptor.name, default: []].append(descriptor)
    }

    public var names: [String] { blocks.keys.sorted() }

    /// The newest version of `name` in `range`.
    public func block(_ name: String, in range: VersionRange = .any) -> BlockDescriptor? {
        guard let versions = blocks[name], let best = range.best(of: versions.map(\.version)) else { return nil }
        return versions.first { $0.version == best }
    }

    /// The blocks a manifest names that this catalog can't serve, as `name range`.
    public func missing(for manifest: PartManifest) -> [String] {
        manifest.blocks.sorted { $0.key < $1.key }.compactMap { name, range in
            block(name, in: range) == nil ? "\(name) \(range)" : nil
        }
    }
}
