import CoralParts
import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "layouts")

/// The layouts the window can be (P4.1, L9; docs/36 §10.1, §10.6): Coral's own, and every layout file in
/// `Parts/layouts/`, the person's and other people's. One of them is in use; the rest wait in the list.
///
/// Coral's own two (`coral.json`, `tabs-on-top.json`) are written into the folder on every start, for an agent to
/// read and copy, and are never the files a change lands in: an edit to one becomes a layout of its own in the list
/// (§10.5). Every other `<name>.json` there is a layout, called by its `title` or its file's name. `layout.json`
/// names the one in use (`TerminalSettings.layoutChoice`, `bind`). A change to the window while Coral's own shows
/// makes a copy and moves to it; on any other layout it is written to that layout's file.
///
/// A file that doesn't load changes nothing: the window keeps the last version that did (Coral's own when none ever
/// did) and the reason goes to `<name>.error`, as a view's does to `view.error`.
@MainActor
@Observable
final class YoursLayout {
    static let shared = YoursLayout(folder: .app)

    /// Every layout file that loaded, by its file's name: the last version of each that did.
    private(set) var layouts: [String: CoralLayout] = [:]
    /// Why the newest file of each was refused, by its file's name.
    private(set) var problems: [String: String] = [:]
    /// The layout in use, by its file's name. Nil: Coral's own.
    private(set) var chosen: String?
    /// Which of Coral's own two shows when Coral's own does: Settings › Appearance › Tabs.
    var own: CoralLayout = .coral
    /// What Coral keeps of the list besides the files: which layouts the person kept, which came from a file. It
    /// lives in the app's own database (`bind`), never in the folder, where a copied-in file could say it.
    private(set) var record = LayoutRecord()
    /// Edits to Coral's own files that became layouts of their own, by the name each took: the newest few.
    private(set) var keptEdits: [String] = []

    @ObservationIgnored let folder: ConfigFolder
    @ObservationIgnored private var watcher: FolderWatcher?
    /// Whether this build places views at all (`PartsManager.isAvailable`). Tests say yes without a runner.
    @ObservationIgnored var available: @MainActor () -> Bool = { PartsRunnerClient.isAvailable }
    /// Where the choice is kept (`layout.json`, through the settings): told each time a window makes one.
    @ObservationIgnored var onChoose: (@MainActor (String?) -> Void)?
    /// Whether the choice as it stands was made by one of Coral's windows, not read from `layout.json`: the window
    /// that made it has said so; a choice from outside is said by every window as it follows.
    @ObservationIgnored private(set) var choseItself = true
    /// Each file as it was last read (`lstat`): a change in the folder reads again only what changed.
    @ObservationIgnored private var seen: [String: PartFiles.LayoutListing.Stamp] = [:]
    /// A hash of each file's bytes as last read: what "kept" is kept by, so another file under a kept name is not.
    @ObservationIgnored private var hashes: [String: String] = [:]
    /// A hash of the bytes of the version of each that loaded (the one that shows when a newer save was refused).
    @ObservationIgnored private var loadedHashes: [String: String] = [:]
    /// How many files in `layouts/` had names no layout can have when last read: the line past the cap is said once.
    @ObservationIgnored private var misnamedCount = 0
    /// Where the record is kept. Until `bind`, nowhere: it lasts as long as this object (tests).
    @ObservationIgnored var saveRecord: @MainActor (LayoutRecord) -> Void = { _ in }
    /// Reads `layout.json` again when it changes on disk (an agent naming the layout it just wrote).
    @ObservationIgnored private var configWatcher: FolderWatcher?
    #if DEBUG
    /// Called with a layout's name right after Coral writes its file and before it reads it back: where a save from
    /// outside can land in between (tests).
    @ObservationIgnored var afterWrite: @MainActor (String) -> Void = { _ in }
    #endif
    /// Each font file's hash as last read, by what tells one version of it from another: a file is read again only
    /// once it changes.
    @ObservationIgnored private var fontHashCache: [PartFiles.FontFile: (stamp: PartFiles.LayoutListing.Stamp, hash: String)] = [:]

    /// What an edit to one of Coral's own layouts is called after it (§10.5).
    nonisolated static let suffix = PartFiles.editedSuffix
    /// The file a change to Coral's own makes (`my-layout`, `my-layout-2`…), and what it is called in the list.
    nonisolated static let copyName = "my-layout"

    init(folder: ConfigFolder) {
        self.folder = folder
    }

    /// Whether `name` is one of Coral's own two: never a file a change is written to.
    nonisolated static func isOwn(_ name: String) -> Bool {
        CoralLayout.builtIn.contains { $0.name == name }
    }

    // MARK: Watching

    /// Writes Coral's own layouts, reads the folder's and keeps reading them as they change. Nothing in a build
    /// without Parts.
    func start() {
        guard available(), watcher == nil, let url = PartFiles.layoutsURL(in: folder) else { return }
        follow()
        watcher = FolderWatcher(url) { [weak self] paths in
            // The reasons and temp files are Coral's own writes: they change nothing a load reads.
            if !paths.isEmpty, paths.allSatisfy(PartFiles.isCoralsOwnLayoutFile) { return }
            self?.follow()
        }
    }

    /// What a change in `layouts/` comes to, and a start: Coral's own files are put right at once, an edit to one
    /// kept as a layout of its own (`PartFiles.keepLayoutsOwn`; a write that changes nothing touches no file); then
    /// every layout is read.
    func follow() {
        var kept: [String] = []
        PartFiles.keepLayoutsOwn(CoralLayout.builtIn.map { ($0.name, $0.fileText) }, in: folder) { _, name in kept.append(name) }
        readAll()
        // Only the ones that load are worth a word: the rest have their reason beside them.
        let loaded = kept.filter { layouts[$0] != nil }
        guard !loaded.isEmpty else { return }
        keptCount += loaded.count
        keptEdits = Array((keptEdits + loaded).suffix(8))
    }

    /// The newest edit to one of Coral's own files that no window has said yet, by the name it was kept under: said
    /// once, by the window in front.
    func unsaidKeptEdit() -> String? {
        guard keptCount > keptSaid else { return nil }
        keptSaid = keptCount
        return keptEdits.last
    }

    /// How many edits were ever kept, and how many of them a window has said.
    @ObservationIgnored private var keptCount = 0
    @ObservationIgnored private var keptSaid = 0

    func stop() {
        watcher = nil
    }

    /// Reads the layouts of the folder: the first `PartFiles.layoutCount` by name. The folder is listed in one pass,
    /// and only a file that changed since it was last read (another inode, size or time) is opened, so a save of one
    /// layout reads one file, on the main actor, where it is asked.
    func readAll() {
        let listing = PartFiles.layoutListing(in: folder)
        let present = listing.files.keys.filter { !Self.isOwn($0) }.sorted()
        let names = Array(present.prefix(PartFiles.layoutCount))
        var layouts = self.layouts.filter { names.contains($0.key) }
        var problems = self.problems.filter { names.contains($0.key) }
        var seen = self.seen.filter { names.contains($0.key) }
        var hashes = self.hashes.filter { names.contains($0.key) }
        var loadedHashes = self.loadedHashes.filter { names.contains($0.key) }
        for name in names {
            guard let stamp = listing.files[name], seen[name] != stamp else { continue }
            seen[name] = stamp
            do {
                guard let data = try PartFiles.layout(name, in: folder) else {
                    // Gone between the listing and the read.
                    layouts[name] = nil
                    problems[name] = nil
                    seen[name] = nil
                    hashes[name] = nil
                    loadedHashes[name] = nil
                    continue
                }
                hashes[name] = DotfileWriter.sha256(data)
                var layout = try CoralLayout.load(data)
                // What always shows needs room to be read, at the smallest the window gets (its own floor, P8.11).
                if let cramped = LayoutRoom.refusal(layout) {
                    problems[name] = cramped
                    continue
                }
                // Whatever the file calls itself, it is the layout its file's name says.
                layout.name = name
                layouts[name] = layout
                loadedHashes[name] = hashes[name]
                problems[name] = nil
            } catch let error as CoralLayout.LoadError {
                problems[name] = error.words
            } catch let error as PartProblem {
                // Not read at all (a link, too large). Its stamp is the link's own, so it is read again once it is
                // replaced.
                hashes[name] = nil
                problems[name] = error.description
            } catch {
                hashes[name] = nil
                problems[name] = "it can't be read"
            }
        }
        // A file whose name is no layout's is never read, and says so as a refused one does: `layout.json` may name
        // it, and the window would otherwise show Coral's own with no word of why (G2: `Pull-Requests.json`). As
        // many as the list holds, by name; past that one line in the log, and nothing written.
        let misnamed = listing.misnamed.sorted()
        let saidMisnamed = Array(misnamed.prefix(PartFiles.layoutCount))
        let taken = Set(listing.files.keys).union(CoralLayout.builtIn.map(\.name))
        for name in saidMisnamed { problems[name] = PartFiles.misnamedLayoutWords(name, taken: taken) }
        if misnamed.count > saidMisnamed.count, misnamed.count != misnamedCount {
            log.notice("\(misnamed.count - saidMisnamed.count) more layout files have names no layout can have; not said beside them")
        }
        misnamedCount = misnamed.count
        // The reasons beside the files: written where one changed, and one left beside a file that loads now, or
        // beside no file at all, goes.
        let kept = Set(names).union(saidMisnamed)
        var changes: [(name: String, reason: String?)] = []
        for name in Set(problems.keys).union(listing.reasons) {
            let reason = kept.contains(name) ? problems[name] : nil
            guard reason != self.problems[name] || (reason == nil) == listing.reasons.contains(name) else { continue }
            // On a volume that ignores case `Pull-Requests.error` is `pull-requests.error`: a stale reason of the
            // misnamed file is never taken away while the file renamed to a layout's name has one of its own.
            if reason == nil, !names.contains(name),
               let same = names.first(where: { $0.lowercased() == name.lowercased() }), problems[same] != nil { continue }
            if let reason {
                log.notice("layout \(name, privacy: .public) didn't load: \(reason, privacy: .private)")
            }
            changes.append((name, reason))
        }
        // What goes first, then what is written, so a removal under another case never takes a new reason away.
        for change in changes.sorted(by: { ($0.reason == nil ? 0 : 1, $0.name) < ($1.reason == nil ? 0 : 1, $1.name) }) {
            PartFiles.setLayoutError(change.reason.map { "error: layout: \($0)\n" }, name: change.name, in: folder)
        }
        self.seen = seen
        self.hashes = hashes
        self.loadedHashes = loadedHashes
        if self.layouts != layouts { self.layouts = layouts }
        if self.problems != problems { self.problems = problems }
        keepRecord(present: Set(present))
    }

    /// The record follows the folder: a name whose file left is forgotten, so another file that takes the name later
    /// is not "kept" and not "from a file" by it. (A layout Coral saves stays kept in `save`, and only when it was
    /// kept as it was right before.)
    private func keepRecord(present: Set<String>) {
        var next = record
        next.used = next.used.filter { present.contains($0.key) }
        next.added = next.added.filter(present.contains)
        next.fonts = next.fonts.filter { present.contains($0.key) }
        setRecord(next)
    }

    private func setRecord(_ next: LayoutRecord) {
        let held = next.held
        guard held != record else { return }
        record = held
        saveRecord(held)
    }

    // MARK: What the window shows

    /// The layout in use: the chosen one when it loaded, else Coral's own.
    var shown: CoralLayout {
        guard available(), let chosen, let layout = layouts[chosen] else { return own }
        return layout
    }

    /// Whether the layout `layout.json` names didn't load: refused, misnamed or not there, so Coral's own (or the last
    /// version that did) shows in its place. False before the folder is read, and in a build without views.
    var chosenDidNotLoad: Bool {
        guard available(), watcher != nil, let chosen else { return false }
        return layouts[chosen] == nil || problems[chosen] != nil
    }

    /// Remove… on a layout's card (Settings › Appearance): its file goes to the Trash. The one in use hands over to
    /// Coral's own first, so `layout.json` never names a file that is gone. Coral's own two are never removed. The
    /// record forgets it as the folder is read again (`keepRecord`).
    enum Removal: Equatable { case removed, notFound, failed }

    @discardableResult
    func remove(_ name: String, trash: ((URL) throws -> Void)? = nil) -> Removal {
        guard available(), !Self.isOwn(name), PartFiles.isID(name) else { return .notFound }
        readAll()
        guard layouts[name] != nil || problems[name] != nil else { return .notFound }
        let wasChosen = chosen == name
        if wasChosen { choose(nil) }
        let gone = trash.map { PartFiles.trashLayout(name, in: folder, trash: $0) } ?? PartFiles.trashLayout(name, in: folder)
        guard gone else {
            if wasChosen { choose(name) }
            return .failed
        }
        written[name] = nil
        writtenBytes[name] = nil
        keptEdits.removeAll { $0 == name }
        readAll()
        return .removed
    }

    /// The layout called `name` in the list; nil names Coral's own. Nil when there is none that loaded.
    func layout(named name: String?) -> CoralLayout? {
        guard let name else { return own }
        return available() ? layouts[name] : nil
    }

    /// The list (Figma Z1, Z2): Coral's own first and always there, then the layouts made here, then other people's,
    /// each by what it is called. A file that never loaded is not in it: its reason is beside it.
    var entries: [LayoutEntry] {
        guard available() else { return [.own] }
        let rest = layouts.values.map { LayoutEntry($0, added: record.added.contains($0.name)) }
            .sorted { ($0.fromOutside ? 1 : 0, $0.title.lowercased(), $0.name ?? "") < ($1.fromOutside ? 1 : 0, $1.title.lowercased(), $1.name ?? "") }
        return [.own] + rest
    }

    /// The entry of the layout in use.
    var chosenEntry: LayoutEntry {
        guard available(), let chosen, let layout = layouts[chosen] else { return .own }
        return LayoutEntry(layout, added: record.added.contains(chosen))
    }

    /// Whether the person kept this layout, as its file is now (L9, Z2, Z3): in a preview the views of one they never
    /// kept stay off, and one from someone else asks first. Kept is kept by the file's bytes: another file under the
    /// same name is another layout.
    func wasUsed(_ name: String?) -> Bool {
        guard let name else { return true }
        guard let kept = record.used[name], let now = hashes[name] else { return false }
        return kept == now
    }

    /// Whether the person ever kept a file under this name, as it is now or as it was.
    func wasEverUsed(_ name: String) -> Bool { record.used[name] != nil }

    /// The one rule for when a layout of the list asks with its card before it is used (Figma Z3), with what the
    /// card shows; nil: used at once. It asks when it isn't kept as its file is now and is from someone else (an
    /// author, a mod's, added from a file), and when it was kept once but would now load a font file that wasn't kept
    /// with it: kept is the layout and its fonts. `madeHereToo`: a way back or Settings, where a layout made here and
    /// rewritten since asks too, since nobody looked at it as it is now. Read as the list is now: a row may be older
    /// than the file.
    func asking(_ name: String, madeHereToo: Bool = false) -> (entry: LayoutEntry, layout: CoralLayout)? {
        guard let entry = entries.first(where: { $0.name == name }), let layout = layout(named: name) else { return nil }
        let unkept = !wasUsed(name) && (entry.fromOutside || (madeHereToo && wasEverUsed(name)))
        guard unkept || (wasEverUsed(name) && !fontsKept(name, layout)) else { return nil }
        return (entry, layout)
    }

    /// Whether the layout called `name` asks with its card before it is used (`asking`).
    func asksFirst(_ name: String, madeHereToo: Bool = false) -> Bool { asking(name, madeHereToo: madeHereToo) != nil }

    /// Whether every font file `layout` would load now is one kept with the layout called `name`, as it is.
    private func fontsKept(_ name: String, _ layout: CoralLayout) -> Bool {
        let kept = record.fonts[name] ?? [:]
        return fontHashes(for: layout).allSatisfy { kept[$0.key] == $0.value }
    }

    // MARK: Choosing

    /// Uses the layout called `name` (nil: Coral's own): `layout.json` says so from now on. A name with no layout
    /// that loaded is not taken. `keeping`: the person chose it, looking at it (the list, Settings, the card's Use
    /// it), so it is kept as its file is now, with its fonts. Anything else (a way back, Coral's own steps) never says
    /// yes for them. `fonts`: the font files the person said yes to, by their hashes as the card showed them. With
    /// none, the fonts kept with it stay as they were: they are read from disk only the first time a layout made here
    /// is kept, and a file changed since asks with the card (`asking`) before it is kept. False when nothing changed.
    @discardableResult
    func choose(_ name: String?, keeping: Bool = false, fonts: [String: String]? = nil) -> Bool {
        if let name, layouts[name] == nil { return false }
        if keeping, let name, let layout = layouts[name] {
            let first = record.used[name] == nil && layout.author == nil && !record.added.contains(name)
            keep(name, fonts: fonts ?? (first ? fontHashes(for: layout) : record.fonts[name]))
        }
        guard chosen != name else { return false }
        chosen = name
        choseItself = true
        onChoose?(name)
        return true
    }

    /// Keeps the layout called `name` as its file is now, with these font files (L7: only these are ever loaded).
    private func keep(_ name: String, fonts: [String: String]?) {
        guard let hash = hashes[name] else { return }
        var next = record
        next.used[name] = hash
        next.fonts[name] = fonts?.isEmpty == false ? fonts : nil
        setRecord(next)
    }

    /// The font files a layout that names a font would bring, each by a hash of its bytes as they are at this moment:
    /// the folder's own `fonts/` and those of the views it places. Read for their hashes only, never loaded, and only
    /// a file that changed since it was last read (its stamp): as the card shows (what the yes is for), as it is
    /// answered and as the person keeps the layout.
    func fontHashes(for layout: CoralLayout) -> [String: String] {
        var hashes: [String: String] = [:]
        for (file, stamp) in fontFiles(of: layout) {
            if let cached = fontHashCache[file], cached.stamp == stamp {
                hashes[file.key] = cached.hash
            } else if let data = PartFiles.font(file, in: folder) {
                let hash = LookFont.hash(data)
                remember(file, stamp: stamp, hash: hash)
                hashes[file.key] = hash
            }
        }
        return hashes
    }

    /// `fontHashes` from what was read already; nil when a file has not been read as it is now.
    func cachedFontHashes(for layout: CoralLayout) -> [String: String]? {
        var hashes: [String: String] = [:]
        for (file, stamp) in fontFiles(of: layout) {
            guard let cached = fontHashCache[file], cached.stamp == stamp else { return nil }
            hashes[file.key] = cached.hash
        }
        return hashes
    }

    /// `fontHashes`, with the files not read yet as they are now read off the main actor (up to 16 of 8 MB).
    func readFontHashes(for layout: CoralLayout) async -> [String: String] {
        let todo = fontFiles(of: layout).filter { fontHashCache[$0.key]?.stamp != $0.value }
        if !todo.isEmpty {
            let folder = folder
            let read = await Task.detached(priority: .userInitiated) {
                todo.reduce(into: [PartFiles.FontFile: String]()) { read, file in
                    if let data = PartFiles.font(file.key, in: folder) { read[file.key] = LookFont.hash(data) }
                }
            }.value
            for (file, hash) in read { if let stamp = todo[file] { remember(file, stamp: stamp, hash: hash) } }
        }
        return fontHashes(for: layout)
    }

    /// How many font files `layout` would load: by name, nothing opened.
    func fontFileCount(for layout: CoralLayout) -> Int { fontFiles(of: layout).count }

    private func fontFiles(of layout: CoralLayout) -> [PartFiles.FontFile: PartFiles.LayoutListing.Stamp] {
        let look = layout.root.look
        guard [look.font, look.uiFont].contains(where: { $0.map { !LookFont.isSystem($0) } ?? false }) else { return [:] }
        return PartFiles.fontFiles(views: Array(Set(layout.viewsWithHeader.map(\.part))), in: folder)
    }

    private func remember(_ file: PartFiles.FontFile, stamp: PartFiles.LayoutListing.Stamp, hash: String) {
        if fontHashCache.count >= 4 * PartFiles.fontCount, fontHashCache[file] == nil { fontHashCache.removeAll() }
        fontHashCache[file] = (stamp, hash)
    }

    /// The choice as `layout.json` says it, read by the settings: a window follows it and says so.
    func follow(chosen name: String?) {
        guard chosen != name else { return }
        chosen = name
        choseItself = false
    }

    /// Keeps the choice and Coral's own of the two in step with the settings, which keep them in `layout.json` and
    /// the database: read now and on every change there, written on every choice made here. The record of what the
    /// person kept goes in the same database. And `layout.json` is read again as soon as it changes on disk, not only
    /// when the app comes forward: an agent in one of Coral's own tabs names the layout it just wrote there.
    func bind(_ settings: TerminalSettings) {
        onChoose = { [weak settings] in settings?.layoutChoice = $0 }
        chosen = settings.layoutChoice
        own = CoralLayout.for(settings.tabsPlacement)
        // A Debug sample folder keeps its record to itself, for the run: the database's is the real folder's.
        if folder.mirrorsToDatabase, let database = settings.database {
            record = ((try? database.setting(Self.recordKey, as: LayoutRecord.self)) ?? nil)?.held ?? LayoutRecord()
            saveRecord = { [weak settings] in try? settings?.database?.setSetting($0, for: Self.recordKey) }
        }
        watch(settings)
        guard available(), configWatcher == nil else { return }
        // `keys.json` too: CORAL.md tells an agent it may set a shortcut there.
        let files: Set = [ConfigFolder.File.layout.rawValue, ConfigFolder.File.keys.rawValue]
        let parent = folder.url.lastPathComponent, folder = folder
        configWatcher = FolderWatcher(folder.url) { [weak settings] paths in
            let named = paths.contains { path in
                files.contains((path as NSString).lastPathComponent)
                    && ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent == parent
            }
            if named { settings?.reloadFiles() }
            // A picture of `backgrounds/` saved again, or put there after the layout that names it (L6).
            if paths.contains(where: { LayoutPictures.isBackground($0, in: folder) }) { LayoutPictures.shared.look() }
            // A theme or a font a look names, saved again or put there after the layout (L7).
            if paths.contains(where: { PartFiles.isLookFile($0, in: folder) }) { LookThemes.shared.look() }
        }
    }

    /// Where the record is kept in the app's database. Not one of the settings: nothing in Settings shows it.
    nonisolated static let recordKey = "layouts.record"

    private func watch(_ settings: TerminalSettings) {
        withObservationTracking {
            _ = settings.layoutChoice
            _ = settings.tabsPlacement
        } onChange: { [weak self, weak settings] in
            // Called before the new value lands: read it on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let settings else { return }
                    self.follow(chosen: settings.layoutChoice)
                    let own = CoralLayout.for(settings.tabsPlacement)
                    if self.own != own { self.own = own }
                    self.watch(settings)
                }
            }
        }
    }

    // MARK: Changing it

    enum Failure: Error, Equatable {
        /// Not a layout with a file (a Debug sample layout), or a build without views: there is no file to write.
        case noFile
        case refused(String)
        case notWritten
    }

    /// What a change wrote.
    struct Written: Equatable {
        /// The copy of Coral's own the change made and moved to, by its file's name; nil when it wrote the file of
        /// the layout that showed.
        var made: String?
        /// The layout that showed was kept as it showed, and was in the list as added from outside: what its Undo
        /// puts back with its bytes.
        var keptBefore = false
        var addedBefore = false
    }

    /// "Move to" (§10.2): the view in `slot` of the layout the window shows, written to that layout's file, or to a
    /// copy when Coral's own shows. The file is the only thing that changes; the window follows it as it follows any
    /// edit.
    @discardableResult
    func move(_ part: String, to slot: LayoutSlot, leading: Bool = false, in shown: CoralLayout) throws(Failure) -> Written {
        do {
            return try write(try shown.moving(part, to: slot, leading: leading), over: shown)
        } catch let error as CoralLayout.LoadError {
            throw .refused(error.words)
        } catch let error as Failure {
            throw error
        } catch {
            throw .notWritten
        }
    }

    /// `layout.set` (K3+): the layout that shows, as `layout` whole, held to every rule a file is (`check`, the room
    /// it needs), written under the shown one's name; on Coral's own it becomes a copy (§10.5), never Coral's file.
    /// `mod`: a mod's press asked. Its content is marked as the mod's (`author`, its own title), never the person's
    /// layout's words, and with `asideFirst` the file it replaces is set aside first (`.previous`), so the person's own
    /// bytes are kept whatever Undo does. A mod's layout is someone else's (§10.6): it shows at once, and is not kept
    /// until the person says yes on its card, on Coral's own (the copy it makes stays the mod's) as on any other.
    /// With no mod (the person, the command line) the shown layout's title, author and `cloned_from` stay.
    @discardableResult
    func replace(with layout: CoralLayout, over shown: CoralLayout, by mod: String? = nil, asideFirst: Bool = true) throws(Failure) -> Written {
        var layout = layout
        if let mod {
            // A mod is named by its handle: one whose id can't stand as an author can't set a layout, so a layout
            // is never written by a mod without saying whose it is.
            guard let handle = Self.handle(mod) else { throw .refused("a mod whose id is no handle can't set a layout") }
            layout.author = handle
        } else {
            layout.title = shown.title
            layout.author = shown.author
        }
        layout.clonedFrom = shown.clonedFrom
        do {
            try layout.check()
        } catch {
            throw .refused((error as? CoralLayout.LoadError)?.words ?? "it isn't a layout")
        }
        if let cramped = LayoutRoom.refusal(layout) { throw .refused(cramped) }
        if mod != nil, asideFirst, available(), !Self.isOwn(shown.name), layouts[shown.name] != nil {
            guard PartFiles.setLayoutAside(shown.name, in: folder) else { throw .notWritten }
        }
        return try write(layout, over: shown, by: mod)
    }

    /// A mod's id as a layout's `author`: a handle (letters, digits, - and _, 39 at most), never Coral's; nil otherwise.
    nonisolated static func handle(_ mod: String) -> String? {
        guard (1...39).contains(mod.count), mod.lowercased() != "coral",
              mod.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }) else { return nil }
        return mod
    }

    /// Undo of a change: the layout as it was before it, written back. It is checked again, as any file is.
    /// `made`: the copy of Coral's own the change made. Coral's own is in use again and the copy goes: deleted while
    /// it is as Coral wrote it, set aside (`.previous`) when anyone saved it since.
    /// A file on disk the window never showed (a save that was refused) is set aside first, never written over.
    /// `undoing`: what the change wrote. A layout kept as it showed before the change is kept again as it comes back,
    /// with the fonts kept with it, and is added from outside again only if it was.
    func restore(_ before: CoralLayout, made: String? = nil, undoing: Written? = nil) throws(Failure) {
        do {
            try before.check()
        } catch {
            throw .refused((error as? CoralLayout.LoadError)?.words ?? "it no longer loads")
        }
        guard available() else { throw .noFile }
        if let made {
            readAll()
            if chosen == made {
                // Back to the layout that was on; when that one has left the folder meanwhile, to Coral's own, so
                // `layout.json` never goes on naming the copy that is about to go.
                let back = Self.isOwn(before.name) ? nil : before.name
                choose(back.flatMap { layouts[$0] == nil ? nil : $0 })
            }
            // Deleted only while its bytes are the ones Coral wrote: a save since, even of the same layout said
            // another way, is someone's file.
            let bytes = (try? PartFiles.layout(made, in: folder)) ?? nil
            let untouched = bytes != nil && writtenBytes[made] == bytes.map(DotfileWriter.sha256)
            guard untouched ? PartFiles.removeLayout(made, in: folder) : PartFiles.setLayoutAside(made, in: folder) else {
                throw .notWritten
            }
            written[made] = nil
            writtenBytes[made] = nil
            readAll()
            return
        }
        guard !Self.isOwn(before.name), PartFiles.isID(before.name) else { throw .noFile }
        let asWritten = try save(before, as: before.name)
        guard let undoing else { return }
        if undoing.keptBefore, asWritten { keep(before.name, fonts: record.fonts[before.name]) }
        setAdded(before.name, undoing.addedBefore)
    }

    /// What Coral itself last wrote as each layout's file, and a hash of the bytes.
    @ObservationIgnored private var written: [String: CoralLayout] = [:]
    @ObservationIgnored private var writtenBytes: [String: String] = [:]

    /// Writes `layout` over the file called `name`, which is in the list. Bytes on disk the window never showed (a
    /// newer save that was refused, or one not read yet) are someone's: set aside first (`.previous`), never written
    /// over. It stays kept only when the version that showed was kept, and the save is the person's (a move, an
    /// Undo), not a mod's, which is marked as from outside instead. True when the bytes read back are Coral's.
    @discardableResult
    private func save(_ layout: CoralLayout, as name: String, byMod: Bool = false) throws(Failure) -> Bool {
        let onDisk = ((try? PartFiles.layout(name, in: folder)) ?? nil).map(DotfileWriter.sha256)
        let shown = loadedHashes[name]
        if onDisk != nil, onDisk != shown { PartFiles.setLayoutAside(name, in: folder) }
        let keptBefore = !byMod && shown != nil && record.used[name] == shown
        let text = layout.fileText
        guard PartFiles.setLayout(text, name: name, in: folder) else { throw .notWritten }
        let hash = DotfileWriter.sha256(Data(text.utf8))
        writtenBytes[name] = hash
        #if DEBUG
        afterWrite(name)
        #endif
        // The watcher would get there too; reading now means the window has moved by the time the menu closes.
        readAll()
        written[name] = layouts[name]
        if byMod { setAdded(name, true) }
        // Kept as Coral wrote it, and only while the bytes read are those: a save from outside in between is not.
        let asWritten = hashes[name] == hash && layouts[name] != nil && problems[name] == nil
        if keptBefore, asWritten { keep(name, fonts: record.fonts[name]) }
        return asWritten
    }

    /// Whether the layout called `name` is as Coral itself last wrote it: a move, an Undo or a copy from one of its
    /// windows, not a save from outside. The window that made the change has said so; no other needs to.
    func wroteItself(_ name: String) -> Bool {
        guard let last = written[name] else { return false }
        return last == layouts[name]
    }

    /// Takes the view out of the window. Its files stay.
    @discardableResult
    func remove(_ part: String, in shown: CoralLayout) throws(Failure) -> Written {
        try write(shown.removing(part), over: shown)
    }

    /// Takes one block of the tree out of the window (P4.2 L3), or moves its view to `slot`. What is left is checked
    /// as any file is: the window must still be one it can show.
    /// `expecting`: the view and the block's key the person pointed at. The file may have changed since (an agent's
    /// save while a menu was open): a path that now holds another block moves nothing.
    @discardableResult
    func removeBlock(at path: [Int], expecting: PartPlace? = nil, movingTo slot: LayoutSlot? = nil,
                     in shown: CoralLayout) throws(Failure) -> Written {
        if let expecting, shown.blockPlace(at: path) != expecting { throw .refused("the layout changed under it") }
        let layout: CoralLayout
        do {
            if let slot {
                layout = try shown.movingBlock(at: path, to: slot)
            } else {
                guard let without = shown.removingBlock(at: path) else { throw Failure.refused("no mod is there") }
                layout = without
            }
            try layout.check()
        } catch let error as CoralLayout.LoadError {
            throw .refused(error.words)
        } catch let error as Failure {
            throw error
        } catch {
            throw .notWritten
        }
        if let cramped = LayoutRoom.refusal(layout) { throw .refused(cramped) }
        return try write(layout, over: shown)
    }

    /// The layout's file without the mod floating as `id` (L10). `expecting`: the mod and the entry it was, so a file
    /// changed under the menu is not changed again.
    func removeFloat(_ id: String, expecting: PartPlace, in shown: CoralLayout) throws(Failure) -> Written {
        guard shown.root.float(id: id)?.place == expecting, let layout = shown.removingFloat(id) else {
            throw .refused("the layout changed under it")
        }
        do {
            try layout.check()
        } catch let error as CoralLayout.LoadError {
            throw .refused(error.words)
        } catch {
            throw .notWritten
        }
        if let cramped = LayoutRoom.refusal(layout) { throw .refused(cramped) }
        return try write(layout, over: shown)
    }

    /// A copy of `layout` as a layout of its own (herdr's `layout.clone`), in use at once. Its file's name.
    /// The copy is the person's own act, so it is made here and kept; the font files it brings are kept with it only
    /// as the person kept them for `layout`: a copy of one they never said yes to brings none until they do.
    func duplicate(_ layout: CoralLayout) throws(Failure) -> String {
        guard available() else { throw .noFile }
        // A copy of Coral's own is the person's layout, called as the copy a change makes is: never by Coral's name.
        if Self.isOwn(layout.name) { return try copy(layout, named: Self.copyName) { LayoutEntry.numbered("My layout", name: $0, base: Self.copyName) } }
        let title = LayoutEntry(layout, added: false).title
        let base = String(layout.name.prefix(32)) + "-copy"
        let fonts = wasUsed(layout.name) ? record.fonts[layout.name] : nil
        return try copy(layout, named: base, keeping: .withFonts(fonts ?? [:])) { name in
            LayoutEntry.numbered("\(title) copy", name: name, base: base)
        }
    }

    /// Writes `layout` as a new file under the first free name after `base`, as a layout made here, and uses it.
    private func copy(_ layout: CoralLayout, named base: String, keeping: NewKeep = .asIs,
                      title: (String) -> String) throws(Failure) -> String {
        var copy = layout
        copy.clonedFrom = layout.name
        copy.author = nil
        return try addFile(named: base, keeping: keeping) { name in
            copy.name = name
            copy.title = title(name)
            return copy
        }
    }

    /// What a new file Coral writes is kept as, once it is read back as Coral wrote it.
    private enum NewKeep {
        /// Kept, with the font files there now: the person's own change.
        case asIs
        /// Kept, with these font files only (the ones the person said yes to).
        case withFonts([String: String])
        /// Not kept: someone else's (a mod's), which asks with its card before it is.
        case not
    }

    /// A new layout file under the first free name after `base`, in use at once. Its file's name. `added`: from
    /// outside (a file, a mod), marked so before anything is kept. When the bytes read back are not the ones Coral
    /// wrote (saved over in between), it is not used: the window stays as it is, and the reason is thrown.
    private func addFile(named base: String, keeping: NewKeep = .asIs, added: Bool = false,
                         layout: (String) -> CoralLayout) throws(Failure) -> String {
        // Counted on disk, loaded or not: one more than the list reads would never show, or would push another out.
        let there = PartFiles.layoutNames(in: folder).filter { !Self.isOwn($0) }.count
        guard there < PartFiles.layoutCount else { throw .refused("the list holds \(PartFiles.layoutCount) layouts at most") }
        var text = ""
        guard let made = PartFiles.addLayout(named: base, in: folder, text: {
            text = layout($0).fileText
            return text
        }) else { throw .notWritten }
        // Known as Coral's own bytes before they are read.
        let hash = DotfileWriter.sha256(Data(text.utf8))
        writtenBytes[made] = hash
        // A new layout starts as its file says: nothing kept under a name some earlier layout had (L4).
        PartFiles.setLayoutState(nil, name: made, in: folder)
        #if DEBUG
        afterWrite(made)
        #endif
        readAll()
        guard let loaded = layouts[made] else {
            // What Coral wrote must load: when it doesn't, nothing of it stays.
            let why = problems[made] ?? "it doesn't load"
            PartFiles.removeLayout(made, in: folder)
            writtenBytes[made] = nil
            readAll()
            throw .refused(why)
        }
        if added { setAdded(made, true) }
        // Used and kept only as Coral wrote it: a file saved under the new name between the write and the read is
        // someone's, and stays in the list for them to pick.
        guard hashes[made] == hash else {
            writtenBytes[made] = nil
            throw .refused("its file was saved over before Coral could use it")
        }
        written[made] = loaded
        switch keeping {
        case .asIs: choose(made, keeping: true)
        case .withFonts(let fonts): choose(made, keeping: true, fonts: fonts)
        case .not: choose(made)
        }
        return made
    }

    // MARK: A layout from outside the folder (Figma Z3)

    /// Reads a layout file from anywhere on disk, as a file of the folder is read: a plain file, 64 KB at most,
    /// never through a link, checked and measured. Nothing is copied yet.
    func readOutside(_ url: URL) throws(Failure) -> CoralLayout {
        try readOutsideNoted(url).layout
    }

    /// `readOutside`, with what translating a herdr file into Coral's said (P8.8, `HerdrLayout`): what was set aside
    /// of it and what of Coral's was added, for the card. Both empty for a file already Coral's.
    func readOutsideNoted(_ url: URL) throws(Failure) -> (layout: CoralLayout, setAside: [String], added: [String]) {
        guard available() else { throw .noFile }
        guard let data = PartFiles.plainFile(at: url, limit: PartFiles.layoutBytes) else { throw .notWritten }
        let translated = HerdrLayout.translate(data, name: HerdrLayout.name(ofFile: url.lastPathComponent))
        do {
            let layout = try CoralLayout.load(translated?.data ?? data)
            if let cramped = LayoutRoom.refusal(layout) { throw Failure.refused(cramped) }
            return (layout, translated?.setAside ?? [], translated?.added ?? [])
        } catch let error as CoralLayout.LoadError {
            throw .refused(error.words)
        } catch let error as Failure {
            throw error
        } catch {
            throw .refused("it can't be read")
        }
    }

    /// Copies a layout read from outside into the folder, as Coral read it (never the file's own bytes), under the
    /// name it gives itself when that is free, and uses it, kept with the font files the card showed. It is marked
    /// as added from outside whatever it says of who made it, so the list never calls it made here. Its file's name.
    func add(_ layout: CoralLayout, fonts: [String: String]) throws(Failure) -> String {
        guard available() else { throw .noFile }
        let base = PartFiles.isID(layout.name) && !Self.isOwn(layout.name) && !layout.name.hasPrefix(Self.copyName)
            ? String(layout.name.prefix(36)) : "added"
        return try addFile(named: base, keeping: .withFonts(fonts), added: true) { name in
            var copy = layout
            copy.name = name
            return copy
        }
    }

    /// Whether the layout called `name` came from outside (a file, a mod): never "Made here", whatever its file says
    /// of who made it.
    private func setAdded(_ name: String, _ added: Bool) {
        guard record.added.contains(name) != added else { return }
        var next = record
        if added { next.added.insert(name) } else { next.added.remove(name) }
        setRecord(next)
    }

    /// The file a mod's layout over Coral's own lands in: named after the mod, never the person's own copy's name.
    nonisolated static func modCopyName(_ mod: String) -> String {
        let plain = String(mod.lowercased().map { $0 == "_" ? "-" : $0 }.prefix(32)) + "-layout"
        guard PartFiles.isID(plain), !plain.hasPrefix(copyName) else { return "mod-layout" }
        return plain
    }

    /// `mod`: the mod's layout (`replace`): never kept by being written and always marked as from outside, and on
    /// Coral's own the copy it makes is the mod's, by its `author` and its own title, not one made here.
    private func write(_ layout: CoralLayout, over shown: CoralLayout, by mod: String? = nil) throws(Failure) -> Written {
        guard available() else { throw .noFile }
        // Coral's own is never written: the change is a layout of the person's from here on, and Coral's own stays
        // in the list as it shipped.
        if Self.isOwn(shown.name) {
            var layout = layout
            layout.name = shown.name
            guard let mod else {
                let made = try copy(layout, named: Self.copyName) { LayoutEntry.numbered("My layout", name: $0, base: Self.copyName) }
                return Written(made: made)
            }
            layout.clonedFrom = shown.name
            let made = try addFile(named: Self.modCopyName(mod), keeping: .not, added: true) { name in
                var copy = layout
                copy.name = name
                return copy
            }
            return Written(made: made)
        }
        guard layouts[shown.name] != nil else { throw .noFile }
        let before = Written(keptBefore: loadedHashes[shown.name].map { record.used[shown.name] == $0 } ?? false,
                             addedBefore: record.added.contains(shown.name))
        var layout = layout
        layout.name = shown.name
        try save(layout, as: shown.name, byMod: mod != nil)
        return before
    }
}

/// One layout as the list shows it (L9; Figma Z1, Z2): what it is called and who made it. The words are Coral's own
/// to draw, so a file's are held before they get here.
struct LayoutEntry: Identifiable, Equatable {
    /// The layout's file name; nil for Coral's own.
    var name: String?
    var title: String
    /// "Coral's own", "Made here", "@mira" or "From a file".
    var by: String
    /// Not made here: someone else's by its `author`, or added from a file that names none.
    var fromOutside: Bool

    var id: String { name ?? "" }
    var isOwn: Bool { name == nil }

    static let own = LayoutEntry(name: nil, title: "Coral", by: "Coral's own", fromOutside: false)

    init(name: String?, title: String, by: String, fromOutside: Bool) {
        self.name = name
        self.title = title
        self.by = by
        self.fromOutside = fromOutside
    }

    /// `added`: it came in from a file (Settings), whatever it says of who made it.
    init(_ layout: CoralLayout, added: Bool) {
        name = layout.name
        title = Self.title(said: layout.title, name: layout.name)
        if let author = layout.author {
            by = "@\(author)"
        } else {
            by = added ? "From a file" : "Made here"
        }
        fromOutside = layout.author != nil || added
    }

    /// What a layout is called in Coral's own list. Its `title`, when that can stand there: letters, digits, spaces and
    /// a few marks on one line (no commas, quotes or colons, which would read as the list's own fields aloud; no
    /// stack of accents), cut to what a chip holds, none of the words of Coral's asks, and nothing that reads as
    /// Coral's name or as the list's own words, lookalike letters included. Else its file's name, held the same way
    /// (a file Coral itself named after its own, `coral-edited`, may say so), else "Layout".
    static func title(said: String?, name: String) -> String {
        if let said, let fit = held(said) { return fit }
        if let fit = held(name, coralsOwnName: PartFiles.isKeptEditName(name)) { return fit }
        return "Layout"
    }

    /// The words the list says of a layout itself: a title may be none of them, nor hold Coral's name.
    static let ownWords = ["coral", "made here", "from a file", "on now", "not kept", "showing"]

    private static func held(_ words: String, coralsOwnName: Bool = false) -> String? {
        let plain = PartRequest.plainName(words.replacingOccurrences(of: ",", with: " "), id: "")
        guard plain != "this", let fit = YoursChipModel.words(plain) else { return nil }
        let read = PartCheck.readAs(fit)
        if !coralsOwnName, ownWords.contains(where: read.contains) { return nil }
        return fit
    }

    /// What a toast or VoiceOver calls a layout: its title, and who made it when that is someone else, so a switch is
    /// never said by a name alone that a stranger picked.
    var named: String {
        guard fromOutside else { return title }
        return by.hasPrefix("@") ? "\(title) by \(by)" : "\(title), from a file"
    }

    /// `words` for the first file of `base`, `words 2` for `base-2`: what a copy is called after the name it took.
    static func numbered(_ words: String, name: String, base: String) -> String {
        guard name.hasPrefix(base + "-"), let number = Int(name.dropFirst(base.count + 1)) else { return words }
        return "\(words) \(number)"
    }
}
