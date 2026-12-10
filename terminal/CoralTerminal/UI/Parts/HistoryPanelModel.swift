import CoralParts
import Foundation
import Observation

/// V1.2 (docs/36 §14): what the History panel shows and does, apart from how it is drawn.
/// Every kept change, newest first, with who and when; the one picked shows its Before and After; Undo it or Restore
/// any older version; Back to Coral's own. Each is one commit of History's, so none asks first.
@MainActor
@Observable
final class HistoryPanelModel {
    /// What one side of Before and After shows.
    enum Side: Equatable {
        case loading
        /// The mod drawn as it was then (`ModVersion`).
        case drawing(PartNode, assets: [String: Data])
        /// "No board": the mod isn't there on this side (added, removed).
        case absent(String)
        /// Up to four changed files, each with what it was or became, and how many more.
        case files([String], more: Int)
        /// "This version didn't load".
        case words(String)
    }

    struct Boxes: Equatable {
        let row: String
        var before: Side
        var after: Side
    }

    /// The panel's keys while it shows; ⌘Z and ⇧⌘Z go on to the window.
    enum Key { case up, down, enter, escape, space }

    nonisolated static let page = 100
    nonisolated static let title = "History"
    nonisolated static let line = "Every change to your Coral, kept."
    nonisolated static let offWords = "History isn't running."
    nonisolated static let backWords = "Back to Coral's own"
    nonisolated static let undoWords = "Undo 1 change"
    nonisolated static let restoreWords = "Restore"
    nonisolated static let olderWords = "Show older"
    nonisolated static let firstSubject = "Your Coral as it was"
    nonisolated static let firstLine = "Kept by Coral the first time it ran"

    /// The rows as listed: a run of saves to one mod is one row (`PartHistory.runs`).
    private(set) var rows: [PartHistory.Row] = []
    /// Every commit read, one row each, newest first: what `rows` is folded from.
    private var commits: [PartHistory.Row] = [] {
        didSet { rows = PartHistory.runs(commits) }
    }
    private(set) var selected: String?
    /// More commits are behind the last row: "Show older".
    private(set) var hasOlder = false
    /// An undo, a restore or Back to Coral's own is on its way: the buttons wait.
    private(set) var running = false
    /// History isn't running here: no list and no buttons.
    private(set) var isOff = false
    private(set) var loaded = false
    private(set) var boxes: Boxes?

    @ObservationIgnored let history: PartHistory?
    /// The clock and calendar the time words are read with; tests set their own.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var calendar = Calendar.current
    @ObservationIgnored var locale = Locale.current
    /// What an action came to, said in the window's toast (`WorkspaceUI.sayHistory`).
    @ObservationIgnored var say: (Result<String, PartHistory.Refusal>) -> Void = { _ in }
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    @ObservationIgnored var close: () -> Void = {}
    /// Draws a mod as one commit holds it; nil lists the files instead.
    @ObservationIgnored var drawVersion: (@MainActor @Sendable (_ mod: String, _ commit: String) async -> ModVersion.Drawing)?
    /// A mod's name as the person reads it, held by `PartHistory.plain`.
    @ObservationIgnored var modName: (String) -> String = { id in
        PartHistory.plain(PartsManager.shared.parts[id]?.name ?? id, limit: 40) ?? "this mod"
    }
    @ObservationIgnored private var follower: UUID?
    @ObservationIgnored private var boxesTask: Task<Void, Never>?
    /// Set by an action: the next list selects its new tip.
    @ObservationIgnored private var selectTip = false
    /// An action is on its way: it reloads once when it is done, and History's word of its commit reloads nothing.
    @ObservationIgnored private var acting = false

    init(history: PartHistory?) {
        self.history = history
    }

    // MARK: The list

    /// Reads the newest commits, and follows History from here on: every commit it keeps reloads the list.
    func start(select id: String? = nil) async {
        guard let history, history.isRunning else {
            isOff = true
            loaded = true
            return
        }
        if follower == nil {
            follower = history.follow { [weak self] in
                guard let self, !self.acting else { return }
                Task { await self.reloadNewest() }
            }
        }
        await reload(select: id)
    }

    /// The panel goes: History is no longer followed, and no drawing goes on.
    func stop() {
        if let follower { history?.unfollow(follower) }
        follower = nil
        boxesTask?.cancel()
        boxesTask = nil
    }

    /// After a commit: only the rows above the tip are read, the rest stay. A tip History no longer lists (a start
    /// over) reads the list again.
    func reloadNewest() async {
        guard let history, let tip else { return await reload() }
        guard let newer = await history.rows(newerThan: tip) else { return await reload() }
        // Two reloads at once (History's word and an action's) read the same commits: each is listed once.
        let have = Set(commits.map(\.id))
        let added = newer.filter { !have.contains($0.id) }
        guard !added.isEmpty else { return }
        commits = added + commits
        let wanted = selectTip ? nil : selected
        selectTip = false
        select(row(holding: wanted)?.id ?? rows.first?.id)
    }

    func reload(select id: String? = nil) async {
        let limit = max(Self.page, commits.count)
        let known = Dictionary(commits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let history, let read = await history.rows(limit: limit, known: known) else {
            isOff = true
            loaded = true
            commits = []
            return
        }
        isOff = false
        commits = read
        hasOlder = read.count >= limit && read.last?.isFirst == false
        loaded = true
        let wanted = id ?? (selectTip ? nil : selected)
        selectTip = false
        select(row(holding: wanted)?.id ?? rows.first?.id)
    }

    /// "Show older": the next 100 behind the last row.
    func loadOlder() async {
        guard let history, let last = commits.last, let older = await history.rows(limit: Self.page, after: last.id) else { return }
        commits += older.filter { row in !commits.contains { $0.id == row.id } }
        hasOlder = older.count >= Self.page && commits.last?.isFirst == false
    }

    var tip: String? { commits.first?.id }

    /// The row a commit is: its own, or the run it is a save of (a run's id moves to its newest save as it grows).
    func row(holding id: String?) -> PartHistory.Row? {
        guard let id else { return nil }
        return rows.first { $0.id == id || $0.steps.contains(id) }
    }

    var selectedRow: PartHistory.Row? { rows.first { $0.id == selected } }

    func select(_ id: String?) {
        guard id != selected || boxes?.row != id else { return }
        selected = id
        loadBoxes()
    }

    /// ↑ and ↓.
    func move(by step: Int) {
        guard !rows.isEmpty else { return }
        let at = rows.firstIndex { $0.id == selected } ?? 0
        let next = min(max(at + step, 0), rows.count - 1)
        select(rows[next].id)
        if let row = selectedRow { announce(Self.spoken(row, selected: true, isTip: row.id == tip, now: now(), calendar: calendar, locale: locale)) }
    }

    /// The panel's keys. True when one was taken.
    @discardableResult
    func key(_ key: Key) -> Bool {
        switch key {
        case .up: move(by: -1)
        case .down: move(by: 1)
        case .enter:
            if let row = selectedRow { Task { await run(row) } }
        case .escape: close()
        case .space: announce(beforeAndAfter)
        }
        return true
    }

    // MARK: Actions

    /// What a row's button runs: the selected row's is Undo (Restore for the first commit), every other's Restore.
    enum Action: Equatable { case undo, restore }

    func action(for row: PartHistory.Row) -> Action {
        row.id == selected && !row.isFirst ? .undo : .restore
    }

    /// A row's button, or the foot's for the selected row. One at a time.
    func run(_ row: PartHistory.Row) async {
        guard let history, !running else { return }
        running = true
        acting = true
        let result = action(for: row) == .undo ? await history.undo(row) : await history.restore(row.id)
        running = false
        finish(result)
        await reloadNewest()
        acting = false
    }

    /// The foot's "Back to Coral's own".
    func backToDefault() async {
        guard let history, !running else { return }
        running = true
        acting = true
        let result = await history.backToDefault()
        running = false
        finish(result)
        await reloadNewest()
        acting = false
    }

    private func finish(_ result: Result<String, PartHistory.Refusal>) {
        // The new commit is the tip, and it is selected.
        if case .success = result { selectTip = true }
        say(result)
    }

    // MARK: Before and After

    private func loadBoxes() {
        boxesTask?.cancel()
        guard let row = selectedRow, let store = history?.store else {
            boxes = nil
            return
        }
        boxes = Boxes(row: row.id, before: .loading, after: .loading)
        let draw = drawVersion
        let name = row.mod.map(modName)
        boxesTask = Task { [weak self] in
            var sides: (before: Side, after: Side)?
            if let mod = row.mod, let name, let draw {
                // Both at once, each its own copy in the runner.
                async let then = row.parent == nil ? ModVersion.Drawing.missing : draw(mod, row.parent ?? "")
                async let now = draw(mod, row.id)
                let (before, after) = await (then, now)
                // A drawing that can't be made, on either side: the files.
                if before != .couldntDraw, after != .couldntDraw {
                    sides = (Self.side(before, name: name), Self.side(after, name: name))
                }
            }
            if sides == nil { sides = await Self.fileSides(row, store: store) }
            guard !Task.isCancelled, let self, let sides, self.selected == row.id else { return }
            self.boxes = Boxes(row: row.id, before: sides.before, after: sides.after)
        }
    }

    nonisolated static func side(_ drawing: ModVersion.Drawing, name: String) -> Side {
        switch drawing {
        case .drawn(let tree, let assets): .drawing(tree, assets: assets)
        case .missing: .absent("No \(name)")
        case .didntLoad: .words(ModVersion.didntLoadWords)
        case .couldntDraw: .words(ModVersion.couldntDrawWords)
        }
    }

    /// The files a commit changed, each with what it was before and what it became.
    nonisolated static func fileSides(_ row: PartHistory.Row, store: GitStore) async -> (before: Side, after: Side) {
        let added = Set(row.changes.added), deleted = Set(row.changes.deleted)
        let paths = (row.changes.added + row.changes.modified + row.changes.deleted).sorted()
        var before: [String] = [], after: [String] = []
        for path in paths.prefix(4) {
            if added.contains(path) || row.parent == nil {
                before.append(fileWords(path, gone: "not there"))
            } else if let parent = row.parent {
                before.append(fileWords(path, data: await store.data(path, at: parent), size: await store.fileSize(path, at: parent)))
            }
            if deleted.contains(path) {
                after.append(fileWords(path, gone: "removed"))
            } else {
                after.append(fileWords(path, data: await store.data(path, at: row.id), size: await store.fileSize(path, at: row.id)))
            }
        }
        let more = max(paths.count - 4, 0)
        return (.files(before, more: more), .files(after, more: more))
    }

    /// "kanban/view.tsx": a path's last two names, each held by `PartHistory.plain` (30 characters); "a file" when
    /// either can't be said, since a file's name is whatever an agent chose.
    nonisolated static func short(_ path: String) -> String {
        let names = path.split(separator: "/").suffix(2).map { PartHistory.plain(String($0), limit: 30) }
        guard !names.isEmpty, names.allSatisfy({ $0 != nil }) else { return "a file" }
        return names.compactMap { $0 }.joined(separator: "/")
    }

    /// "kanban/view.tsx · 42 lines", or its size when it is too large to read or no text ("12 KB").
    nonisolated static func fileWords(_ path: String, data: Data?, size: Int?) -> String {
        if let data, let text = String(data: data, encoding: .utf8) {
            let lines = lineCount(text)
            return "\(short(path)) · \(lines) \(lines == 1 ? "line" : "lines")"
        }
        guard let bytes = data?.count ?? size else { return short(path) }
        return "\(short(path)) · \(sizeWords(bytes))"
    }

    nonisolated static func fileWords(_ path: String, gone: String) -> String { "\(short(path)) · \(gone)" }

    nonisolated static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let breaks = text.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return text.hasSuffix("\n") ? breaks : breaks + 1
    }

    nonisolated static func sizeWords(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? "\(bytes / (1024 * 1024)) MB" : bytes >= 1024 ? "\(bytes / 1024) KB" : "\(bytes) bytes"
    }

    /// Space: what Before and After show, read out.
    var beforeAndAfter: String {
        guard let boxes else { return "Nothing picked" }
        let name = selectedRow?.mod.map(modName)
        return "Before: \(Self.spoken(boxes.before, name: name, then: true)). After: \(Self.spoken(boxes.after, name: name, then: false))."
    }

    nonisolated static func spoken(_ side: Side, name: String?, then: Bool) -> String {
        switch side {
        case .loading: "loading"
        case .drawing: "\(name ?? "the mod") as it \(then ? "was" : "became")"
        case .absent(let words), .words(let words): words
        case .files(let lines, let more): (lines + (more > 0 ? ["\(more) more"] : [])).joined(separator: ", ")
        }
    }

    // MARK: Words

    nonisolated static func letter(_ kind: PartHistory.Kind) -> String {
        switch kind {
        case .layout: "L"
        case .mod: "M"
        case .theme: "T"
        case .background: "B"
        case .font: "F"
        case .keys: "K"
        case .coral: "C"
        case .several: "·"
        }
    }

    nonisolated static func kindWord(_ kind: PartHistory.Kind) -> String {
        switch kind {
        case .layout: "Layout"
        case .mod: "A mod"
        case .theme: "Theme"
        case .background: "Background"
        case .font: "Font"
        case .keys: "Keys"
        case .coral: "Coral"
        case .several: "Several"
        }
    }

    nonisolated static func whoWords(_ who: PartHistory.Who) -> String {
        switch who {
        case .you: "you"
        case .outside: "changed outside Coral"
        case .coral: "Coral"
        }
    }

    nonisolated static func isFirstRun(_ row: PartHistory.Row) -> Bool {
        row.isFirst && row.subject == firstSubject
    }

    /// "A mod · changed outside Coral · 4 files", with "· 6 saves" for a run; the first commit's "Kept by Coral the
    /// first time it ran".
    nonisolated static func subtitle(_ row: PartHistory.Row) -> String {
        if isFirstRun(row) { return firstLine }
        let saves = row.saves > 1 ? " · \(row.saves) saves" : ""
        return "\(kindWord(row.kind)) · \(whoWords(row.who)) · \(row.files) \(row.files == 1 ? "file" : "files")\(saves)"
    }

    /// "10:31" today (24 or 12 hours as the Mac's locale has it), "Yesterday", else "Nov 14".
    nonisolated static func timeWords(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
            style.timeZone = calendar.timeZone
            return date.formatted(style)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var style = Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    func timeWords(_ row: PartHistory.Row) -> String {
        Self.timeWords(row.date, now: now(), calendar: calendar, locale: locale)
    }

    /// A row's button: "Undo 1 change" when it is selected ("Restore" for the first commit), nil for the tip that
    /// isn't (it shows "Now"), else "Restore".
    nonisolated static func buttonWords(_ row: PartHistory.Row, selected: Bool, isTip: Bool) -> String? {
        if selected { return row.isFirst ? restoreWords : undoWords }
        return isTip ? nil : restoreWords
    }

    func buttonWords(_ row: PartHistory.Row) -> String? {
        Self.buttonWords(row, selected: row.id == selected, isTip: row.id == tip)
    }

    /// The row as VoiceOver reads it: "Kanban added, a mod, changed outside Coral, 4 files, 10:22".
    nonisolated static func spoken(_ row: PartHistory.Row, selected: Bool, isTip: Bool, now: Date, calendar: Calendar,
                                   locale: Locale) -> String {
        let line = subtitle(row).replacingOccurrences(of: " · ", with: ", ")
        let lowered = line.prefix(1).lowercased() + line.dropFirst()
        var words = "\(row.subject), \(lowered), \(timeWords(row.date, now: now, calendar: calendar, locale: locale))"
        if isTip { words += ", now" }
        return words
    }

    func spoken(_ row: PartHistory.Row) -> String {
        Self.spoken(row, selected: row.id == selected, isTip: row.id == tip, now: now(), calendar: calendar, locale: locale)
    }
}
