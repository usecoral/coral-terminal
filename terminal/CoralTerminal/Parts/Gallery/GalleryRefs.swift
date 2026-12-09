import Foundation

/// P8.4: a repo's own versions, read from git's ref list (`https://github.com/<repo>.git/info/refs`), the list
/// `git clone` reads first. It names only the repo's own branches and tags, never a fork's commits (GitHub serves a
/// fork's commit by the parent's name on its other pages), and is not counted against GitHub's API limit, so Coral
/// needs no token to look for updates (decided 2026-11-23: updates are found by asking GitHub per repo).
///
/// A version is the gallery's (`site/lib/gallery/github.ts`): the highest `vX.Y.Z` tag, else the default branch's
/// newest commit. A commit is one of the repo's versions when a version tag or the default branch points at it now:
/// a tag moved since the gallery checked it, or a commit force-pushed away, is no longer one.
struct GalleryRefs: Equatable, Sendable {
    /// The default branch's newest commit.
    var head: String?
    /// Each tag's commit (an annotated tag's own object is peeled to the commit it names).
    var tags: [String: String] = [:]

    /// The commit a repo is at now, as the gallery pins it: the highest version tag's, else the default branch's.
    var newest: (commit: String, tag: String?)? {
        if let tag = Self.highestTag(tags.keys), let commit = tags[tag] { return (commit, tag) }
        return head.map { ($0, nil) }
    }

    /// The version tag that names this commit now (the highest, if several do), or nil.
    func tag(of commit: String) -> String? {
        Self.highestTag(tags.filter { $0.value == commit && Self.version($0.key) != nil }.keys)
    }

    /// Whether this commit is one the gallery could have listed: a version tag's now, or the default branch's newest.
    func holds(_ commit: String) -> Bool { tag(of: commit) != nil || head == commit }

    /// "v1.2.0" → [1, 2, 0]; anything that isn't a plain version tag is not a version (the site's `versionOf`).
    static func version(_ tag: String) -> [Int]? {
        var text = Substring(tag)
        if text.hasPrefix("v") { text = text.dropFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return parts.compactMap { Int($0) } + (parts.count == 2 ? [0] : [])
    }

    static func highestTag(_ names: some Sequence<String>) -> String? {
        var best: (name: String, version: [Int])?
        for name in names.sorted() {
            guard let version = version(name) else { continue }
            if best.map({ $0.version.lexicographicallyPrecedes(version) }) ?? true { best = (name, version) }
        }
        return best?.name
    }

    /// The smart-HTTP ref advertisement (protocol v0): pkt-lines of "<sha> <ref>", the first with `\0` and its
    /// capabilities, a `symref=HEAD:refs/heads/<branch>` among them. Nil when it isn't one.
    static func parse(_ data: Data) -> GalleryRefs? {
        var lines: [Substring] = []
        var at = data.startIndex
        while at + 4 <= data.endIndex {
            guard let length = Int(String(decoding: data[at..<at + 4], as: UTF8.self), radix: 16) else { return nil }
            if length == 0 { at += 4; continue }
            guard length >= 4, at + length <= data.endIndex else { return nil }
            var line = String(decoding: data[(at + 4)..<(at + length)], as: UTF8.self)
            if line.hasSuffix("\n") { line.removeLast() }
            lines.append(Substring(line))
            at += length
        }
        guard at == data.endIndex, let first = lines.first, first.hasPrefix("# service=git-upload-pack") else { return nil }
        var refs = GalleryRefs()
        var peeled: [String: String] = [:]
        var headBranch: String?
        var branches: [String: String] = [:]
        for raw in lines.dropFirst() {
            var line = raw
            if let nul = line.firstIndex(of: "\0") {
                let capabilities = line[line.index(after: nul)...].split(separator: " ")
                if let symref = capabilities.first(where: { $0.hasPrefix("symref=HEAD:") }) {
                    headBranch = String(symref.dropFirst("symref=HEAD:".count))
                }
                line = line[..<nul]
            }
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, GalleryLink.isCommit(String(parts[0])) else { continue }
            let sha = String(parts[0]), ref = String(parts[1])
            if ref == "HEAD" {
                refs.head = sha
            } else if ref.hasPrefix("refs/heads/") {
                branches[ref] = sha
            } else if ref.hasPrefix("refs/tags/") {
                let name = String(ref.dropFirst("refs/tags/".count))
                if name.hasSuffix("^{}") { peeled[String(name.dropLast(3))] = sha } else { refs.tags[name] = sha }
            }
        }
        for (name, commit) in peeled { refs.tags[name] = commit }
        if let headBranch, let sha = branches[headBranch] { refs.head = sha }
        return refs
    }
}
