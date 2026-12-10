import CoralParts
import Foundation
import os

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "history")

/// V1.1 (docs/36 §14): History, wired. Every change to the person's Coral (by them, by an agent, by an
/// editor, by Coral) is kept as one commit in `GitStore`, and can be undone, redone and put back. Nothing is ever
/// lost: an undo, a redo, a restore and Back to default are each one new commit.
///
/// The git dir is Coral's own, beside the Config folder and never inside it (`History/`, made 0700); the work tree is
/// the Config folder, and only the places `PartFiles` and `ConfigFolder` name are kept, without what Coral writes
/// beside a mod or a layout for itself and without any dot file (`except`). A change is kept once its files have been
/// quiet for a few seconds (`quiet`), so an agent's run of saves is one step.
///
/// Every commit runs on the store's actor, never the main thread, and one at a time (`enqueue`). A commit that fails
/// is logged once with its reason and not tried again until the next change: History never stops Coral from
/// starting or a mod from loading.
@MainActor
final class PartHistory {
    /// The app's: its Config folder and `History/` beside it. Started where Parts run (`PartsManager.isAvailable`).
    static let shared = PartHistory(folder: .app)

    /// Who made a change, as its `Who:` trailer says.
    enum Who: String, Sendable {
        /// One of Coral's windows or menus wrote it: the person's own doing.
        case you
        /// Anything else: an agent, an editor, a copy from Finder.
        case outside
        /// Coral on its own: the first commit, Back to default, a start over.
        case coral
    }

    /// What a commit is, as its `Action:` trailer says.
    enum Action: String, Sendable {
        case change, undo, redo, restore
        case toDefault = "default"
    }

    /// A commit History made.
    struct Kept: Equatable, Sendable {
        let id: String
        let subject: String
        let who: Who
        let action: Action
        let changes: GitStore.Changes
        /// The mods whose own files changed, by id (a mod set aside as `<id>.previous` counts as its id).
        let mods: [String]
    }

    /// Why an undo, a redo or a restore changed nothing, in words for a toast.
    struct Refusal: Error, Equatable, Sendable {
        let words: String
    }

    /// What one try at a commit came to.
    private enum Outcome {
        case kept(Kept)
        /// The folder is as the newest commit has it.
        case nothing
        case failed(String)
    }

    /// History's folder past this many bytes starts over before its next commit.
    static let sizeCap = 1024 * 1024 * 1024
    static let startedOverWords = "History started over: it reached 1 GB."

    let folder: ConfigFolder
    let gitDir: URL
    /// How long the files stay unchanged before a change is kept. Tests make it short.
    var quiet: Duration
    /// How long the launch waits for the commit of what changed while Coral was closed, before Coral's own writes of
    /// this start. Past it, launch goes on and the commit finishes on its own.
    var launchWait: Duration = .milliseconds(300)
    /// History's folder past this starts over (`sizeCap`). Tests make it small.
    var sizeCap = PartHistory.sizeCap
    /// Told of every commit History makes (the window shows a toast for a mod's change, `WorkspaceUI.historyKept`).
    var onKept: (@MainActor (Kept) -> Void)?
    /// Told once a run that History started over because it reached its cap.
    var onStartedOver: (@MainActor () -> Void)?
    /// What to call a view in a layout's words (`LayoutChange.words`).
    var viewName: @MainActor (String) -> String = { id in
        YoursChipModel.label(chip: nil, name: PartsManager.shared.parts[id]?.name ?? id)
    }
    /// Back to default's layout half: Coral's own layout chosen, through the settings that write `layout.json`.
    var chooseCoralsOwn: @MainActor () -> Void = { _ = YoursLayout.shared.choose(nil) }
    /// V1.2: the version of each mod the person last kept, while a change from outside is on it (the changed bar).
    let baselines: HistoryBaselines

    private(set) var store: GitStore?
    /// Whether the launch commit was made before `start` returned (`launchWait`).
    private(set) var launchedInTime = false
    private var watcher: FolderWatcher?
    private var timer: Task<Void, Never>?
    /// The last piece of work queued: each waits for the one before it.
    private var last: Task<Void, Never>?
    /// The commits undone since the last change that was no undo, newest last: what Redo puts back.
    private var redoStack: [Redo] = []

    /// What Redo puts back: one commit file by file, or a run of saves to one mod (`run`), whose mod goes back to the
    /// run's last save.
    private struct Redo {
        let id: String
        let subject: String
        var run: (mod: String, before: String)? = nil
    }
    /// A restore is on its way: another is refused rather than queued.
    private(set) var restoring = false
    /// What History itself last wrote at each path it put back, by git blob id ("" where it took the file away): a
    /// layout whose bytes are exactly these is followed by the window without a toast of its own.
    private var wroteHere: [String: String] = [:]
    /// Whether a start over at the cap has been said this run.
    private var saidStartOver = false
    /// The last problem logged, so the same one is not logged again for every change.
    private var lastProblem: String?
    /// Where the folder's events name its files: its real path (FSEvents names `/private/var` for `/var`).
    private var watchedPaths: [String] = []

    init(folder: ConfigFolder, gitDir: URL? = nil, quiet: Duration = .seconds(3)) {
        self.folder = folder
        let gitDir = gitDir ?? folder.url.deletingLastPathComponent().appendingPathComponent("History", isDirectory: true)
        self.gitDir = gitDir
        self.quiet = quiet
        baselines = HistoryBaselines(url: gitDir.deletingLastPathComponent().appendingPathComponent(HistoryBaselines.fileName))
    }

    /// Whether History runs: its store is open (not in a Release build, nor where it couldn't open).
    var isRunning: Bool { store != nil }

    // MARK: The places kept

    /// `mods`, `layouts`, `themes`, `backgrounds`, `fonts`, `keys.json` and `layout.json`.
    nonisolated static var roots: Set<String> {
        Set([PartFiles.modsName, PartFiles.layoutsName, PartFiles.themesName, PartFiles.backgroundsName, PartFiles.fontsName]
            + ConfigFolder.File.allCases.map(\.rawValue))
    }

    /// What History leaves alone under the roots: any file or folder whose name starts with a dot (`.env`, `.npmrc`,
    /// Coral's own `.log`, `.state`, `.own.json` and half-written `.<name>.tmp` among them, so no secret of that kind
    /// enters git), what Coral writes beside a mod for itself (`view.error`), a mod's `node_modules/`, an older copy
    /// set aside inside a mod (`*.previous`), beside the layouts `*.error` and `*.previous`, and a theme's `*.error`.
    /// `path` is folded (NFC, lowercased), as `GitStore.Paths` asks.
    nonisolated static func except(_ path: String) -> Bool {
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let top = names.first, let name = names.last, names.count > 1 else { return false }
        if names.dropFirst().contains(where: { $0.hasPrefix(".") }) { return true }
        switch top {
        case PartFiles.modsName:
            // Inside one mod's folder: `mods/<id>/…`.
            guard names.count > 2 else { return false }
            return name == PartFiles.errorName.lowercased() || names.dropFirst(2).contains("node_modules") || name.hasSuffix(".previous")
        case PartFiles.layoutsName:
            return name.hasSuffix(".error") || name.hasSuffix(".previous")
        case PartFiles.themesName:
            return name.hasSuffix(".error")
        default:
            return false
        }
    }

    /// Whether a path in the folder, relative to it, is one History may keep: under a root and not left alone.
    nonisolated static func keeps(_ relative: String) -> Bool {
        let folded = relative.precomposedStringWithCanonicalMapping.lowercased()
        guard let top = folded.split(separator: "/").first.map(String.init), roots.contains(top) else { return false }
        return !except(folded)
    }

    private nonisolated static var storePaths: GitStore.Paths {
        GitStore.Paths(roots: roots, except: { except($0) })
    }

    // MARK: Starting

    /// Opens the store (made when missing) and keeps what changed while Coral was closed, waiting for that at most
    /// `launchWait`, so it is kept before Coral's own writes of this start; then watches the folder.
    func start() {
        guard watcher == nil else { return }
        do {
            try folder.prepare()
        } catch {
            problem("History can't open the Config folder: \(error)")
            return
        }
        let plain = folder.url.standardizedFileURL.path
        watchedPaths = Array(Set([RealPath.of(plain) ?? plain, plain]))
        // What an older version was read from last run (V1.2) goes: nothing there outlives one draw.
        let scratch = ModVersion.scratch(beside: folder)
        Task.detached { try? FileManager.default.removeItem(at: scratch) }
        let (gitDir, workTree, cap) = (gitDir, folder.url, sizeCap)
        let done = DispatchSemaphore(value: 0)
        // Off the main actor and the main thread, so the wait below can't hold up the work it waits for.
        let launch = Task.detached { () -> Launch in
            defer { done.signal() }
            return await Self.launch(gitDir: gitDir, workTree: workTree, cap: cap)
        }
        let wait = Double(launchWait.components.seconds) + Double(launchWait.components.attoseconds) / 1e18
        launchedInTime = done.wait(timeout: .now() + wait) == .success
        watcher = FolderWatcher(folder.url) { [weak self] paths in self?.saw(paths) }
        enqueue { [weak self] in
            let opened = await launch.value
            self?.opened(opened)
        }
    }

    private struct Launch: Sendable {
        var store: GitStore?
        var problem: String?
        var startedOver = false
    }

    /// The store, and the launch commit: "Your Coral as it was" the first time, else "Changed while Coral was closed"
    /// when the files differ. Neither has a toast: it would point at nothing.
    private nonisolated static func launch(gitDir: URL, workTree: URL, cap: Int) async -> Launch {
        do {
            let store = try await GitStore(gitDir: gitDir, workTree: workTree, paths: storePaths)
            var startedOver = false
            if await store.size() > cap {
                try await store.startOver(message: "History started over", trailers: ["Who": Who.coral.rawValue, "Action": Action.change.rawValue])
                startedOver = true
            } else if await store.head == nil {
                try await store.commit(message: "Your Coral as it was", trailers: ["Who": Who.coral.rawValue, "Action": Action.change.rawValue])
            } else {
                try await store.commit(message: "Changed while Coral was closed",
                                       trailers: ["Who": Who.outside.rawValue, "Action": Action.change.rawValue])
            }
            return Launch(store: store, startedOver: startedOver)
        } catch {
            return Launch(problem: "History can't open: \(error)")
        }
    }

    private func opened(_ launch: Launch) {
        if let problem = launch.problem { self.problem(problem) }
        store = launch.store
        if launch.startedOver {
            saidStartedOver()
            baselines.clearAll()
        }
        baselines.running = launch.store != nil
        // A kept version History no longer holds (a start over, a folder from another Mac) is followed no more.
        guard let store = launch.store else { return }
        let marked = baselines.all
        enqueue { [weak self] in
            for (mod, commit) in marked {
                if await !store.knows(commit) { self?.baselines.clear(mod) }
            }
        }
        told()
    }

    func stop() {
        watcher = nil
        timer?.cancel()
        timer = nil
    }

    /// For tests: returns once nothing waits, neither the quiet time nor a commit.
    func settle() async {
        while true {
            if let timer { await timer.value }
            let queued = last
            await queued?.value
            if timer == nil, last == queued { return }
        }
    }

    // MARK: When a change is kept

    /// The folder's events: a path under a root that History keeps starts the quiet time again. One the events can't
    /// place (the folder itself, a path outside it) starts it too: the commit finds out whether anything changed.
    private func saw(_ paths: [String]) {
        let relevant = paths.contains { path in
            guard let relative = relative(path) else { return true }
            return relative.isEmpty || Self.keeps(relative)
        }
        guard relevant else { return }
        restartQuiet()
    }

    private func relative(_ path: String) -> String? {
        for base in watchedPaths {
            if path == base { return "" }
            if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        }
        return nil
    }

    private func restartQuiet() {
        timer?.cancel()
        let quiet = quiet
        timer = Task { [weak self] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.enqueue { [weak self] in await self?.keepChange() }
        }
    }

    /// The quiet time cut short: what changed is kept now (before any undo, redo or restore).
    func flush() async {
        if timer != nil {
            timer?.cancel()
            timer = nil
        }
        await inLine { [weak self] in await self?.keepChange() }
    }

    private func keepChange() async {
        _ = await keep(who: nil, action: .change, subject: nil)
    }

    /// Runs `work` after everything queued before it.
    @discardableResult
    private func enqueue<T: Sendable>(_ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let previous = last
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        last = Task { _ = await task.value }
        return task
    }

    @discardableResult
    private func inLine<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let task = enqueue(work)
        return await task.value
    }

    /// One commit of the folder as it is now, when it differs from the newest. `who` nil: `you` when every changed
    /// path holds exactly what Coral itself wrote there (`HistoryOwnWrites`), else `outside`. `subject` nil: worded
    /// from what changed. `of`: the commit an undo, a redo or a restore was of. `tell`: `onKept` hears of it.
    private func keep(who: Who?, action: Action, subject: String?, of: String? = nil, tell: Bool = true) async -> Outcome {
        guard let store else { return .failed("History isn't running") }
        if await store.size() > sizeCap {
            do {
                try await store.startOver(message: "History started over", trailers: ["Who": Who.coral.rawValue, "Action": Action.change.rawValue])
                redoStack = []
                // No older version is there to go back to.
                baselines.clearAll()
                saidStartedOver()
            } catch {
                problem("History couldn't start over: \(error)")
            }
        }
        let draft: GitStore.Draft
        do {
            guard let made = try await store.draft().draft else { return .nothing }
            draft = made
        } catch {
            problem("History didn't keep a change: \(error)")
            return .failed(error.description)
        }
        let changes = draft.changes
        let all = changes.added + changes.modified + changes.deleted
        let ids = await store.blobIDs(changes.added + changes.modified, inTree: draft.tree)
        // History's own writes: noted by what they hold, so a commit that comes later still says whose they were,
        // and a layout with exactly these bytes is followed without the window's own toast.
        if action != .change {
            for path in all {
                HistoryOwnWrites.wrote(folder, path, id: ids[path])
                wroteHere[path] = ids[path] ?? ""
            }
        }
        let who = who ?? (!all.isEmpty && all.allSatisfy { HistoryOwnWrites.matches(folder, $0, id: ids[$0]) } ? .you : .outside)
        let words: String
        if let subject {
            words = subject
        } else {
            words = await Self.subject(changes, draft: draft, store: store, viewName: viewName)
        }
        var trailers = ["Who": who.rawValue, "Action": action.rawValue]
        if let of { trailers["Of"] = of }
        let id: String
        do {
            id = try await store.commit(draft, message: words, trailers: trailers)
        } catch {
            problem("History didn't keep a change: \(error)")
            return .failed(error.description)
        }
        lastProblem = nil
        if action == .change || action == .restore || action == .toDefault { redoStack = [] }
        let kept = Kept(id: id, subject: words, who: who, action: action, changes: changes, mods: Self.mods(in: changes))
        await followBaselines(kept, parent: draft.parent, store: store)
        if tell { onKept?(kept) }
        told()
        return .kept(kept)
    }

    private func saidStartedOver() {
        guard !saidStartOver else { return }
        saidStartOver = true
        onStartedOver?()
    }

    private func problem(_ words: String) {
        guard words != lastProblem else { return }
        lastProblem = words
        log.error("\(words, privacy: .public)")
    }

    // MARK: Words

    /// The mods whose files a change touched, by id, in the order of their names.
    nonisolated static func mods(in changes: GitStore.Changes) -> [String] {
        var ids: Set<String> = []
        for path in changes.added + changes.modified + changes.deleted {
            let names = path.split(separator: "/", maxSplits: 2).map(String.init)
            guard names.count > 2, names[0] == PartFiles.modsName else { continue }
            ids.insert(modID(names[1]))
        }
        return ids.sorted()
    }

    private nonisolated static func modID(_ folder: String) -> String {
        folder.hasSuffix(".previous") ? String(folder.dropLast(".previous".count)) : folder
    }

    /// One thing a change touched: a mod, a layout, a theme, a background, a font, the keys or the layout in use.
    private enum Thing: Hashable {
        case mod(String), layout(String), theme(String), background(String), font(String), keys, choice
    }

    /// Each thing a change touched, with its paths: one pass over them.
    private nonisolated static func things(_ changes: GitStore.Changes) -> [Thing: [String]] {
        var things: [Thing: [String]] = [:]
        for path in changes.added + changes.modified + changes.deleted {
            let names = path.split(separator: "/", maxSplits: 2).map(String.init)
            guard let top = names.first else { continue }
            let stem = names.count > 1 ? (names[1] as NSString).deletingPathExtension : ""
            let thing: Thing? = switch top {
            case PartFiles.modsName where names.count > 2: .mod(modID(names[1]))
            case PartFiles.layoutsName where names.count > 1: .layout(stem)
            case PartFiles.themesName where names.count > 1: .theme(stem)
            case PartFiles.backgroundsName where names.count > 1: .background(stem)
            case PartFiles.fontsName where names.count > 1: .font(stem)
            case ConfigFolder.File.keys.rawValue: .keys
            case ConfigFolder.File.layout.rawValue: .choice
            default: nil
            }
            if let thing { things[thing, default: []].append(path) }
        }
        return things
    }

    /// The commit's subject, from what changed: one mod, one layout, one theme, the keys, or "<n> things changed".
    /// Every name in it is held by `plain`; one that can't be said is the kind's ("A mod changed").
    private static func subject(_ changes: GitStore.Changes, draft: GitStore.Draft, store: GitStore,
                                viewName: @MainActor (String) -> String) async -> String {
        let things = things(changes)
        guard things.count == 1, let first = things.first else {
            return things.isEmpty ? "Changed" : "\(things.count) things changed"
        }
        let (thing, paths) = (first.key, first.value)
        switch thing {
        case .mod(let id):
            let added = Set(changes.added), deleted = Set(changes.deleted)
            let own = "\(PartFiles.modsName)/\(id)/"
            let mine = paths.filter { $0.hasPrefix(own) }
            let aside = paths.filter { !$0.hasPrefix(own) }
            let manifest = own + PartFiles.manifestName
            var data = await store.data(manifest, inTree: draft.tree)
            if data == nil, let parent = draft.parent { data = await store.data(manifest, at: parent) }
            let name = modName(data, id: id) ?? "A mod"
            let gone = !mine.isEmpty && mine.allSatisfy(deleted.contains)
            let setAside = mine.isEmpty && !aside.isEmpty && aside.allSatisfy(added.contains)
            if gone || setAside { return "\(name) removed" }
            if !mine.isEmpty, aside.isEmpty, mine.allSatisfy(added.contains) { return "\(name) added" }
            return "\(name) changed"
        case .layout(let name):
            let file = "\(PartFiles.layoutsName)/\(name).json"
            let now = await store.data(file, inTree: draft.tree)
            var was: Data?
            if let parent = draft.parent { was = await store.data(file, at: parent) }
            let after = now.flatMap { try? CoralLayout.load($0) }
            let before = was.flatMap { try? CoralLayout.load($0) }
            if let before, let after { return LayoutChange.words(from: before, to: after, name: viewName) }
            let called = plain(after?.title ?? before?.title) ?? plain(name)
            let kind = called.map { "Layout \($0)" } ?? "A layout"
            if now != nil, was == nil { return "\(kind) added" }
            if now == nil, was != nil { return "\(kind) removed" }
            return "\(kind) changed"
        case .theme(let name): return plain(name).map { "Theme \($0) changed" } ?? "A theme changed"
        case .background(let name): return plain(name).map { "Background \($0) changed" } ?? "A background changed"
        case .font(let name): return plain(name).map { "Font \($0) changed" } ?? "A font changed"
        case .keys: return "Keys changed"
        case .choice: return "Layout in use changed"
        }
    }

    /// A mod's name from its `mod.json`, else its id, held by `plain`; nil when neither can be said. Read loosely: a
    /// manifest a newer Coral would refuse still has a name to say.
    nonisolated static func modName(_ manifest: Data?, id: String) -> String? {
        let object = manifest.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return plain(object?["name"] as? String) ?? plain(id)
    }

    /// The bidi controls: a name with one could read backwards in a toast.
    private nonisolated static let bidi = Set<UInt32>([0x061C, 0x200E, 0x200F]).union(0x202A...0x202E).union(0x2066...0x2069)

    /// Words from a file held for a subject or a toast: no control or bidi characters, one line, 60 characters, none
    /// of the words of Coral's asks. Nil when nothing is left to say.
    nonisolated static func plain(_ text: String?) -> String? { plain(text, limit: 60) }

    /// A file's name as a person reads it (V1.2): its last name, held by `plain` to 40 characters; "a file" when it
    /// can't be said.
    nonisolated static func plainName(_ path: String) -> String {
        plain((path as NSString).lastPathComponent, limit: 40) ?? "a file"
    }

    nonisolated static func plain(_ text: String?, limit: Int) -> String? {
        let scalars = (text ?? "").unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) || bidi.contains(scalar.value)
                ? " " : Character(scalar)
        }
        let line = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let held = String(line.prefix(limit)).trimmingCharacters(in: .whitespaces)
        guard !held.isEmpty, PartCheck.trustWord(in: held) == nil else { return nil }
        return held
    }

    // MARK: Undo, Redo, Restore, Back to default

    /// Takes back the commit `id`, file by file: each file it changed goes back to what it was before it, as one new
    /// commit (`Action: undo`, `Of: id`). Later changes to other files stay. Refused, with nothing changed, when one of
    /// its files changed again since. What changed and isn't kept yet is kept first. The words for the toast
    /// ("Undid: …"), or why not.
    func undo(_ id: String) async -> Result<String, Refusal> {
        await putBack { [weak self] store in
            guard let self else { return .failure(Refusal(words: "History isn't running.")) }
            let subject = try await store.log(limit: 1000).first { $0.id == id }?.subject ?? "a change"
            self.noteWritten(try await store.putBack(id, undoing: true))
            switch await self.keep(who: .you, action: .undo, subject: "Undid: \(subject)", of: id) {
            case .kept:
                self.redoStack.append(Redo(id: id, subject: subject))
                return .success("Undid: \(subject)")
            case .nothing:
                return .failure(Refusal(words: "Nothing to undo: it is as it was before."))
            case .failed(let why):
                return .failure(Refusal(words: "Undone, but History couldn't keep it: \(why)."))
            }
        }
    }

    /// The History panel's and the toast's Undo for a row: a run of saves (`Row.steps`) is taken back whole, the
    /// mod's files put back as they were before its first save, as one commit (`Action: undo`, `Of:` the run's last
    /// save). Refused, with nothing changed, when the mod changed again after the run. One save: `undo`.
    func undo(_ row: Row) async -> Result<String, Refusal> {
        guard row.saves > 1 else { return await undo(row.id) }
        // The panel may hold only part of a run (its last page ends inside it): the run is read again from History.
        let row = await run(endingAt: row.id) ?? row
        guard let mod = row.mod, let before = row.parent else { return await undo(row.id) }
        return await putBack { [weak self] store in
            guard let self else { return .failure(Refusal(words: "History isn't running.")) }
            guard try await Self.modIsAsAt(mod, row.id, store: store) else {
                let name = Self.modName(await store.data("\(PartFiles.modsName)/\(mod)/\(PartFiles.manifestName)", at: row.id), id: mod) ?? "The mod"
                return .failure(Refusal(words: "\(name) changed again since. Open History to restore a version."))
            }
            try await store.restore(before, under: Self.modFolders(mod))
            switch await self.keep(who: .you, action: .undo, subject: "Undid: \(row.subject)", of: row.id) {
            case .kept:
                self.redoStack.append(Redo(id: row.id, subject: row.subject, run: (mod, before)))
                return .success("Undid: \(row.subject)")
            case .nothing:
                return .failure(Refusal(words: "Nothing to undo: it is as it was before."))
            case .failed(let why):
                return .failure(Refusal(words: "Undone, but History couldn't keep it: \(why)."))
            }
        }
    }

    /// The toast's Undo for the save `id`: the run it ends, else that one save.
    func undoRun(endingAt id: String) async -> Result<String, Refusal> {
        if let run = await run(endingAt: id), run.saves > 1 { return await undo(run) }
        return await undo(id)
    }

    /// The run of saves the commit `id` ends (`runs`), read back from it a page at a time until a save doesn't join:
    /// only the run's own commits, however far back it starts. Nil when History isn't running or doesn't know `id`.
    func run(endingAt id: String) async -> Row? {
        guard let store else { return nil }
        var commits: [Row] = []
        while commits.count < Self.runReadLimit {
            let page: [GitStore.Entry]?
            if let last = commits.last {
                page = try? await store.log(limit: 20, after: last.id)
            } else {
                page = try? await store.log(limit: 20, from: id)
            }
            guard let page, !page.isEmpty else { break }
            commits += await Self.rows(page, store: store, known: [:])
            let folded = Self.runs(commits)
            // The run ended inside what was read.
            if folded.count > 1 { return folded[0] }
            if commits.last?.parent == nil { break }
        }
        return Self.runs(commits).first
    }

    /// Whether the mod's files now (the newest commit; what changed is kept first) are those at `commit`.
    private nonisolated static func modIsAsAt(_ mod: String, _ commit: String, store: GitStore) async throws -> Bool {
        guard let tip = try await store.log(limit: 1).first?.id else { return false }
        if tip == commit { return true }
        return try await modTrees(mod, at: tip, store: store) == modTrees(mod, at: commit, store: store)
    }

    /// Whether Redo has something to put back.
    var canRedo: Bool { !redoStack.isEmpty }

    /// Puts back the newest commit an undo took back, file by file (`Action: redo`, `Of:` it). A change since clears
    /// it; a file of it changed since refuses it.
    func redo() async -> Result<String, Refusal> {
        await putBack { [weak self] store in
            guard let self, let top = self.redoStack.last else { return .failure(Refusal(words: "Nothing to redo.")) }
            if let run = top.run {
                // The mod must still be as the undo left it.
                guard try await Self.modIsAsAt(run.mod, run.before, store: store) else {
                    return .failure(Refusal(words: "Nothing to redo: it changed again since."))
                }
                try await store.restore(top.id, under: Self.modFolders(run.mod))
            } else {
                self.noteWritten(try await store.putBack(top.id, undoing: false))
            }
            switch await self.keep(who: .you, action: .redo, subject: "Redid: \(top.subject)", of: top.id) {
            case .kept:
                self.redoStack.removeLast()
                return .success("Redid: \(top.subject)")
            case .nothing:
                return .failure(Refusal(words: "Nothing to redo: it is as it was after."))
            case .failed(let why):
                return .failure(Refusal(words: "Redone, but History couldn't keep it: \(why)."))
            }
        }
    }

    /// The folder as it was at commit `id`, as a new commit (`Action: restore`, `Of: id`). Nothing is lost: the
    /// version before it is a commit too.
    func restore(_ id: String) async -> Result<String, Refusal> {
        await putBack { [weak self] store in
            guard let self else { return .failure(Refusal(words: "History isn't running.")) }
            let subject = try await store.log(limit: 1000).first { $0.id == id }?.subject
            try await store.restore(id)
            let words = subject.map { "Back to: \($0)" } ?? "Back to an older version"
            switch await self.keep(who: .you, action: .restore, subject: words, of: id) {
            case .kept: return .success(words)
            case .nothing: return .failure(Refusal(words: "Nothing to put back: it is as it was then."))
            case .failed(let why): return .failure(Refusal(words: "Put back, but History couldn't keep it: \(why)."))
            }
        }
    }

    /// Back to Coral's default: Coral's own layout in use and every mod of the person's turned off the way the app
    /// turns one off (its folder set aside as `mods/<id>.previous`), as one commit (`Action: default`, who `coral`).
    /// The files stay, on disk and in History; Undo puts it all back.
    func backToDefault() async -> Result<String, Refusal> {
        await putBack { [weak self] _ in
            guard let self else { return .failure(Refusal(words: "History isn't running.")) }
            self.chooseCoralsOwn()
            for id in PartFiles.ids(in: self.folder) where !PartFiles.coralsIDs.contains(id) && !PartFiles.reservedIDs.contains(id) {
                _ = PartFiles.setModAside(id, in: self.folder)
            }
            let words = "Back to Coral's default"
            switch await self.keep(who: .coral, action: .toDefault, subject: words) {
            case .kept: return .success(words)
            case .nothing: return .failure(Refusal(words: "Coral is on its default already."))
            case .failed(let why): return .failure(Refusal(words: "Changed, but History couldn't keep it: \(why)."))
            }
        }
    }

    /// History keeps only the folder as it is now, as its first commit; every older version goes (V1.2's panel).
    func startOver() async -> Result<String, Refusal> {
        await putBack { [weak self] store in
            let words = "History started over"
            try await store.startOver(message: words, trailers: ["Who": Who.coral.rawValue, "Action": Action.change.rawValue])
            self?.redoStack = []
            // No older version is there to go back to.
            self?.baselines.clearAll()
            self?.told()
            return .success(words)
        }
    }

    /// What `GitStore.putBack` wrote, noted by content before any commit, so a commit that fails or comes later never
    /// calls it a change from outside.
    private func noteWritten(_ written: GitStore.Written) {
        for (path, data) in written {
            let id = data.map(GitStore.blobID)
            HistoryOwnWrites.wrote(folder, path, id: id)
            wroteHere[path] = id ?? ""
        }
    }

    /// One way back at a time: refused while another runs. What changed is kept first and the work runs in line
    /// with the commits.
    private func putBack(_ work: @escaping @MainActor (GitStore) async throws -> Result<String, Refusal>) async -> Result<String, Refusal> {
        guard !restoring else { return .failure(Refusal(words: "Another change is being put back.")) }
        guard let store else { return .failure(Refusal(words: "History isn't running.")) }
        restoring = true
        defer { restoring = false }
        timer?.cancel()
        timer = nil
        return await inLine { [weak self] in
            await self?.keepChange()
            do {
                return try await work(store)
            } catch {
                let problem = error as? GitStore.Problem
                if let path = problem?.changedAgain {
                    let name = Self.plain((path as NSString).lastPathComponent) ?? "A file"
                    return .failure(Refusal(words: "\(name) changed again since. Open History to restore a version."))
                }
                if let path = problem?.inTheWay {
                    return .failure(Refusal(words: "\(Self.plainName(path)) is in the way and History never held it: nothing was put back."))
                }
                self?.problem("Nothing was put back: \(problem?.description ?? "History couldn't read it")")
                // A reason may name a path from the folder: said only as plain words, held short.
                let reason = problem.flatMap { Self.plain($0.description, limit: 120) } ?? "History couldn't read it"
                return .failure(Refusal(words: "Nothing was put back: \(reason)."))
            }
        }
    }

    /// Whether the layout file called `name` holds exactly what History last wrote there (an undo, a redo, a
    /// restore), or is gone where History took it away: the window follows it without a toast of its own. Any other
    /// bytes, an agent's save a moment later among them, get the window's usual toast.
    func wrote(layout name: String) -> Bool {
        let path = "\(PartFiles.layoutsName)/\(name).json"
        guard let id = wroteHere[path] else { return false }
        let data = (try? PartFiles.layout(name, in: folder)) ?? nil
        return (data.map(GitStore.blobID) ?? "") == id
    }

    /// The same for `layout.json`, the layout in use.
    func wroteChoice() -> Bool {
        guard let id = wroteHere[ConfigFolder.File.layout.rawValue] else { return false }
        let data = (try? folder.read(.layout)) ?? nil
        return (data.map(GitStore.blobID) ?? "") == id
    }

    // MARK: Following History (V1.2)

    /// Who else hears of every commit, besides `onKept` (the window's toast): the History panel, which reloads.
    private var followers: [UUID: @MainActor () -> Void] = [:]

    /// `body` runs after every commit History keeps, and after a start over, until `unfollow`.
    @discardableResult
    func follow(_ body: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        followers[id] = body
        return id
    }

    func unfollow(_ id: UUID) { followers[id] = nil }

    private func told() {
        for follower in followers.values { follower() }
    }

    // MARK: The list (V1.2, Figma H2)

    /// What a commit changed, by kind: its letter and words in the History panel.
    enum Kind: String, Sendable, CaseIterable {
        /// A layout, or the layout in use.
        case layout
        case mod, theme, background, font, keys
        /// Coral's own (who `coral`): the first commit, Back to default, a start over.
        case coral
        /// More than one kind.
        case several
    }

    /// One commit as the panel lists it.
    struct Row: Equatable, Sendable, Identifiable {
        let id: String
        let subject: String
        let who: Who
        let action: Action
        /// The commit an undo, a redo or a restore was of.
        let of: String?
        let date: Date
        let changes: GitStore.Changes
        let kind: Kind
        /// The commit before it; nil for the first, "Your Coral as it was", which can't be undone.
        let parent: String?
        /// The mod, when it is all the commit changed: its Before and After are drawn.
        let mod: String?
        /// A run of saves shown as one row (`runs`): every commit of it, newest first. Empty for a single commit.
        var steps: [String] = []
        /// When a run's first save was made.
        var started: Date? = nil

        /// How many saves the row stands for.
        var saves: Int { max(steps.count, 1) }

        var isFirst: Bool { parent == nil }
        var files: Int { changes.added.count + changes.modified.count + changes.deleted.count }
    }

    /// The kind of a change from its paths, the way its subject is worded (`things`); `coral` when Coral made it.
    nonisolated static func kind(of changes: GitStore.Changes, who: Who?) -> Kind {
        if who == .coral { return .coral }
        let kinds = Set(things(changes).keys.map { thing -> Kind in
            switch thing {
            case .mod: .mod
            case .layout, .choice: .layout
            case .theme: .theme
            case .background: .background
            case .font: .font
            case .keys: .keys
            }
        })
        return kinds.count == 1 ? kinds.first! : .several
    }

    /// The one mod a change touched, when nothing else changed.
    nonisolated static func onlyMod(_ changes: GitStore.Changes) -> String? {
        let things = things(changes)
        guard things.count == 1, case .mod(let id)? = things.keys.first else { return nil }
        return id
    }

    /// How far apart two saves of a run may be: an agent checks and looks between its saves.
    nonisolated static let runGap: TimeInterval = 120
    /// The most commits read back to find where a run starts.
    nonisolated static let runReadLimit = 2_000

    /// The rows as the panel lists them: a run of saves from outside Coral to the same one mod, each within `gap` of
    /// the one before, is one row. Its id is the run's last save, its parent what came before its first, its changes
    /// what the run changed in all. An undo, a restore, the person's own changes and the first commit stand alone.
    nonisolated static func runs(_ rows: [Row], gap: TimeInterval = runGap) -> [Row] {
        var out: [Row] = []
        for row in rows {
            if let newer = out.last, joins(newer, row, gap: gap) {
                out[out.count - 1] = joined(newer, row)
            } else {
                out.append(row)
            }
        }
        return out
    }

    private nonisolated static func joins(_ newer: Row, _ older: Row, gap: TimeInterval) -> Bool {
        guard newer.action == .change, older.action == .change, newer.who == .outside, older.who == .outside,
              let mod = newer.mod, older.mod == mod, !older.isFirst, newer.parent == older.id else { return false }
        let since = (newer.started ?? newer.date).timeIntervalSince(older.date)
        // A mod made and taken away again stays two rows: one row of no change would read wrong and undo nothing.
        let net = net(older: older.changes, newer: newer.changes)
        return since >= 0 && since <= gap && !(net.added.isEmpty && net.modified.isEmpty && net.deleted.isEmpty)
    }

    private nonisolated static func joined(_ newer: Row, _ older: Row) -> Row {
        // "Kanban added" when the run made the mod, else the last save's words.
        let subject = older.subject.hasSuffix(" added") && newer.subject.hasSuffix(" changed")
            ? String(newer.subject.dropLast(" changed".count)) + " added" : newer.subject
        var row = Row(id: newer.id, subject: subject, who: newer.who, action: newer.action, of: nil, date: newer.date,
                      changes: net(older: older.changes, newer: newer.changes), kind: newer.kind, parent: older.parent, mod: newer.mod)
        row.steps = (newer.steps.isEmpty ? [newer.id] : newer.steps) + [older.id]
        row.started = older.started ?? older.date
        return row
    }

    /// What two commits in a row changed together: a file added then changed is added, added then taken away is no
    /// change, taken away then added again is changed.
    nonisolated static func net(older: GitStore.Changes, newer: GitStore.Changes) -> GitStore.Changes {
        enum State { case added, modified, deleted }
        var state: [String: State] = [:]
        for path in older.added { state[path] = .added }
        for path in older.modified { state[path] = .modified }
        for path in older.deleted { state[path] = .deleted }
        for path in newer.added { state[path] = state[path] == .deleted ? .modified : .added }
        for path in newer.modified { if state[path] != .added { state[path] = .modified } }
        for path in newer.deleted { state[path] = state[path] == .added ? nil : .deleted }
        var out = GitStore.Changes()
        for (path, change) in state.sorted(by: { $0.key < $1.key }) {
            switch change {
            case .added: out.added.append(path)
            case .modified: out.modified.append(path)
            case .deleted: out.deleted.append(path)
            }
        }
        return out
    }

    /// The newest `limit` commits (`after`: the ones before that commit), each with who, what, when and what it
    /// changed, read on the store's actor. Nil when History isn't running.
    /// `known`: rows already read, by id: a commit never changes, so what it changed isn't read again.
    func rows(limit: Int = 100, after: String? = nil, known: [String: Row] = [:]) async -> [Row]? {
        guard let store else { return nil }
        guard let entries = try? await store.log(limit: limit, after: after) else { return [] }
        return await Self.rows(entries, store: store, known: known)
    }

    /// The commits newer than `tip`, newest first: what the panel adds above its list after a commit. Nil when `tip`
    /// isn't among the newest `limit` (a start over): the list is read again whole.
    func rows(newerThan tip: String, limit: Int = 100) async -> [Row]? {
        guard let store, let entries = try? await store.log(limit: limit) else { return nil }
        guard let at = entries.firstIndex(where: { $0.id == tip }) else { return nil }
        return await Self.rows(Array(entries[..<at]), store: store, known: [:])
    }

    private nonisolated static func rows(_ entries: [GitStore.Entry], store: GitStore, known: [String: Row]) async -> [Row] {
        var rows: [Row] = []
        for entry in entries {
            if let row = known[entry.id] {
                rows.append(row)
                continue
            }
            let changes = (try? await store.changes(of: entry.id)) ?? GitStore.Changes()
            let who = entry.trailers["Who"].flatMap(Who.init(rawValue:)) ?? .outside
            rows.append(Row(id: entry.id, subject: entry.subject, who: who,
                            action: entry.trailers["Action"].flatMap(Action.init(rawValue:)) ?? .change,
                            of: entry.trailers["Of"], date: entry.time, changes: changes, kind: kind(of: changes, who: who),
                            parent: entry.parent, mod: onlyMod(changes)))
        }
        return rows
    }

    // MARK: A mod as the person kept it (V1.2, Figma X2)

    /// The version a mod was last kept at, while a change from outside is on it; nil when there is none.
    func baseline(of mod: String) -> String? { baselines.all[mod] }

    /// Keep: the person keeps what changed. The mark goes; nothing is committed.
    func keep(_ mod: String) { baselines.clear(mod) }

    /// The bar's Undo: every file of the mod (`mods/<id>/`, and `mods/<id>.previous/` where it was set aside) put
    /// back as it was at `commit`, as one commit (`Action: restore`, `Of:` it, who `you`). Refused, with nothing
    /// changed, as a restore is. The mark goes with it.
    func putBackMod(_ id: String, to commit: String) async -> Result<String, Refusal> {
        guard PartFiles.isID(id) else { return .failure(Refusal(words: "Nothing was put back: that is no mod.")) }
        let result = await putBack { [weak self] store in
            guard let self else { return .failure(Refusal(words: "History isn't running.")) }
            let name = Self.modName(await store.data("\(PartFiles.modsName)/\(id)/\(PartFiles.manifestName)", at: commit), id: id) ?? "A mod"
            try await store.restore(commit, under: Self.modFolders(id))
            let words = "\(name) put back as you kept it"
            switch await self.keep(who: .you, action: .restore, subject: words, of: commit) {
            case .kept: return .success(words)
            case .nothing: return .failure(Refusal(words: "Nothing to put back: it is as you kept it."))
            case .failed(let why): return .failure(Refusal(words: "Put back, but History couldn't keep it: \(why)."))
            }
        }
        if case .success = result { baselines.clear(id) }
        return result
    }

    /// The most `changesSinceBaseline` counts.
    nonisolated static let countCap = 100

    /// How many kept commits touched the mod since the version it was kept at: the bar's "Undo N changes". Counted
    /// to 100 at most, over the newest 1,000 commits.
    func changesSinceBaseline(of mod: String) async -> Int {
        guard let store, let base = baseline(of: mod), let entries = try? await store.log(limit: 1000) else { return 0 }
        var count = 0
        for entry in entries where count < Self.countCap {
            if entry.id == base { break }
            if let changes = try? await store.changes(of: entry.id), Self.mods(in: changes).contains(mod) { count += 1 }
        }
        return count
    }

    /// A mod's two folders: its own and where it is set aside.
    nonisolated static func modFolders(_ id: String) -> [String] {
        ["\(PartFiles.modsName)/\(id)", "\(PartFiles.modsName)/\(id).previous"]
    }

    /// A mod's two folders at a commit, by their tree ids (nil where there is none). Equal ids are equal files,
    /// every one of them; read from the trees alone.
    private nonisolated static func modTrees(_ id: String, at commit: String, store: GitStore) async throws -> [String?] {
        var ids: [String?] = []
        for folder in modFolders(id) { ids.append(try await store.folderID(folder, at: commit)) }
        return ids
    }

    /// The marks after a commit. A mod with none gets one at the commit before the first change from outside to it,
    /// when it is a mod's id, its folder is there at the commit, and fewer than `HistoryBaselines.cap` are kept. A
    /// mark goes only when the mod's files are again as they were kept (an Undo, a Restore, an agent's own undo):
    /// a mod that vanishes keeps it, so a delete and a re-add still show the kept version and Undo puts it back.
    /// Anything that can't be read leaves a mark as it is.
    private func followBaselines(_ kept: Kept, parent: String?, store: GitStore) async {
        for mod in kept.mods where PartFiles.isID(mod) {
            if let base = baseline(of: mod) {
                guard let now = try? await Self.modTrees(mod, at: kept.id, store: store),
                      let then = try? await Self.modTrees(mod, at: base, store: store) else { continue }
                if now == then { baselines.clear(mod) }
                continue
            }
            guard kept.who != .you, kept.action == .change, let parent,
                  // Its folder is there at the commit (`try?` flattens: nil when there is none or it can't be read).
                  (try? await store.folderID(Self.modFolders(mod)[0], at: kept.id)) != nil else { continue }
            baselines.set(mod, parent)
        }
    }
}

/// V1.2 (Figma X2): the version of each mod the person last kept, by the mod's id, while a change from outside is on
/// it. Kept in a small file beside History (never in the Config folder, never in git), 0600, read without following a
/// link; an entry that isn't a mod's id and a version's id is left out. Observed: a mod's pane shows its bar.
@MainActor
@Observable
final class HistoryBaselines {
    nonisolated static let fileName = "history-kept.json"
    private nonisolated static let limit = 64 * 1024
    /// The most marks kept: past it no new one is added, and the ones kept stay.
    nonisolated static let cap = 64

    private(set) var all: [String: String] = [:]
    /// History runs (its store is open): read with the marks, so a pane drawn before it opened follows it.
    var running = false
    @ObservationIgnored let url: URL

    init(url: URL) {
        self.url = url
        all = Self.read(url)
    }

    func set(_ mod: String, _ commit: String) {
        guard all[mod] != commit, all[mod] != nil || all.count < Self.cap, Self.valid(mod, commit) else { return }
        all[mod] = commit
        save()
    }

    func clear(_ mod: String) {
        guard all[mod] != nil else { return }
        all[mod] = nil
        save()
    }

    func clearAll() {
        guard !all.isEmpty else { return }
        all = [:]
        save()
    }

    private nonisolated static func valid(_ mod: String, _ commit: String) -> Bool {
        PartFiles.isID(mod) && commit.utf8.count == 40 && commit.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// What the file holds that is a mark: each `"<mod id>": "<commit id>"` pair read on its own, so a file cut short,
    /// past the size or with bad entries beside good ones keeps every good one (the first `cap`, by id).
    nonisolated static func read(_ url: URL) -> [String: String] {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { return [:] }
        var data = Data(count: min(Int(info.st_size), limit))
        let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count > 0 else { return [:] }
        let text = String(decoding: data.prefix(count), as: UTF8.self)
        guard let pattern = try? NSRegularExpression(pattern: #""([a-z0-9][a-z0-9-]{0,39})"\s*:\s*"([0-9a-f]{40})""#) else { return [:] }
        var found: [String: String] = [:]
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let mod = Range(match.range(at: 1), in: text).map({ String(text[$0]) }),
                  let commit = Range(match.range(at: 2), in: text).map({ String(text[$0]) }), valid(mod, commit) else { continue }
            found[mod] = commit
        }
        return Dictionary(uniqueKeysWithValues: found.sorted { $0.key < $1.key }.prefix(cap).map { ($0.key, $0.value) })
    }

    /// A new file renamed over the old one: 0600, never written through a link. Gone when there is no mark.
    private func save() {
        let path = url.path
        guard !all.isEmpty else {
            unlink(path)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(Self.fileName).\(UUID().uuidString).tmp").path
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
        let closed = close(fd) == 0
        if !(written && closed && rename(temp, path) == 0) { unlink(temp) }
    }
}

/// What Coral itself wrote into the Config folder (a window's move, a menu's write, the settings' files, History's
/// own undo), noted after each write that worked by the path and what it now holds (a git blob id, none where a file
/// was taken away), so History can say the person made a change (`Who: you`): only a path that holds exactly what
/// was noted counts. Notes are matched, never taken, and go after 30 seconds. Any thread: files are written from
/// wherever their writer runs.
enum HistoryOwnWrites {
    private struct Note {
        let id: String?
        let at: Date
    }

    static let lifetime: TimeInterval = 30
    private static let lock = NSLock()
    nonisolated(unsafe) private static var notes: [String: [String: Note]] = [:]
    nonisolated(unsafe) static var now: @Sendable () -> Date = { Date() }

    private static func key(_ folder: ConfigFolder) -> String { folder.url.standardizedFileURL.path }
    private static func fold(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    /// `relative` now holds `data` (nil: it was taken away).
    static func wrote(_ folder: ConfigFolder, _ relative: String, data: Data?) {
        wrote(folder, relative, id: data.map(GitStore.blobID))
    }

    static func wrote(_ folder: ConfigFolder, _ relative: String, id: String?) {
        lock.lock()
        defer { lock.unlock() }
        let time = now()
        var mine = (notes[key(folder)] ?? [:]).filter { time.timeIntervalSince($0.value.at) < lifetime }
        mine[fold(relative)] = Note(id: id, at: time)
        notes[key(folder)] = mine
    }

    /// Whether `path` holds what Coral noted it wrote there (`id` nil: it is gone), within the last 30 seconds.
    static func matches(_ folder: ConfigFolder, _ path: String, id: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let note = notes[key(folder)]?[fold(path)], now().timeIntervalSince(note.at) < lifetime else { return false }
        return note.id == id
    }

    /// The plain files under a folder of the Config folder, by their paths relative to it, read without following a
    /// link: what a move of the folder (setting a mod aside) is noted by. Files past 2 MB, which History doesn't keep,
    /// are left out.
    static func files(under relative: String, in folder: ConfigFolder) -> [String: Data] {
        let base = folder.url.appendingPathComponent(relative, isDirectory: true)
        var found: [String: Data] = [:]
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [:] }
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let data = PartFiles.plainFile(at: url, limit: GitStore.sizeLimit) else { continue }
            let inside = url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1)
            found[relative + "/" + inside] = data
            if found.count >= 2_000 { break }
        }
        return found
    }

    /// A folder moved from `from` to `to` with these files in it (`files(under:)` before the move).
    static func moved(_ folder: ConfigFolder, from: String, to: String, files: [String: Data]) {
        for (path, data) in files {
            wrote(folder, path, id: nil)
            wrote(folder, to + path.dropFirst(from.count), data: data)
        }
    }
}
