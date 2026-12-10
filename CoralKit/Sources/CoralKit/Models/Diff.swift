import Foundation

/// What a diff compares against: the tree saved when the agent's turn started, or where the branch left the
/// default branch.
public enum DiffScope: String, Codable, Equatable, Sendable, CaseIterable {
    case turn
    case branch
}

/// One changed file in a diff, from `git diff --numstat -M` between two trees.
public struct DiffFile: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Equatable, Hashable, Sendable {
        case added, modified, deleted, renamed
    }

    /// Why a file starts folded: it's noise to read line by line.
    public enum Fold: String, Codable, Equatable, Hashable, Sendable {
        case lockfile, generated, deleted, moved, whitespace, binary
    }

    public var id: String { path }
    /// Repo-relative, the new path for a rename.
    public var path: String
    /// A rename's old path.
    public var oldPath: String?
    public var status: Status
    public var added: Int
    public var removed: Int
    public var fold: Fold?

    public init(path: String, oldPath: String? = nil, status: Status, added: Int, removed: Int, fold: Fold? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.added = added
        self.removed = removed
        self.fold = fold
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        oldPath = try c.decodeIfPresent(String.self, forKey: .oldPath)
        status = (try? c.decode(Status.self, forKey: .status)) ?? .modified
        added = try c.value(.added, or: 0)
        removed = try c.value(.removed, or: 0)
        fold = try? c.decodeIfPresent(Fold.self, forKey: .fold)
    }

    /// "Toggle.tsx".
    public var name: String { (path as NSString).lastPathComponent }
    /// "src/settings", or "" at the top.
    public var folder: String { (path as NSString).deletingLastPathComponent }
    /// Lines added plus removed.
    public var changedLines: Int { added + removed }
}

/// One line of a hunk.
public struct DiffLine: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case context, added, removed
    }

    public var kind: Kind
    /// Line number in the old file; nil for an added line.
    public var old: Int?
    /// Line number in the new file; nil for a removed line.
    public var new: Int?
    /// Without the leading "+", "-" or " ", at most `DiffLine.maxText` characters.
    public var text: String
    /// The text was longer and was cut.
    public var cut: Bool

    public static let maxText = 2_000

    public init(kind: Kind, old: Int?, new: Int?, text: String, cut: Bool = false) {
        self.kind = kind
        self.old = old
        self.new = new
        self.text = text
        self.cut = cut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .context
        old = try c.decodeIfPresent(Int.self, forKey: .old)
        new = try c.decodeIfPresent(Int.self, forKey: .new)
        text = try c.value(.text, or: "")
        cut = try c.value(.cut, or: false)
    }
}

/// One `@@` hunk.
public struct DiffHunk: Codable, Equatable, Hashable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    /// The text after the second `@@`: usually the enclosing function, like "function Header()". Nil when empty.
    public var context: String?
    public var lines: [DiffLine]
    /// Paging: this hunk carries on from the one that ended the previous page (`DiffPatch.merge`).
    public var continues: Bool

    public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String? = nil,
                lines: [DiffLine] = [], continues: Bool = false) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.context = context
        self.lines = lines
        self.continues = continues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        oldStart = try c.value(.oldStart, or: 0)
        oldCount = try c.value(.oldCount, or: 0)
        newStart = try c.value(.newStart, or: 0)
        newCount = try c.value(.newCount, or: 0)
        context = try c.decodeIfPresent(String.self, forKey: .context)
        lines = try c.value(.lines, or: [])
        continues = try c.value(.continues, or: false)
    }

    /// Changed lines in this hunk (added or removed).
    public var changes: Int { lines.filter { $0.kind != .context }.count }
}

/// One file's hunks, parsed from `git diff` output.
public struct DiffPatch: Codable, Equatable, Sendable {
    public var path: String
    public var hunks: [DiffHunk]
    /// Git said "Binary files … differ": nothing to show line by line.
    public var binary: Bool
    /// Lines in the new file, for the unchanged lines after the last hunk. Nil when unknown (or deleted).
    public var newLineCount: Int?

    public init(path: String, hunks: [DiffHunk] = [], binary: Bool = false, newLineCount: Int? = nil) {
        self.path = path
        self.hunks = hunks
        self.binary = binary
        self.newLineCount = newLineCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        hunks = try c.value(.hunks, or: [])
        binary = try c.value(.binary, or: false)
        newLineCount = try c.decodeIfPresent(Int.self, forKey: .newLineCount)
    }

    /// Unchanged lines before hunk `index` (after the previous one, or from the top for the first).
    public func gap(before index: Int) -> Int {
        guard hunks.indices.contains(index) else { return 0 }
        let hunk = hunks[index]
        // Counted on the new side: unchanged lines are the same on both, and an added file's old start is 0.
        guard index > 0 else { return max(0, hunk.newStart - 1) }
        let prev = hunks[index - 1]
        return max(0, hunk.newStart - (prev.newStart + prev.newCount))
    }

    /// Unchanged lines after the last hunk; nil when the file's length isn't known.
    public var gapAfterLast: Int? {
        guard let total = newLineCount else { return nil }
        guard let last = hunks.last else { return total }
        return max(0, total - (last.newStart + last.newCount - 1))
    }

    /// Every line, in order, across hunks: what paging counts.
    public var lineCount: Int { hunks.reduce(0) { $0 + $1.lines.count } }

    /// Lines `offset..<offset+limit` (counted across hunks), as hunks: a hunk cut at the start is marked
    /// `continues`. At most `maxBytes` of line text per page, but never fewer than one line.
    public func page(offset: Int, limit: Int, maxBytes: Int = DiffPatch.pageMaxBytes) -> (hunks: [DiffHunk], next: Int?) {
        var out: [DiffHunk] = []
        var seen = 0, taken = 0, bytes = 0
        let total = lineCount
        outer: for hunk in hunks {
            let end = seen + hunk.lines.count
            defer { seen = end }
            guard end > offset else { continue }
            let from = max(0, offset - seen)
            var piece = hunk
            piece.lines = []
            piece.continues = from > 0 || hunk.continues
            for line in hunk.lines[from...] {
                let size = line.text.utf8.count + 24
                if taken >= limit || (taken > 0 && bytes + size > maxBytes) {
                    if !piece.lines.isEmpty { out.append(piece) }
                    break outer
                }
                piece.lines.append(line)
                taken += 1
                bytes += size
            }
            out.append(piece)
        }
        let next = offset + taken
        return (out, next < total ? next : nil)
    }

    /// Lines per page sent to the phone.
    public static let pageLines = 200
    /// Line text per page: with the JSON around it, well under the relay's 500 KB page.
    public static let pageMaxBytes = 300_000

    /// Appends a later page's hunks: one marked `continues` joins the last hunk.
    public mutating func merge(_ more: [DiffHunk]) {
        for hunk in more {
            if hunk.continues, !hunks.isEmpty {
                hunks[hunks.count - 1].lines += hunk.lines
            } else {
                var h = hunk
                h.continues = false
                hunks.append(h)
            }
        }
    }
}

// MARK: Parsing

public enum DiffParser {
    /// Parses one file's `git diff` output (headers, then `@@` hunks). Lines that aren't part of a hunk are
    /// skipped; "\ No newline at end of file" is dropped.
    public static func parse(_ text: String, path: String) -> DiffPatch {
        var patch = DiffPatch(path: path)
        var current: DiffHunk?
        var old = 0, new = 0
        func flush() {
            if let current { patch.hunks.append(current) }
            current = nil
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = Substring(raw)
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.hasPrefix("@@") {
                flush()
                guard let header = hunkHeader(line) else { continue }
                current = header
                old = header.oldStart
                new = header.newStart
                continue
            }
            guard current != nil else {
                if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") { patch.binary = true }
                continue
            }
            guard let first = line.first else {
                // An empty line inside a hunk is a context line whose " " was stripped (some tools do), unless the
                // hunk already has all its lines.
                guard let hunk = current, old < hunk.oldStart + hunk.oldCount || new < hunk.newStart + hunk.newCount
                else { continue }
                current?.lines.append(DiffLine(kind: .context, old: old, new: new, text: ""))
                old += 1; new += 1
                continue
            }
            let body = String(line.dropFirst())
            let (text, cut) = body.count > DiffLine.maxText ? (String(body.prefix(DiffLine.maxText)), true) : (body, false)
            switch first {
            case "+":
                current?.lines.append(DiffLine(kind: .added, old: nil, new: new, text: text, cut: cut))
                new += 1
            case "-":
                current?.lines.append(DiffLine(kind: .removed, old: old, new: nil, text: text, cut: cut))
                old += 1
            case " ":
                current?.lines.append(DiffLine(kind: .context, old: old, new: new, text: text, cut: cut))
                old += 1; new += 1
            case "\\":
                continue
            default:
                // The next file's "diff --git" header: this file is done.
                flush()
            }
        }
        flush()
        return patch
    }

    /// "@@ -12,7 +12,9 @@ function Header()" → the hunk's ranges and context. A count left out is 1.
    static func hunkHeader(_ line: Substring) -> DiffHunk? {
        let parts = line.split(separator: "@@", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let ranges = parts[1].split(separator: " ")
        guard ranges.count >= 2, ranges[0].hasPrefix("-"), ranges[1].hasPrefix("+"),
              let (os, oc) = range(ranges[0].dropFirst()), let (ns, nc) = range(ranges[1].dropFirst()) else { return nil }
        let context = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespaces) : ""
        return DiffHunk(oldStart: os, oldCount: oc, newStart: ns, newCount: nc, context: context.isEmpty ? nil : context)
    }

    private static func range(_ s: Substring) -> (Int, Int)? {
        let bits = s.split(separator: ",", omittingEmptySubsequences: false)
        guard let start = Int(bits[0]) else { return nil }
        if bits.count > 1 { return Int(bits[1]).map { (start, $0) } }
        return (start, 1)
    }

    /// One `git diff --numstat -M -z` record set → files. Each record is "added\tremoved\tpath\0", or for a
    /// rename "added\tremoved\t\0old\0new\0". Binary files have "-" counts.
    public static func numstat(_ output: String) -> [(path: String, oldPath: String?, added: Int?, removed: Int?)] {
        var out: [(String, String?, Int?, Int?)] = []
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let head = fields.popFirst() {
            let record = head.drop { $0 == "\n" }
            guard !record.isEmpty else { continue }
            let cols = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard cols.count == 3 else { continue }
            let added = Int(cols[0]), removed = Int(cols[1])
            if cols[2].isEmpty {
                guard let old = fields.popFirst(), let new = fields.popFirst() else { break }
                out.append((new, old, added, removed))
            } else {
                out.append((String(cols[2]), nil, added, removed))
            }
        }
        return out
    }
}

// MARK: Folding and limits

public enum DiffRules {
    /// The island shows a diff up to this many files…
    public static let islandMaxFiles = 5
    /// …and this many changed lines, folded files not counted. Bigger opens the review window.
    public static let islandMaxLines = 300

    public static let lockfiles: Set<String> = [
        "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock",
        "Cargo.lock", "Gemfile.lock", "poetry.lock", "uv.lock", "Pipfile.lock", "composer.lock", "Podfile.lock",
        "Package.resolved", "go.sum", "flake.lock", "mix.lock", "pubspec.lock", "gradle.lockfile", "packages.lock.json",
    ]

    /// File names and suffixes that are almost always generated.
    static let generatedSuffixes = [
        ".min.js", ".min.css", ".js.map", ".css.map", ".pb.go", "_pb2.py", "_pb2_grpc.py", ".g.dart",
        ".freezed.dart", ".pbxproj", ".snap",
    ]
    static let generatedParts = [".generated.", "/__generated__/", "/__snapshots__/"]

    /// Why `path` starts folded, before line counts are looked at. `generatedByAttr`: `.gitattributes` marks it
    /// `linguist-generated`.
    public static func fold(path: String, status: DiffFile.Status, oldPath: String?, added: Int?, removed: Int?,
                            whitespaceOnly: Bool, generatedByAttr: Bool) -> DiffFile.Fold? {
        if added == nil || removed == nil { return .binary }
        let name = (path as NSString).lastPathComponent
        if lockfiles.contains(name) { return .lockfile }
        let slashed = "/" + path
        if generatedByAttr || generatedSuffixes.contains(where: { name.hasSuffix($0) })
            || generatedParts.contains(where: { slashed.contains($0) }) { return .generated }
        if status == .deleted { return .deleted }
        if status == .renamed, added == 0, removed == 0 { return .moved }
        if whitespaceOnly, (added ?? 0) + (removed ?? 0) > 0 { return .whitespace }
        return nil
    }

    /// Whether the island can show these files, or the review window should open instead.
    public static func fitsIsland(_ files: [DiffFile]) -> Bool {
        guard files.count <= islandMaxFiles else { return false }
        return files.filter { $0.fold == nil }.reduce(0) { $0 + $1.changedLines } <= islandMaxLines
    }
}

// MARK: Wire

/// Phone → Mac (an unsigned read, like `ConversationRequest`): a session's changed files, or one page of one
/// file's lines. Only the asking phone can open the reply.
public struct DiffRequest: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var sessionID: String
    public var scope: DiffScope
    /// Nil: the file list. Else that file's lines from `offset`.
    public var path: String?
    public var offset: Int
    /// The `DiffList.version` the file list came with, so every page compares the same two trees. Nil for a list.
    public var version: String?
    /// Every unchanged line too, not just 3 around each change.
    public var full: Bool

    public init(requestID: UUID = UUID(), sessionID: String, scope: DiffScope = .turn, path: String? = nil,
                offset: Int = 0, version: String? = nil, full: Bool = false) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.scope = scope
        self.path = path
        self.offset = offset
        self.version = version
        self.full = full
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(UUID.self, forKey: .requestID)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        scope = (try? c.decode(DiffScope.self, forKey: .scope)) ?? .turn
        path = try c.decodeIfPresent(String.self, forKey: .path)
        offset = try c.value(.offset, or: 0)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        full = try c.value(.full, or: false)
    }
}

/// The changed files between two trees.
public struct DiffList: Codable, Equatable, Sendable {
    public var files: [DiffFile]
    /// "<from tree>..<to tree>": pass it back in `DiffRequest.version` for this list's files.
    public var version: String
    /// What the diff starts from, for the screen: "Since this turn started", "Since main", "Since the last commit".
    public var base: String

    public init(files: [DiffFile], version: String, base: String) {
        self.files = files
        self.version = version
        self.base = base
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = try c.value(.files, or: [])
        version = try c.value(.version, or: "")
        base = try c.value(.base, or: "")
    }

    public var added: Int { files.reduce(0) { $0 + $1.added } }
    public var removed: Int { files.reduce(0) { $0 + $1.removed } }
}

/// Mac → phone: the answer to a `DiffRequest`: the list, or one page of a file.
public struct DiffReply: Codable, Equatable, Sendable {
    public enum Problem: String, Codable, Equatable, Sendable {
        /// The session is gone, on a server, or its folder isn't a git repository.
        case unavailable
        /// The list's trees are gone or the file isn't in them: ask for the list again.
        case stale
        /// Git failed or took too long.
        case failed
    }

    public var requestID: UUID
    public var sessionID: String
    public var scope: DiffScope
    public var list: DiffList?
    /// A file page: `hunks` hold its lines from the request's offset; the first may be marked `continues`.
    public var patch: DiffPatch?
    /// The offset to ask for next, nil when this page ends the file.
    public var nextOffset: Int?
    /// Lines in the whole file's diff (`DiffPatch.lineCount`), for "Load 200 more" and Jump to.
    public var totalLines: Int?
    public var problem: Problem?

    public init(requestID: UUID, sessionID: String, scope: DiffScope, list: DiffList? = nil, patch: DiffPatch? = nil,
                nextOffset: Int? = nil, totalLines: Int? = nil, problem: Problem? = nil) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.scope = scope
        self.list = list
        self.patch = patch
        self.nextOffset = nextOffset
        self.totalLines = totalLines
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(UUID.self, forKey: .requestID)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        scope = (try? c.decode(DiffScope.self, forKey: .scope)) ?? .turn
        list = try c.decodeIfPresent(DiffList.self, forKey: .list)
        patch = try c.decodeIfPresent(DiffPatch.self, forKey: .patch)
        nextOffset = try c.decodeIfPresent(Int.self, forKey: .nextOffset)
        totalLines = try c.decodeIfPresent(Int.self, forKey: .totalLines)
        problem = try? c.decodeIfPresent(Problem.self, forKey: .problem)
    }
}

// MARK: Words

extension DiffFile.Fold {
    /// Why it's folded, as the row says it: "Lockfile", "Whitespace only".
    public var label: String {
        switch self {
        case .lockfile: "Lockfile"
        case .generated: "Generated"
        case .deleted: "Deleted"
        case .moved: "Moved"
        case .whitespace: "Whitespace only"
        case .binary: "Binary"
        }
    }
}

/// A message about one line of a diff, from the Mac's comment box or the phone's touch and hold.
public enum DiffComment {
    /// "About src/Toggle.tsx line 20 (`label="Upside Down"`): say Upside Down mode here". `line` is the new-side
    /// number (the old side's for a removed line, said so); the code is trimmed and cut to 120 characters.
    public static func text(path: String, line: DiffLine, message: String) -> String {
        let number = line.new.map { "line \($0)" } ?? line.old.map { "removed line \($0)" } ?? "a line"
        var code = line.text.trimmingCharacters(in: .whitespaces)
        if code.count > 120 { code = String(code.prefix(119)) + "…" }
        let quoted = code.isEmpty ? "" : " (`\(code.replacingOccurrences(of: "`", with: "'"))`)"
        return "About \(path) \(number)\(quoted): \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
