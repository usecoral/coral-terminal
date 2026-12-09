import Foundation

// The changes view (Figma "Changes view · options", A in detail): what an agent changed, read as files of
// hunks. Plain values and pure logic, so the views stay thin and the rules are tested. A real tab's come from git
// (`GitChanges`, R.3); the Sample menu's from `SampleChanges`.

/// What the view compares. "This turn" is the default: only what the agent changed since your last message.
enum ChangeScope: String, CaseIterable, Sendable {
    case thisTurn, sinceLastLooked, uncommitted, branch

    var title: String {
        switch self {
        case .thisTurn: "This turn"
        case .sinceLastLooked: "Since you last looked"
        case .uncommitted: "Everything not committed"
        case .branch: "This branch vs main"
        }
    }
}

/// Who wrote a change, shown only where more than one writer is possible (Everything not committed).
struct ChangeAuthor: Hashable, Sendable {
    /// nil: you.
    var kind: AgentKind?
    /// "Codex 3", or "You".
    var name: String
    /// "turn 2 · 4 min ago"; nil for you.
    var when: String?

    static let you = ChangeAuthor(kind: nil, name: "You", when: nil)
}

struct DiffLine: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case context, added, removed }

    var kind: Kind
    /// The line's number in the old file; nil for an added line.
    var old: Int?
    /// The line's number in the new file; nil for a removed line.
    var new: Int?
    var text: String
    /// Character ranges of `text` that changed within the line (word highlights), as offsets in characters.
    var changed: [Range<Int>] = []

    /// The number a comment on this line points at: the new number, else the old one.
    var commentLine: Int { new ?? old ?? 0 }
}

/// One changed place: its header ("Line 40 · export async function search()") and its lines, context included.
struct Hunk: Hashable, Sendable {
    var header: String
    var lines: [DiffLine]
    var author: ChangeAuthor?

    var added: Int { lines.count { $0.kind == .added } }
    var removed: Int { lines.count { $0.kind == .removed } }
}

/// A file is hunks with folded unchanged code between them.
enum FileSegment: Hashable, Sendable {
    case hunk(Hunk)
    /// Unchanged lines between two hunks, folded until opened ("64 unchanged lines").
    case gap([DiffLine])
}

struct ChangedFile: Hashable, Sendable, Identifiable {
    enum Status: Hashable, Sendable {
        case modified, added, deleted
        case moved(from: String)

        var letter: String {
            switch self {
            case .modified: "M"
            case .added: "A"
            case .deleted: "D"
            case .moved: "R"
            }
        }
    }

    /// Why a file starts folded in the list, and what its row says instead of a diff.
    enum Fold: Hashable, Sendable {
        case none
        /// package-lock.json and the rest of Coral's `DiffRules.lockfiles`.
        case lockfile
        case generated
        /// More than `ChangedFile.largeLines` changed lines: "Show diff" opens it.
        case large
        /// No text diff; "48 KB → 51 KB".
        case binary(String)
        /// Git's diff of it was past what Coral Terminal reads (a real tab's huge change): its counts only.
        case unshown
    }

    var path: String
    var status: Status
    var segments: [FileSegment]
    var fold: Fold = .none
    /// Every writer of this file's changes, in order (Everything not committed); empty elsewhere.
    var authors: [ChangeAuthor] = []
    /// Git's own counts (`git diff --numstat`), for a real file: they stay right when its lines aren't all shown
    /// (too large to read, binary). Nil: counted from the hunks.
    var counted: Counts?

    struct Counts: Hashable, Sendable {
        var added: Int
        var removed: Int
    }

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    var hunks: [Hunk] {
        segments.compactMap { if case .hunk(let h) = $0 { h } else { nil } }
    }

    var added: Int { counted?.added ?? hunks.reduce(0) { $0 + $1.added } }
    var removed: Int { counted?.removed ?? hunks.reduce(0) { $0 + $1.removed } }

    /// "+38 −12", "+9", "−58"; a real minus.
    var counts: String { ChangeSet.counts(added: added, removed: removed) }

    /// Past this many changed lines a file opens folded (Coral's `DiffRules.islandMaxLines`).
    static let largeLines = 300
}

/// One scope's changes for one tab.
struct ChangeSet: Hashable, Sendable {
    var scope: ChangeScope
    var files: [ChangedFile]
    /// What ran after the changes, from hooks: "41 passed after these changes". Nil when nothing ran.
    var tests: String?

    var added: Int { files.reduce(0) { $0 + $1.added } }
    var removed: Int { files.reduce(0) { $0 + $1.removed } }
    /// The header chip's value: "+47 −12".
    var counts: String { Self.counts(added: added, removed: removed) }
    /// "2 files", "1 file".
    var fileCount: String { files.count == 1 ? "1 file" : "\(files.count) files" }

    static func counts(added: Int, removed: Int) -> String {
        switch (added, removed) {
        case (0, 0): "0"
        case (_, 0): "+\(added)"
        case (0, _): "\u{2212}\(removed)"
        default: "+\(added) \u{2212}\(removed)"
        }
    }
}

// MARK: Split view

/// One row of the side-by-side view: Before on the left, After on the right.
struct SplitRow: Hashable, Sendable {
    var left: DiffLine?
    var right: DiffLine?
}

extension Hunk {
    /// Side by side, as GitHub and VS Code pair them: a context line on both sides; a run of removed lines
    /// beside the run of added lines right after it, row by row, the shorter run padded with blanks. Added
    /// lines with no removed run before them sit alone on the right.
    var splitRows: [SplitRow] {
        var rows: [SplitRow] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.kind == .context {
                rows.append(SplitRow(left: line, right: line))
                i += 1
                continue
            }
            var removed: [DiffLine] = []
            while i < lines.count, lines[i].kind == .removed {
                removed.append(lines[i])
                i += 1
            }
            var added: [DiffLine] = []
            while i < lines.count, lines[i].kind == .added {
                added.append(lines[i])
                i += 1
            }
            for k in 0..<max(removed.count, added.count) {
                rows.append(SplitRow(left: k < removed.count ? removed[k] : nil,
                                     right: k < added.count ? added[k] : nil))
            }
        }
        return rows
    }
}

// MARK: The session

/// Where a change is: a file and the index of a hunk among that file's hunks.
struct ChangeRef: Hashable, Sendable {
    var path: String
    var hunk: Int
}

/// A comment on a line, waiting to go with the next message: "query.ts:45 · Cap it at 500, not 200".
struct LineComment: Hashable, Sendable, Identifiable {
    let id: UUID
    var path: String
    var line: Int
    var text: String

    /// The chip's text in the message box.
    var chip: String { "\((path as NSString).lastPathComponent):\(line) · \(text)" }
}

/// One tab's review: the scope, the open file, the focused change, what's viewed, undone and commented.
/// Pure: the views call these and animate; nothing here touches files (U undoes in the sample only).
struct ChangesSession: Sendable {
    /// Every scope's changes; the session shows `sets[scope]`.
    private(set) var sets: [ChangeScope: ChangeSet]
    private(set) var scope: ChangeScope = .thisTurn
    /// The file the diff column shows; nil when the scope has no files.
    private(set) var selectedPath: String?
    /// The change N, P, U and C act on, in the selected file.
    private(set) var focused: ChangeRef?
    private(set) var viewed: Set<String> = []
    /// Files marked viewed that changed again since ("Changed since you viewed").
    private(set) var changedSinceViewed: Set<String> = []
    /// Hunks that arrived while you watched ("2 new"), per file.
    private(set) var newHunks: [String: Int] = [:]
    /// Opened gaps, by file and segment index.
    private(set) var openGaps: Set<GapRef> = []
    /// Large files opened with "Show diff".
    private(set) var openedLarge: Set<String> = []
    private(set) var comments: [LineComment] = []
    /// Undone changes, newest last, so ⌘Z redoes the last one.
    private(set) var undone: [Undone] = []

    struct GapRef: Hashable, Sendable {
        var path: String
        var segment: Int
    }

    struct Undone: Hashable, Sendable {
        var scope: ChangeScope
        var path: String
        /// The segment index the hunk had, so redo puts it back in place.
        var segment: Int
        var hunk: Hunk
    }

    init(sets: [ChangeScope: ChangeSet]) {
        self.sets = sets
        // This turn when there is one; a real tab whose turn began before Coral Terminal heard it has none.
        scope = ChangeScope.allCases.first { sets[$0] != nil } ?? .thisTurn
        selectFirst()
    }

    var current: ChangeSet { sets[scope] ?? ChangeSet(scope: scope, files: []) }
    var selectedFile: ChangedFile? { selectedPath.flatMap { p in current.files.first { $0.path == p } } }

    // MARK: Scope and files

    mutating func setScope(_ scope: ChangeScope) {
        guard scope != self.scope else { return }
        self.scope = scope
        selectFirst()
    }

    mutating func select(_ path: String) {
        guard current.files.contains(where: { $0.path == path }) else { return }
        selectedPath = path
        focused = firstHunk(in: path)
    }

    /// J and K: the next or previous file in the list, stopping at the ends.
    mutating func moveFile(_ step: Int) {
        let files = current.files
        guard let path = selectedPath, let i = files.firstIndex(where: { $0.path == path }) else { return }
        let j = min(max(i + step, 0), files.count - 1)
        guard j != i else { return }
        select(files[j].path)
    }

    /// N and P: the next or previous change, crossing into the next or previous file (whose first or last
    /// change it lands on). Stops at the first and last change of the scope.
    mutating func moveChange(_ step: Int) {
        let order = current.files.flatMap { file in file.hunks.indices.map { ChangeRef(path: file.path, hunk: $0) } }
        guard !order.isEmpty else { return }
        guard let focused, let i = order.firstIndex(of: focused) else {
            self.focused = step > 0 ? order.first : order.last
            selectedPath = self.focused?.path
            return
        }
        let j = min(max(i + step, 0), order.count - 1)
        self.focused = order[j]
        selectedPath = order[j].path
    }

    mutating func focus(_ ref: ChangeRef) {
        guard hunk(ref) != nil else { return }
        focused = ref
        selectedPath = ref.path
    }

    // MARK: Viewed

    /// V. Marking viewed also clears "changed since you viewed".
    mutating func toggleViewed(_ path: String) {
        if viewed.contains(path) {
            viewed.remove(path)
        } else {
            viewed.insert(path)
            changedSinceViewed.remove(path)
            newHunks[path] = nil
        }
    }

    // MARK: Folds

    mutating func openGap(_ path: String, segment: Int) { openGaps.insert(GapRef(path: path, segment: segment)) }
    func isGapOpen(_ path: String, segment: Int) -> Bool { openGaps.contains(GapRef(path: path, segment: segment)) }
    mutating func openLarge(_ path: String) { openedLarge.insert(path) }

    // MARK: Undo

    /// U: takes the change out of the sample (in T3, puts back the lines this agent wrote this turn). Returns
    /// what was undone, for the toast and for the line the next message tells the agent.
    @discardableResult
    mutating func undo(_ ref: ChangeRef) -> Undone? {
        guard var set = sets[scope], let f = set.files.firstIndex(where: { $0.path == ref.path }),
              let s = segmentIndex(of: ref.hunk, in: set.files[f]),
              case .hunk(let hunk) = set.files[f].segments[s] else { return nil }
        set.files[f].segments.remove(at: s)
        // A gap left with no hunk after it (or two gaps side by side) folds into nothing: drop it.
        set.files[f].segments = Self.tidy(set.files[f].segments)
        sets[scope] = set
        let done = Undone(scope: scope, path: ref.path, segment: s, hunk: hunk)
        undone.append(done)
        let left = set.files[f].hunks.count
        focused = left == 0 ? nil : ChangeRef(path: ref.path, hunk: min(ref.hunk, left - 1))
        return done
    }

    /// ⌘Z after an undo: the change comes back where it was.
    @discardableResult
    mutating func redo() -> Undone? {
        guard let last = undone.popLast(), var set = sets[last.scope],
              let f = set.files.firstIndex(where: { $0.path == last.path }) else { return nil }
        let at = min(last.segment, set.files[f].segments.count)
        set.files[f].segments.insert(.hunk(last.hunk), at: at)
        sets[last.scope] = set
        if last.scope == scope {
            selectedPath = last.path
            focused = ChangeRef(path: last.path, hunk: set.files[f].segments[..<at].count { if case .hunk = $0 { true } else { false } })
        }
        return last
    }

    /// The line the next message carries after an undo: "I undid query.ts lines 113 to 114."
    static func undoNote(_ u: Undone) -> String {
        let numbers = u.hunk.lines.filter { $0.kind != .context }.compactMap { $0.new ?? $0.old }
        let name = (u.path as NSString).lastPathComponent
        guard let lo = numbers.min(), let hi = numbers.max() else { return "I undid a change in \(name)." }
        return lo == hi ? "I undid \(name) line \(lo)." : "I undid \(name) lines \(lo) to \(hi)."
    }

    // MARK: Comments

    mutating func addComment(path: String, line: Int, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        comments.append(LineComment(id: UUID(), path: path, line: line, text: trimmed))
    }

    mutating func removeComment(_ id: UUID) { comments.removeAll { $0.id == id } }
    mutating func clearComments() { comments.removeAll() }

    // MARK: Live (sample)

    /// The agent changed `path` again (Sample menu: "Agent edits again"): the hunk goes at the end, a viewed
    /// file loses its mark and says so, and the file counts it as new.
    mutating func agentEdited(_ path: String, adding hunk: Hunk, in scope: ChangeScope) {
        guard var set = sets[scope], let f = set.files.firstIndex(where: { $0.path == path }) else { return }
        set.files[f].segments.append(.hunk(hunk))
        sets[scope] = set
        if viewed.remove(path) != nil { changedSinceViewed.insert(path) }
        newHunks[path, default: 0] += 1
    }

    // MARK: Live (real)

    /// Git read the tab's changes again: every scope takes its new files, and what you were doing stays. The open
    /// scope, file and change stay while they still exist; a viewed file that changed loses its mark and says so; a
    /// file's hunks it didn't have before count as new. Comments stay; gaps opened in a file that changed close.
    /// Returns the new hunks, for their glow.
    @discardableResult
    mutating func update(_ newSets: [ChangeScope: ChangeSet]) -> [Hunk] {
        // A file is the same file in every scope; "changed" is read in the scope that shows.
        let before = Dictionary(current.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let shown = scope
        sets = newSets
        if sets[scope] == nil { scope = ChangeScope.allCases.first { sets[$0] != nil } ?? scope }
        // Another scope now: its files aren't "new", they were never compared.
        let sameScope = scope == shown
        let after = Dictionary(current.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var arrived: [Hunk] = []
        // A hunk is known by its lines' words, not their numbers: an edit above it moves it, it doesn't make it new.
        func words(_ h: Hunk) -> [String] { h.lines.map { "\($0.kind)\u{0}\($0.text)" } }
        for (path, file) in after where sameScope {
            let was = before[path]
            guard was != file else { continue }
            let known = Set((was?.hunks ?? []).map(words))
            let fresh = file.hunks.filter { !known.contains(words($0)) }
            arrived += fresh
            if !fresh.isEmpty { newHunks[path, default: 0] += fresh.count }
            guard was != nil else { continue }
            if viewed.remove(path) != nil { changedSinceViewed.insert(path) }
            openGaps = openGaps.filter { $0.path != path }
        }
        let everywhere = Set(sets.values.flatMap { $0.files.map(\.path) })
        viewed.formIntersection(everywhere)
        changedSinceViewed.formIntersection(everywhere)
        newHunks = newHunks.filter { everywhere.contains($0.key) }
        if let path = selectedPath, after[path] != nil {
            if let focused, hunk(focused) == nil { self.focused = nil }
            if focused == nil { focused = firstHunk(in: path) }
        } else {
            selectFirst()
        }
        return arrived
    }

    // MARK: Helpers

    func hunk(_ ref: ChangeRef) -> Hunk? {
        guard let file = current.files.first(where: { $0.path == ref.path }) else { return nil }
        let hunks = file.hunks
        return hunks.indices.contains(ref.hunk) ? hunks[ref.hunk] : nil
    }

    private mutating func selectFirst() {
        selectedPath = current.files.first?.path
        focused = selectedPath.flatMap(firstHunk(in:))
    }

    private func firstHunk(in path: String) -> ChangeRef? {
        guard let file = current.files.first(where: { $0.path == path }), !file.hunks.isEmpty else { return nil }
        return ChangeRef(path: path, hunk: 0)
    }

    private func segmentIndex(of hunk: Int, in file: ChangedFile) -> Int? {
        var seen = -1
        for (i, segment) in file.segments.enumerated() {
            if case .hunk = segment { seen += 1 }
            if seen == hunk, case .hunk = segment { return i }
        }
        return nil
    }

    /// No gap at either end and never two gaps in a row (their lines join).
    static func tidy(_ segments: [FileSegment]) -> [FileSegment] {
        var out: [FileSegment] = []
        for segment in segments {
            if case .gap(let lines) = segment, case .gap(let before)? = out.last {
                out[out.count - 1] = .gap(before + lines)
            } else {
                out.append(segment)
            }
        }
        while case .gap? = out.first { out.removeFirst() }
        while case .gap? = out.last { out.removeLast() }
        return out
    }
}

// MARK: Pane and chat widths (A ↔ B)

/// The divider between the chat and the changes pane (Figma "A ↔ B", 751:2659). Dragging past the chat's
/// smallest width by `collapseOvershoot` and letting go makes Changes full width (B), as a macOS split view
/// collapses a pane dragged past its minimum.
enum ChangesSplitMath {
    /// The chat's smallest width: the message box and an ask card still fit.
    static let chatMin: CGFloat = 360
    static let paneMin: CGFloat = 420
    /// The first time, before any drag.
    static let chatDefault: CGFloat = 470
    static let collapseOvershoot: CGFloat = 80
    static let divider: CGFloat = 1

    /// Both fit side by side; narrower canvases show Changes full width without changing the stored choice.
    static func fits(canvas width: CGFloat) -> Bool { width >= chatMin + paneMin + divider }

    /// The chat's width in a canvas `width` wide, for the pane width the user left (nil: the default).
    static func chatWidth(canvas width: CGFloat, paneWidth: CGFloat?) -> CGFloat {
        let wanted = paneWidth.map { width - $0 - divider } ?? chatDefault
        return min(max(wanted, chatMin), max(chatMin, width - paneMin - divider))
    }

    /// The pane width to remember after a drag ends with the chat at `chat`.
    static func paneWidth(canvas width: CGFloat, chat: CGFloat) -> CGFloat { width - chat - divider }

    struct Drag: Equatable, Sendable {
        var chat: CGFloat
        /// Past the breakpoint: letting go makes Changes full width.
        var collapsing: Bool
    }

    /// The chat's width while dragging: it follows the pointer between its minimum and the pane's, and
    /// stays at its minimum while the pointer goes further; `collapseOvershoot` past that, letting go collapses.
    static func drag(startChat: CGFloat, dx: CGFloat, canvas width: CGFloat) -> Drag {
        let proposed = startChat + dx
        let maxChat = max(chatMin, width - paneMin - divider)
        if proposed >= chatMin { return Drag(chat: min(proposed, maxChat), collapsing: false) }
        return Drag(chat: chatMin, collapsing: chatMin - proposed >= collapseOvershoot)
    }
}
