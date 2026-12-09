import Foundation

/// The project an agent or start folder belongs to: the git repo around its folder on the Mac (a linked worktree
/// counts as its main repo), else the folder itself. The phone groups by `id` and never uses it as a path.
public struct ProjectRef: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The project's root folder on the Mac, absolute ("/Users/maya/code/hawkins").
    public var id: String
    /// "hawkins"; "~" for the home folder.
    public var name: String
    /// "~/code/hawkins".
    public var path: String

    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
        path = try c.value(.path, or: "")
    }

    /// Which of the shared project tints to draw it in, the same on every device: FNV-1a of `id`, mod `tintCount`.
    public var tintIndex: Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(Self.tintCount))
    }

    public static let tintCount = 8

    /// "H" for hawkins, "~" for the home folder; "?" without a name.
    public var initial: String {
        guard let first = name.first else { return "?" }
        return first == "~" ? "~" : String(first).uppercased()
    }

    /// A start folder's name inside this project: the project's name for its root, "/web" for a folder in it,
    /// else the folder's own last component.
    public func label(of folderPath: String) -> String {
        if folderPath == id { return name }
        if folderPath.hasPrefix(id + "/") { return String(folderPath.dropFirst(id.count)) }
        return folderPath.split(separator: "/").last.map(String.init) ?? folderPath
    }

    /// For an agent or folder from a Mac that doesn't send projects, or a server's agent: one project per folder
    /// label ("dev-box · shop/web"), named after it.
    public static func fallback(label: String) -> ProjectRef {
        ProjectRef(id: "label:" + label, name: label.isEmpty ? "Other" : label, path: "")
    }
}
