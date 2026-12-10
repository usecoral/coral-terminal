import Foundation

/// A release number like "0.1.2", compared part by part: 0.1.10 is newer than 0.1.9, and 0.2 equals 0.2.0.
/// Used for "just updated" on both apps and for the phone's oldest supported build.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// Nil unless `string` is dot-separated whole numbers ("0.1.2"; a "-beta" or "(4)" suffix is not a version).
    public init?(_ string: String) {
        let pieces = string.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isASCII), let n = Int(piece), n >= 0 else { return nil }
            parts.append(n)
        }
        self.parts = parts
    }

    /// The bundle's CFBundleShortVersionString, when it is one.
    public init?(info: [String: Any]?) {
        guard let s = info?["CFBundleShortVersionString"] as? String else { return nil }
        self.init(s)
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    public func hash(into h: inout Hasher) {
        var p = parts
        while p.last == 0 { p.removeLast() }
        h.combine(p)
    }
}

/// "Has this app been updated since it last ran?", kept in UserDefaults under one key.
public enum LaunchVersion {
    /// What changed since the last launch.
    public enum Change: Equatable, Sendable {
        /// First launch ever (or the first since this was added): nothing to announce.
        case firstRun
        case same
        /// Newer than the last launch.
        case updated(from: AppVersion, to: AppVersion)
        /// Older than the last launch (a downgrade, or a dev build): say nothing.
        case older
    }

    /// Compares `current` with what `defaults` saw last, then records `current`. Call once per launch.
    public static func record(_ current: AppVersion, in defaults: UserDefaults, key: String = "lastLaunchedVersion")
        -> Change {
        let last = defaults.string(forKey: key).flatMap(AppVersion.init)
        defaults.set(current.description, forKey: key)
        guard let last else { return .firstRun }
        if current == last { return .same }
        return current > last ? .updated(from: last, to: current) : .older
    }
}
