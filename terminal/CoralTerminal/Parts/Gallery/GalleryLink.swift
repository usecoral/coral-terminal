import Foundation

/// P8.4 (docs/36 §17.4): the link an entry's Install on usecoral.app/gallery opens,
///
///     coral-terminal://install?repo=<owner>/<name>&id=<GitHub's repo id>&commit=<the full 40-character sha>
///
/// It carries only what names one version of one repo; nothing in it is shown as fact. Coral asks GitHub whether the id
/// is still that repo and whether the commit is one of the repo's own versions, then fetches and checks that commit.
/// Anything else in the link (a name, a picture, powers) is ignored, so a page can't word Coral's card.
struct GalleryLink: Equatable, Sendable {
    let owner: String
    let name: String
    let repoID: Int64
    let commit: String

    var fullName: String { "\(owner)/\(name)" }
    var shortCommit: String { String(commit.prefix(7)) }

    static let scheme = "coral-terminal"
    static let host = "install"

    /// Nil for anything that isn't exactly an install link: a wrong host, a missing or repeated field, a name GitHub
    /// wouldn't give, an id that isn't a positive number, a commit that isn't 40 lowercase hex characters.
    init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host,
              url.path.isEmpty || url.path == "/", url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var fields: [String: String] = [:]
        for item in items {
            guard let value = item.value, fields[item.name] == nil else { return nil }
            fields[item.name] = value
        }
        guard let repo = fields["repo"], let id = fields["id"], let commit = fields["commit"] else { return nil }
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, Self.isOwner(parts[0]), Self.isRepoName(parts[1]),
              id.count <= 18, id.allSatisfy(\.isASCIIDigit), let repoID = Int64(id), repoID > 0,
              Self.isCommit(commit) else { return nil }
        owner = parts[0]
        name = parts[1]
        self.repoID = repoID
        self.commit = commit
    }

    init(owner: String, name: String, repoID: Int64, commit: String) {
        self.owner = owner
        self.name = name
        self.repoID = repoID
        self.commit = commit
    }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = Self.host
        parts.queryItems = [URLQueryItem(name: "repo", value: fullName), URLQueryItem(name: "id", value: String(repoID)),
                            URLQueryItem(name: "commit", value: commit)]
        return parts.url!
    }

    /// GitHub's rule for a login: letters, digits and single dashes inside, 39 at most.
    static func isOwner(_ text: String) -> Bool {
        guard (1...39).contains(text.count), !text.hasPrefix("-"), !text.hasSuffix("-"), !text.contains("--") else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    /// A repo's name as GitHub allows it: letters, digits, `-`, `_` and `.`, 100 at most, never `.` or `..`.
    static func isRepoName(_ text: String) -> Bool {
        guard (1...100).contains(text.count), text != ".", text != "..", !text.hasSuffix(".git") else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    static func isCommit(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
