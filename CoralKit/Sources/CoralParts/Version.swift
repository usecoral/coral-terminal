import Foundation

/// A Part's or block's version, `major.minor.patch` (docs/36 §7.2). "1" and "1.2" read as "1.0.0" and "1.2.0". No
/// pre-release or build tags: a version is three numbers.
public struct PartVersion: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Nil unless `text` is one to three numbers joined by dots, each of at most six digits.
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...6).contains(part.count), part.allSatisfy(\.isASCIIDigit), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        self.init(numbers[0], numbers.count > 1 ? numbers[1] : 0, numbers.count > 2 ? numbers[2] : 0)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: PartVersion, b: PartVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let version = PartVersion(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\"\(text)\" is not a version"))
        }
        self = version
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// The versions of a block a Part accepts (docs/36 §16.3), read as npm and Cargo read them: `^1` any 1.x, `^1.2` 1.2
/// and up within 1, `^0.3` only 0.3.x (below 1.0 a minor step may break), `^0.0.3` only that one, `~1.2` any 1.2.x,
/// `~1` any 1.x, `1.2.0` exactly, `*` any. A Part pinned to `^1` keeps its block when version 2 ships.
public struct VersionRange: Hashable, Sendable, Codable, CustomStringConvertible {
    /// As written: `^1`.
    public let description: String
    /// The lowest version in the range; nil for `*`.
    let lower: PartVersion?
    /// The first version past the range; nil for `*`.
    let upper: PartVersion?

    public static let any = VersionRange("*")!

    public init?(_ text: String) {
        description = text
        if text == "*" {
            lower = nil
            upper = nil
            return
        }
        let body = text.hasPrefix("^") || text.hasPrefix("~") ? String(text.dropFirst()) : text
        guard let v = PartVersion(body) else { return nil }
        let precision = body.split(separator: ".").count
        lower = v
        if text.hasPrefix("^") {
            if v.major > 0 || precision == 1 {
                upper = PartVersion(v.major + 1)
            } else if v.minor > 0 || precision == 2 {
                upper = PartVersion(0, v.minor + 1)
            } else {
                upper = PartVersion(0, 0, v.patch + 1)
            }
        } else if text.hasPrefix("~") {
            upper = precision == 1 ? PartVersion(v.major + 1) : PartVersion(v.major, v.minor + 1)
        } else {
            upper = PartVersion(v.major, v.minor, v.patch + 1)
        }
    }

    public func contains(_ version: PartVersion) -> Bool {
        guard let lower, let upper else { return true }
        return version >= lower && version < upper
    }

    /// The newest of `versions` in the range.
    public func best(of versions: some Sequence<PartVersion>) -> PartVersion? {
        versions.filter(contains).max()
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let range = VersionRange(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\"\(text)\" is not a version range"))
        }
        self = range
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// The Parts API a manifest was written for (docs/36 §16.5). Coral runs the current one and the one before; anything
/// else is turned off with "needs update", never half-run.
public enum PartsAPI {
    public static let current = 1

    public enum Support: Equatable, Sendable {
        case current
        /// Still runs; the check warns that it goes away.
        case previous
        /// Older than Coral still runs.
        case tooOld
        /// Written for a newer Coral.
        case tooNew
    }

    public static func support(for api: Int, current: Int = PartsAPI.current) -> Support {
        if api == current { return .current }
        if api > current { return .tooNew }
        return api == current - 1 && api >= 1 ? .previous : .tooOld
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
