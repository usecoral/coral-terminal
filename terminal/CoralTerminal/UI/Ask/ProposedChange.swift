import CoralKit
import Darwin
import Foundation

/// What a file on disk holds, as the file-change card may read it.
enum DiskText: Equatable, Sendable {
    case missing
    case text(String)
    case binary(bytes: Int)
    /// Not looked at: outside the agent's folder, too big, not a regular file, or unreadable.
    case notRead
}

/// Reads the files a held change touches, for line numbers and the facts about whole files (Figma "A2 cases",
/// 739:2230). Injected, so the tests need no disk.
struct ChangeDisk: Sendable {
    /// `path` is absolute.
    var read: @Sendable (_ path: String) -> DiskText
    /// Git can bring `path` back as it is now: tracked, and unchanged since the last commit. Nil when git can't say.
    var isCommitted: @Sendable (_ path: String, _ folder: String) async -> Bool?

    /// The most a card reads of one file.
    static let maxBytes = 2_000_000
    /// Bytes looked at for a NUL, as git decides a file is binary.
    static let binaryProbe = 8_000

    static let none = ChangeDisk(read: { _ in .notRead }, isCommitted: { _, _ in nil })

    /// The Mac's disk, read only inside `folder` (the agent's own), so a card never makes macOS ask for a folder in
    /// Coral Terminal's name and never shows a file the agent's work doesn't hold. Regular files only, opened without
    /// blocking, at most `maxBytes`.
    static func live(folder: String?) -> ChangeDisk {
        let root = folder.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardized.path }
        return ChangeDisk(read: { path in
            guard let root else { return .notRead }
            return readInside(root: root, path: path)
        }, isCommitted: { path, folder in
            await committed(path, folder: folder)
        })
    }

    static func readInside(root: String, path: String) -> DiskText {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized.path
        let base = root.hasSuffix("/") ? root : root + "/"
        guard resolved.hasPrefix(base) else { return .notRead }
        let fd = open(resolved, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 { return errno == ENOENT ? .missing : .notRead }
        defer { close(fd) }
        // What was opened, not what the path said a moment ago: a folder swapped for a link in between can't lead out.
        // Both sides as the kernel names them (Foundation drops "/private" from "/private/var").
        var real = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard let realRoot = realpath(root, nil).map({ p -> String in defer { free(p) }; return String(cString: p) }),
              fcntl(fd, F_GETPATH, &real) != -1,
              String(cString: real).hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/") else { return .notRead }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .notRead }
        let size = Int(info.st_size)
        // Too big to read here: the card shows what the agent sent, never only a size.
        guard size <= maxBytes else { return .notRead }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { raw -> Int in
            var total = 0
            while total < size {
                let n = Darwin.read(fd, raw.baseAddress! + total, size - total)
                if n <= 0 { break }
                total += n
            }
            return total
        }
        guard got == size else { return .notRead }
        if data.prefix(binaryProbe).contains(0) { return .binary(bytes: size) }
        guard let text = String(data: data, encoding: .utf8) else { return .binary(bytes: size) }
        return .text(text)
    }

    /// Tracked, and the file's bytes are the last commit's: `git rev-parse HEAD:./path` against `git hash-object
    /// --no-filters`. Neither runs anything the repo configures (no clean filters, diff drivers, fsmonitor or hooks);
    /// git runs as /usr/bin/git with `-C`, never in a shell. A file kept through a filter (Git LFS) reads as not
    /// committed, the careful side. Nil when git can't say.
    private static func committed(_ path: String, folder: String) async -> Bool? {
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        guard path.hasPrefix(base) else { return nil }
        let relative = String(path.dropFirst(base.count))
        let git = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", folder]
        guard let head = await ConnectionsReader.runCLI(Worktrees.git, git + ["rev-parse", "--verify", "--quiet",
                                                                             "HEAD:./" + relative], .seconds(5))
        else { return nil }
        // Not in the last commit (or no commit at all): git can't bring it back.
        guard head.status == 0 else { return head.status == 1 ? false : nil }
        guard let now = await ConnectionsReader.runCLI(Worktrees.git, git + ["hash-object", "--no-filters", "--", path],
                                                       .seconds(5)), now.status == 0 else { return nil }
        return head.out.trimmingCharacters(in: .whitespacesAndNewlines)
            == now.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A held file change as the card shows it, worked out against the file on disk (off the main thread): real line
/// numbers, hunks and folded gaps, and the plain facts a person checks before saying yes. Claude Code sends Edit,
/// MultiEdit or Write; Codex one `apply_patch` that adds, updates, deletes and moves files. Every line shown goes
/// through `HeldAskCard.displaySafe`.
enum ProposedChange {
    /// The card for `tool` with `input`, or nil for a tool that isn't a file change. `agent` names who sent it in
    /// "Showing what Claude sent".
    static func build(tool: String, input: JSONValue, cwd: String?, alwaysTitle: String?, agent: String,
                      disk: ChangeDisk) async -> FileChangeAsk? {
        switch tool {
        case "Edit", "MultiEdit":
            guard let path = input["file_path"]?.string else { return nil }
            let edits: [(old: String, new: String, all: Bool)] = tool == "Edit"
                ? [(input["old_string"]?.string ?? "", input["new_string"]?.string ?? "", input["replace_all"]?.bool ?? false)]
                : (input["edits"]?.array ?? []).map {
                    ($0["old_string"]?.string ?? "", $0["new_string"]?.string ?? "", $0["replace_all"]?.bool ?? false)
                }
            return edit(path: path, edits: edits, cwd: cwd, alwaysTitle: alwaysTitle, agent: agent, disk: disk,
                        input: input, tool: tool)
        case "Write":
            guard let path = input["file_path"]?.string else { return nil }
            return write(path: path, content: input["content"]?.string ?? "", cwd: cwd, alwaysTitle: alwaysTitle,
                         disk: disk)
        case "apply_patch":
            guard let patch = input["command"]?.string ?? input["patch"]?.string else { return nil }
            return await applyPatch(patch, cwd: cwd, alwaysTitle: alwaysTitle, agent: agent, disk: disk)
        default:
            return nil
        }
    }

    // MARK: Claude Code

    private static func edit(path: String, edits: [(old: String, new: String, all: Bool)], cwd: String?,
                             alwaysTitle: String?, agent: String, disk: ChangeDisk, input: JSONValue,
                             tool: String) -> FileChangeAsk {
        let full = absolute(path, cwd: cwd)
        let shown = shownPath(path, cwd: cwd)
        let unplaced = FileChangeAsk(file: shown, diff: HeldAskCard.editDiff(tool: tool, input: input),
                                     alwaysTitle: alwaysTitle)
        guard case .text(let text) = disk.read(full) else { return unplaced }
        var after = text
        var matches = 0
        for e in edits {
            guard !e.old.isEmpty, after.contains(e.old) else {
                var card = unplaced
                card.note = "Couldn\u{2019}t find this text in the file now. Showing what \(agent) sent."
                return card
            }
            if e.all {
                matches += after.components(separatedBy: e.old).count - 1
                after = after.replacingOccurrences(of: e.old, with: e.new)
            } else if let r = after.range(of: e.old) {
                after.replaceSubrange(r, with: e.new)
            }
        }
        var card = diffed(old: text, new: after, path: shown, action: .edit, alwaysTitle: alwaysTitle) ?? unplaced
        if matches > 1, card.note == nil { card.note = "Replaces all \(matches) matches." }
        return card
    }

    private static func write(path: String, content: String, cwd: String?, alwaysTitle: String?,
                              disk: ChangeDisk) -> FileChangeAsk {
        let shown = shownPath(path, cwd: cwd)
        let newLines = safeLines(content)
        switch disk.read(absolute(path, cwd: cwd)) {
        case .missing:
            let file = ChangedFile(path: shown, status: .added, segments: LineDiff.added(newLines))
            return FileChangeAsk(action: .create, files: [file], alwaysTitle: alwaysTitle, placed: true)
        case .text(let old):
            guard var card = diffed(old: old, new: content, path: shown, action: .rewrite, alwaysTitle: alwaysTitle)
            else { break }
            if card.note == nil {
                let total = LineDiff.lines(old).count
                let changes = max(card.added, card.removed)
                card.note = changes == 0 ? "Writes the text the file already has."
                    : "Replaces all \(total) lines. Only \(changes) \(changes == 1 ? "line really changes" : "lines really change")."
            }
            return card
        case .binary(let bytes):
            let file = ChangedFile(path: shown, status: .modified, segments: [], fold: .binary(size(bytes)))
            return FileChangeAsk(action: .rewrite, files: [file], alwaysTitle: alwaysTitle, placed: true)
        case .notRead:
            break
        }
        let file = ChangedFile(path: shown, status: .modified, segments: unnumbered(newLines.map { ("+", $0) }))
        return FileChangeAsk(action: .write, files: [file], alwaysTitle: alwaysTitle)
    }

    /// `old` to `new` as one file's card: nil past `LineDiff.maxLines`. Changes of spaces and line endings only say
    /// so instead of a wall of lines that look the same.
    private static func diffed(old: String, new: String, path: String, action: FileChangeAsk.Action,
                               alwaysTitle: String?) -> FileChangeAsk? {
        // Diffed as written, shown made safe: a change far along a long line still counts.
        let a = LineDiff.lines(old), b = LineDiff.lines(new)
        guard let segments = LineDiff.segments(old: a, new: b) else { return nil }
        let file = ChangedFile(path: path, status: .modified, segments: displayed(segments))
        var card = FileChangeAsk(action: action, files: [file], alwaysTitle: alwaysTitle, placed: true)
        if old != new, Self.squeezed(a) == Self.squeezed(b) { card.note = "Only spaces and line endings change." }
        return card
    }

    private static func squeezed(_ lines: [String]) -> [String] {
        lines.map { $0.filter { !$0.isWhitespace } }.filter { !$0.isEmpty }
    }

    // MARK: Codex

    /// One file of an `apply_patch`.
    struct PatchFile: Equatable {
        enum Op: Equatable {
            /// The new file's lines.
            case add([String])
            case delete
            /// Each chunk's anchor ("@@ def search():") and its lines, each starting with " ", "-" or "+".
            case update(chunks: [(anchor: String?, lines: [String])], moveTo: String?)

            static func == (a: Op, b: Op) -> Bool {
                switch (a, b) {
                case (.add(let x), .add(let y)): x == y
                case (.delete, .delete): true
                case (.update(let x, let m), .update(let y, let n)):
                    m == n && x.count == y.count && zip(x, y).allSatisfy { $0.anchor == $1.anchor && $0.lines == $1.lines }
                default: false
                }
            }
        }

        var path: String
        var op: Op
    }

    /// The files of a Codex patch ("*** Begin Patch" … "*** End Patch"), in order.
    static func parsePatch(_ patch: String) -> [PatchFile] {
        var files: [PatchFile] = []
        var current: PatchFile?
        var chunks: [(anchor: String?, lines: [String])] = []
        var moveTo: String?
        func flush() {
            guard var file = current else { return }
            if case .update = file.op { file.op = .update(chunks: chunks, moveTo: moveTo) }
            files.append(file)
            current = nil
            chunks = []
            moveTo = nil
        }
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : String(raw)
            if let path = line.dropping("*** Add File: ") {
                flush()
                current = PatchFile(path: path, op: .add([]))
            } else if let path = line.dropping("*** Delete File: ") {
                flush()
                current = PatchFile(path: path, op: .delete)
            } else if let path = line.dropping("*** Update File: ") {
                flush()
                current = PatchFile(path: path, op: .update(chunks: [], moveTo: nil))
            } else if let path = line.dropping("*** Move to: ") {
                moveTo = path
            } else if line.hasPrefix("***") {
                continue
            } else if line.hasPrefix("@@") {
                let anchor = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                chunks.append((anchor.isEmpty ? nil : anchor, []))
            } else if var file = current {
                switch file.op {
                case .add(var lines):
                    if line.hasPrefix("+") { lines.append(String(line.dropFirst())) }
                    file.op = .add(lines)
                    current = file
                case .update:
                    guard let sign = line.first, sign == " " || sign == "-" || sign == "+" else {
                        // A blank line inside a chunk is an unchanged empty line.
                        if line.isEmpty, !chunks.isEmpty { chunks[chunks.count - 1].lines.append(" ") }
                        continue
                    }
                    if chunks.isEmpty { chunks.append((nil, [])) }
                    chunks[chunks.count - 1].lines.append(line)
                case .delete:
                    continue
                }
            }
        }
        flush()
        return files
    }

    /// `text`'s lines with each chunk applied in order, as Codex applies them: the chunk's old lines (unchanged and
    /// removed) found at or after the last chunk, after its anchor line when it names one, first exactly and then
    /// ignoring trailing spaces. Nil when a chunk can't be placed.
    static func apply(_ chunks: [(anchor: String?, lines: [String])], to text: [String]) -> [String]? {
        var out = text
        var cursor = 0
        for chunk in chunks {
            if let anchor = chunk.anchor,
               let at = (cursor..<out.count).first(where: { out[$0].trimmingCharacters(in: .whitespaces) == anchor }) {
                cursor = at + 1
            }
            let old = chunk.lines.filter { !$0.hasPrefix("+") }.map { String($0.dropFirst()) }
            let new = chunk.lines.filter { !$0.hasPrefix("-") }.map { String($0.dropFirst()) }
            guard !old.isEmpty else {
                out.insert(contentsOf: new, at: out.count)
                cursor = out.count
                continue
            }
            func find(_ same: (String, String) -> Bool) -> Int? {
                guard out.count >= old.count, cursor <= out.count - old.count else { return nil }
                return (cursor...(out.count - old.count)).first { i in
                    old.indices.allSatisfy { same(out[i + $0], old[$0]) }
                }
            }
            guard let at = find(==) ?? find({ $0.trimmingTrailingSpaces == $1.trimmingTrailingSpaces }) else { return nil }
            out.replaceSubrange(at..<(at + old.count), with: new)
            cursor = at + new.count
        }
        return out
    }

    private static func applyPatch(_ patch: String, cwd: String?, alwaysTitle: String?, agent: String,
                                   disk: ChangeDisk) async -> FileChangeAsk? {
        let parsed = parsePatch(patch)
        guard !parsed.isEmpty else { return nil }
        var files: [ChangedFile] = []
        var placed = true
        var deletedNote: String?
        for p in parsed {
            let shown = shownPath(p.path, cwd: cwd)
            let full = absolute(p.path, cwd: cwd)
            switch p.op {
            case .add(let lines):
                files.append(ChangedFile(path: shown, status: .added, segments: LineDiff.added(lines.map(safe))))
            case .delete:
                var file = ChangedFile(path: shown, status: .deleted, segments: [])
                switch disk.read(full) {
                case .text(let text): file.segments = LineDiff.removed(safeLines(text))
                case .binary(let bytes): file.fold = .binary(size(bytes))
                default: placed = false
                }
                if parsed.count == 1, let cwd {
                    deletedNote = switch await disk.isCommitted(full, cwd) {
                    case true?: "The file goes away. Git can bring it back."
                    case false?: "The file goes away. It isn\u{2019}t committed yet, so git can\u{2019}t bring it back."
                    case nil: "The file goes away."
                    }
                }
                files.append(file)
            case .update(let chunks, let moveTo):
                let status: ChangedFile.Status = moveTo.map { _ in .moved(from: shown) } ?? .modified
                let path = moveTo.map { shownPath($0, cwd: cwd) } ?? shown
                let onDisk = disk.read(full)
                if case .text(let text) = onDisk, let after = apply(chunks, to: LineDiff.lines(text)),
                   let segments = LineDiff.segments(old: LineDiff.lines(text), new: after) {
                    files.append(ChangedFile(path: path, status: status, segments: displayed(segments)))
                } else if case .binary(let bytes) = onDisk {
                    files.append(ChangedFile(path: path, status: status, segments: [], fold: .binary(size(bytes))))
                } else {
                    placed = false
                    let lines = chunks.flatMap(\.lines).map { (String($0.prefix(1)), String($0.dropFirst())) }
                    files.append(ChangedFile(path: path, status: status, segments: unnumbered(lines)))
                }
            }
        }
        files = files.map(folded)
        let action: FileChangeAsk.Action = if files.count > 1 {
            .several
        } else {
            switch files[0].status {
            case .added: .create
            case .deleted: .delete
            default: .edit
            }
        }
        var card = FileChangeAsk(action: action, files: files, alwaysTitle: action == .delete ? nil : alwaysTitle,
                                 placed: placed)
        card.note = deletedNote
        if !placed, deletedNote == nil, action != .several {
            card.note = "Couldn\u{2019}t find this text in the file now. Showing what \(agent) sent."
        }
        return card
    }

    /// Lockfiles and generated files fold, as Coral's island and review window fold them (`DiffRules`).
    private static func folded(_ file: ChangedFile) -> ChangedFile {
        guard case .none = file.fold else { return file }
        var out = file
        let status: DiffFile.Status = switch file.status {
        case .added: .added
        case .deleted: .deleted
        case .moved: .renamed
        case .modified: .modified
        }
        switch DiffRules.fold(path: file.path, status: status, oldPath: nil, added: file.added, removed: file.removed,
                              whitespaceOnly: false, generatedByAttr: false) {
        case .lockfile?: out.fold = .lockfile
        case .generated?: out.fold = .generated
        default: break
        }
        return out
    }

    // MARK: Pieces

    private static func absolute(_ path: String, cwd: String?) -> String {
        URL(fileURLWithPath: path, relativeTo: cwd.map { URL(fileURLWithPath: $0, isDirectory: true) })
            .absoluteURL.standardized.path
    }

    private static func shownPath(_ path: String, cwd: String?) -> String {
        HeldAskCard.displaySafe(HeldAskCard.shownPath(path, cwd: cwd) ?? path, limit: 200)
    }

    private static func safe(_ line: String) -> String {
        HeldAskCard.displaySafe(line, maxRun: nil, limit: HeldAskCard.maxDiffLineLength)
    }

    private static func safeLines(_ text: String) -> [String] { LineDiff.lines(text).map(safe) }

    /// Segments as the card shows them, each line and header made safe. A line that had to change to be shown
    /// loses its highlight: its characters moved.
    private static func displayed(_ segments: [FileSegment]) -> [FileSegment] {
        func fix(_ line: DiffLine) -> DiffLine {
            var out = line
            let text = safe(line.text)
            if text != line.text {
                out.text = text
                out.changed = []
            }
            return out
        }
        return segments.map { segment in
            switch segment {
            case .hunk(var hunk):
                hunk.header = HeldAskCard.displaySafe(hunk.header, limit: 120)
                hunk.lines = hunk.lines.map(fix)
                return .hunk(hunk)
            case .gap(let lines):
                return .gap(lines.map(fix))
            }
        }
    }

    /// Lines with no place in a file (what the agent sent, signs as given): one hunk, no numbers, at most
    /// `HeldAskCard.maxDiffLines` and a last line that counts the rest.
    static func unnumbered(_ lines: [(sign: String, text: String)]) -> [FileSegment] {
        var rows = lines.prefix(HeldAskCard.maxDiffLines).map { sign, text in
            DiffLine(kind: sign == "+" ? .added : sign == "-" ? .removed : .context, old: nil, new: nil, text: safe(text))
        }
        if lines.count > HeldAskCard.maxDiffLines {
            rows.append(DiffLine(kind: .context, old: nil, new: nil,
                                 text: "\u{2026} +\(lines.count - HeldAskCard.maxDiffLines) more lines"))
        }
        return rows.isEmpty ? [] : [.hunk(Hunk(header: "", lines: rows))]
    }

    /// "48 KB", "1.2 MB".
    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

private extension String {
    func dropping(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) : nil
    }

    var trimmingTrailingSpaces: Substring {
        var s = Substring(self)
        while let last = s.last, last == " " || last == "\t" { s = s.dropLast() }
        return s
    }
}
