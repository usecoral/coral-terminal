import AppKit
import CoralKit
import CoralParts
import ImageIO
import Observation

/// One Part as the window shows it.
struct PartShown: Equatable {
    enum Problem: Equatable {
        /// The newest edit on disk didn't load; what shows is the last one that did (docs/36 §8.4, Figma A3).
        case edit(String)
        /// The Part that is loaded failed while running, or was turned off.
        case stopped(String)

        var text: String {
            switch self {
            case .edit(let text), .stopped(let text): text
            }
        }
    }

    var name: String
    /// The last tree it drew; kept while a newer edit fails.
    var tree: PartNode?
    var problem: Problem?
    /// When the version that shows was loaded.
    var loadedAt: Date?
}

/// One place a view is drawn in. In a slot or beside a tab it is the view's own copy in the runner (`block` nil). A
/// view that is a block of the window's tree (P4.2 L3, docs/36 §10.1) runs once for each block, as one herdr mod does
/// for each of its blocks: a copy with its own state under `name`, started the first time the block shows and kept,
/// shown or not, while the layout holds the block with the same `props`.
struct PartPlace: Hashable, Sendable {
    let id: String
    /// The block's key (`LayoutFrames.Block.key`); nil for the view's own copy.
    var block: String?

    /// What the runner knows the copy as. A view's name has no dot, so no copy's name is a view's or a trial's.
    var name: String { block.map { "\(id).b.\($0)" } ?? id }
}

/// The Parts manager (P2.6, docs/36 §8.4, §19): watches `Parts/parts/`, and for each Part there keeps the newest
/// version that loads running in the runner (`PartsRunnerClient`) and its last tree for the window.
///
/// An edit is tried beside the version that runs, under another name (`<id>.next`): read from disk, manifest
/// checked, loaded, drawn once. Only when all of that passes does it take the Part's place; else the old version
/// keeps running with its state, the reason goes to `view.error` in the Part's folder, and the pane says so.
///
/// A mod with powers loads like any other; its powers go to the broker (P2.4), which uses them only with the
/// person's yes in that project, given on the consent card (P2.5, `ModConsent`): the first time one of its copies
/// shows in a project it has no yes in, the card asks. A mod here gets a small snapshot of free data (project, agents,
/// theme) and its own events; a named action that is no power (`url.open`) is not run and is written to its `.log`.
@MainActor
@Observable
final class PartsManager {
    static let shared: PartsManager = {
        let manager = PartsManager(folder: .app, client: PartsRunnerClient())
        manager.loadsCoralsOwn = true
        return manager
    }()

    /// Loads Coral's own pieces drawn from files (`BundledMods.coralsOwn`, P4.6): the app's manager does; a test's only
    /// when it says so.
    @ObservationIgnored var loadsCoralsOwn = false

    /// Every Part found, by id. What the panes draw.
    private(set) var parts: [String: PartShown] = [:]
    /// The last tree of each copy that is a block of the window's tree, by the copy's name (`PartPlace.name`).
    private(set) var blockTrees: [String: PartNode] = [:]
    /// The tab each header copy's tree was drawn for (`pane.tab` in the data sent with that draw).
    private(set) var blockDrawn: [String: String] = [:]

    @ObservationIgnored let folder: ConfigFolder
    @ObservationIgnored let client: PartsRunnerClient
    /// What each Part was last read as (`PartFiles.fingerprint`): an event that changes none of it starts nothing.
    @ObservationIgnored private var seen: [String: String] = [:]
    /// The version of each Part that runs.
    @ObservationIgnored private var good: [String: PartSource] = [:]
    @ObservationIgnored private var pictures: [String: [String: PartPicture]] = [:]
    /// What each Part's `view()` gets, as JSON, from the pane that shows it. Before a pane says more it has the same
    /// keys, empty (`noData`), so a Part is first tried with the shape it will always see.
    @ObservationIgnored private var data: [String: String] = [:]
    private static let noData = String(decoding: RunnerCoding.encode(PartData.empty), as: UTF8.self)

    /// Whether the data a copy was drawn from is kept (`drew`): Coral's own pieces and their edited copies, whose tree
    /// stands for a piece of the window only once drawn from what the window gave it.
    static func keepsBase(_ name: String) -> Bool {
        StripExtra.windowFed.contains(String(name.prefix { $0 != "." }))
    }

    /// What a copy of one of Coral's own pieces reads (P4.6 c, `mods/<id>-edited/`) beside the free data, by its id:
    /// the keys the guide promises, so a load's trial, drawn before any window gives it its own, finds them there.
    /// Empty here; `sample` (`mods check`, `mods shot`): the sample workspace's.
    static func promised(_ id: String, sample: Bool = false) -> [String: JSONValue] {
        switch id {
        case TabStripPiece.editedID:
            guard sample, case .object(let data) = TabStripPiece.data(WorkspaceModel(source: SampleWorkspace(busy: false, many: false),
                                                                                     homeFolder: "/nonexistent-home")) else { return ["tabs": .array([])] }
            return data
        case ServersPiece.editedID:
            return ["servers": .object(["only": .bool(false), "project": .string(""), "groups": .array([])])]
        default:
            return [:]
        }
    }

    private static let promisedData: [String: String] = Dictionary(uniqueKeysWithValues: [TabStripPiece.editedID, ServersPiece.editedID].map { id in
        guard case .object(var data) = PartData.empty else { return (id, noData) }
        for (key, value) in promised(id) { data[key] = value }
        return (id, String(decoding: RunnerCoding.encode(JSONValue.object(data)), as: UTF8.self))
    })
    /// Events sent to each Part and not handled yet: it is drawn after the last of them, not after each.
    @ObservationIgnored private var waiting: [String: Int] = [:]
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// How many panes show each Part: only those are drawn again when the data changes.
    @ObservationIgnored private var showing: [String: Int] = [:]
    @ObservationIgnored private var focused: String?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var scanAgain = false
    /// The end of the line a Part's events wait in, so they reach it in the order they happened.
    @ObservationIgnored private var line: Task<Void, Never>?
    @ObservationIgnored private var pointerSent: [String: ContinuousClock.Instant] = [:]
    /// Each copy's draws so far (`PartHost.draws`, K13).
    @ObservationIgnored private(set) var drawCount: [String: Int] = [:]
    /// The data (as `setData` took it) the copies of Coral's own pieces last drew from, by copy (`drew`). Observed: a
    /// draw from new data that made the same tree still tells whoever waits for it.
    private var drawnBase: [String: String] = [:]
    @ObservationIgnored private var pointerWaiting: [String: PartSignal] = [:]
    @ObservationIgnored private var notes: [String: [String]] = [:]
    /// The copies the windows' layouts hold for their blocks, by name: whose each is, and what its block is for.
    /// `blocksLoaded` are the ones that run now. `held` is what each window said it holds: a copy stays while any does.
    @ObservationIgnored private var blocks: [String: (id: String, props: JSONValue)] = [:]
    @ObservationIgnored private var blocksLoaded: Set<String> = []
    @ObservationIgnored private var held: [AnyHashable: [PartPlace: JSONValue?]] = [:]
    /// The copies of each view that failed since they last drew: the view's own (its id) and its blocks'. The view is
    /// "stopped" while any is in it.
    @ObservationIgnored private var failing: [String: Set<String>] = [:]
    /// How many warnings the check had for the version of each Part that runs.
    @ObservationIgnored private var warnings: [String: Int] = [:]
    /// What those were, a line each, so `mods status` can say them (an agent can't see the window).
    @ObservationIgnored private var warningLines: [String: [String]] = [:]
    /// What `.status.json` was last written as.
    @ObservationIgnored private var statusWritten: PartsStatus?
    /// Set by `stop()`: a scan still on its way writes no status after it.
    @ObservationIgnored private var ended = false
    /// Whether `stop()` was called: a lane's clock reads nothing after it.
    var isStopped: Bool { ended }

    /// Runs a named action a view's button asked for, when it is one a view may run with nothing granted
    /// (`LayoutClicks.Change.actions`); false for any other. Set by the app; nil runs none.
    /// `copy`: the copy whose button was pressed, by its name in the runner (`PartPlace.name`): a header's copy runs
    /// its own tab's commands (L8), and which tab that is goes by the copy.
    @ObservationIgnored var runsAction: (@MainActor (_ action: PartAction, _ view: String, _ copy: String) -> Bool)?
    /// The broker a view's powers go through (P2.4, docs/36 §12.4): `command.run` and `file.open`. Nil uses none.
    @ObservationIgnored var broker: PartBroker?
    /// What a herdr mod last tried that its yes doesn't cover, by mod, said in its place for `saidSeconds` (P8.9 S5c,
    /// D18.1: "you are told"). Coral's words, with a program's plain name at most.
    private(set) var refusedSaid: [String: String] = [:]
    @ObservationIgnored private var refusedEnds: [String: Task<Void, Never>] = [:]
    nonisolated static let saidSeconds = 8.0

    /// `program` nil: not a name Coral shows.
    func sayRefused(_ mod: String, program: String?) {
        let words = "Tried to run \(program ?? "a command"): not in what you allowed"
        // Once, however many places show the mod.
        if refusedSaid[mod] != words {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\u{201C}\(ModConsentText.name(good[mod]?.manifest.name ?? mod))\u{201D}: \(words)",
                                            .priority: NSAccessibilityPriorityLevel.low.rawValue])
        }
        refusedSaid[mod] = words
        refusedEnds[mod]?.cancel()
        refusedEnds[mod] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.saidSeconds))
            guard !Task.isCancelled, let self else { return }
            self.refusedSaid[mod] = nil
            self.refusedEnds[mod] = nil
        }
    }

    /// The folder of a project, by its id: where a view's power runs is the project of the pane that shows it. Set by
    /// the app; nil runs none.
    @ObservationIgnored var projectFolder: (@MainActor (_ projectID: String) -> String?)?
    /// The project each copy was last drawn for, by the copy's name: what its powers run in. Observed: a surface that
    /// has no project of its own reads its consent gate through it (P2.5).
    private var projectOf: [String: String] = [:]
    /// Each project's real folder, by its id, as last resolved when a copy showed there: what a surface's consent gate
    /// reads on every draw, so no draw resolves a path or scans the projects.
    private var realFolders: [String: String] = [:]
    /// What `grantHolds` found, by target, for one version of the grants and until the next sync or mod load: a copy
    /// asks it on every draw, and the grant check hashes the mod's powers. A pause, a consent answer or a window
    /// closing syncs, which starts it over.
    @ObservationIgnored private var holdsFound: (grants: Int, holds: [ModDataFeed.Target: Bool]) = (-1, [:])
    /// Shown projects whose folder is never handed to a mod (home, the disk, a system folder), already logged once.
    @ObservationIgnored private var rootRefusalsLogged: Set<ModDataFeed.Target> = []
    /// When the consent card asks (P2.5): told each time a copy of a mod with powers shows in a project. Nil asks
    /// nothing, and the broker refuses every power without a yes.
    @ObservationIgnored var consent: ModConsent?
    /// What each view's `data` runs (P2.8): commands through the broker while a copy shows in a project with a yes.
    @ObservationIgnored let feed = ModDataFeed()
    /// K2 (docs/39 section 2, Lane A): what views read of the workspace, their windows, their areas and their tabs.
    @ObservationIgnored var workspace: ModWorkspaceData?
    /// I3: what each mod's `marks` and `sends` give, worked out when its data changes (`ModDerive`).
    @ObservationIgnored var derive: ModDerive?
    /// A surface's area or its tab changed (`PartSurface`, through `PartHost.resized`): the copy, its size, and the
    /// tab a pane or a header sits on (nil anywhere else).
    @ObservationIgnored var surfaceSized: (@MainActor (_ copy: String, _ size: CGSize, _ tab: String?) -> Void)?
    /// Every project Coral holds, by id, in any window: where a `scope: "granted"` entry may run.
    @ObservationIgnored var knownProjects: @MainActor () -> [String] = { [] }
    /// A project's tabs in the sidebar's order, as an `each` entry reads them.
    @ObservationIgnored var projectTabs: @MainActor (_ project: String) -> [ModDataFeed.Tab] = { _ in [] }
    @ObservationIgnored private var watchingTrust = false
    /// Each view's tick (`export const every = "1s"`, P2.8), in seconds, and the clock of each copy on screen.
    @ObservationIgnored private var tickEvery: [String: Int] = [:]
    /// herdr mods' timers and tasks (P8.9 S4): each copy woken while it shows, when its entry says one is due.
    @ObservationIgnored let clock = HerdrClock()
    @ObservationIgnored private var ticks: [String: Task<Void, Never>] = [:]
    /// The project each copy's tree on screen was drawn for: a press counts only while that is still the copy's
    /// project (one copy shown in two windows draws for the last one; P2.8 review).
    @ObservationIgnored private var drawnProject: [String: String?] = [:]
    /// Goes up with each version of a view that loads: a result of a press under an older one goes nowhere.
    @ObservationIgnored private var generation: [String: Int] = [:]
    /// What each copy was last drawn with, and from what: drawn again with no new data, nothing is encoded again.
    @ObservationIgnored private var composedCache: [String: (base: String, project: String?, version: Int, provided: [Int], loaded: Int,
                                                             json: String)] = [:]
    @ObservationIgnored private var grantsSeen = 0

    // MARK: The gallery lanes' seams (docs/39 section 10.2, `ModHost.swift`)

    /// What each kind of act is handed to (`handle(_:with:)`); a kind with none is refused.
    @ObservationIgnored private var effectHandlers: [String: ModEffectHandler] = [:]
    /// Why a key command's acts can't run in its window now (docs/39 section 5, `ModKeyCommands`); nil when they can.
    @ObservationIgnored var commandHeld: ((ModEffectContext) -> String?)?
    /// What adds host keys to each copy's data (`provide(_:)`).
    @ObservationIgnored private var dataProviders: [ModDataProvider] = []
    /// Told the id of each mod that is removed (`whenRemoved`), after the broker forgot it: what it kept goes.
    @ObservationIgnored private var removedHooks: [@MainActor (String) -> Void] = []
    /// Told the id of each mod put away (`whenUnloaded`): removed, or off (Settings › Mods, Coral's own switch), so what
    /// it showed and what ran for it ends; what it kept stays unless it is removed too.
    @ObservationIgnored private var unloadedHooks: [@MainActor (String) -> Void] = []
    /// Told each time what may run was worked out again (`syncFeeds`): a yes given or taken back, a mod off, a new version.
    @ObservationIgnored private var syncedHooks: [@MainActor () -> Void] = []
    /// Told each `data.refresh` with the mod, the copy and the key asked (nil for all); true when it read something
    /// of its own for it (`whenRefreshed`).
    @ObservationIgnored private var yesTakenBackHooks: [@MainActor (String) -> Void] = []
    @ObservationIgnored private var refreshHooks: [@MainActor (_ mod: String, _ copy: String, _ key: String?) -> Bool] = []
    /// At the first scan, forgets what is kept for mods whose folders went while Coral was closed (docs/39 section 4.3).
    /// Only for the app's own folder, whose database is the one beside it; a sample or a test folder sets it.
    @ObservationIgnored var forgetsMissingMods: Bool
    /// Told what happens to copies (`observeCopies(_:)`).
    @ObservationIgnored private var copyObservers: [@MainActor (CopyChange) -> Void] = []
    /// What each view's `data` export asked for, as read when its version loaded.
    @ObservationIgnored private var reads: [String: ModData.Read] = [:]
    /// Which of `marks` and `sends` each mod exports (I3, `ModDerive`), as its version that runs said when it loaded.
    @ObservationIgnored private(set) var derives: [String: [String]] = [:]
    /// The window that holds each copy's surface (docs/39 section 1.3), by the copy's name: the one that said so last.
    @ObservationIgnored private var windowOfCopy: [String: AnyHashable] = [:]
    /// How many surfaces of each copy's own (a slot, a pane) show in each window: told by `appeared` and `disappeared`.
    @ObservationIgnored private var ownWindows: [String: [AnyHashable: Int]] = [:]
    /// The last pointer down on each copy: an up on the same node within `activationWindow` is a person's activation.
    @ObservationIgnored private var pointerDown: [String: (node: String, at: ContinuousClock.Instant, grant: ModActivationGrant)] = [:]
    /// What each copy was last drawn with: a provider's change draws only the copies whose data it changed.
    @ObservationIgnored private var drawnWith: [String: String] = [:]
    /// How long after a pointer down an up still counts as the person's (docs/39 section 1.2).
    nonisolated static let activationWindow = Duration.milliseconds(500)

    /// The suffix an edit is tried under. Not a Part name (`PartFiles.isID` has no dot), so it meets no real Part.
    static let trial = ".next"
    /// One of the runner's places stays free for the trial.
    static let limit = RunnerLimits.parts - 1

    init(folder: ConfigFolder, client: PartsRunnerClient) {
        self.folder = folder
        self.client = client
        forgetsMissingMods = folder.mirrorsToDatabase
        feed.run = { [weak self] target, request in
            guard let self else { return .failure(BrokerRefusal("Coral is closing", counts: false)) }
            return await self.runData(target, request)
        }
        feed.changed = { [weak self] target in self?.feedChanged(target) }
        feed.tabs = { [weak self] target in self?.projectTabs(target.project) ?? [] }
        // A granted project's yes, checked again where it is shown and stored: a take-back counts before the next sync.
        feed.grantHolds = { [weak self] target in self?.grantHolds(target) ?? false }
        feed.yesGiven = { [weak self] target in self?.yesGiven(target) ?? false }
        feed.sleepChanged = { [weak self] in self?.syncFeeds() }
        feed.failed = { [weak self] target, key, reason in
            guard let self else { return }
            PartFiles.log("data.\(key) did not update: \(reason)\n", for: target.mod, in: self.folder)
        }
        clock.mayRun = { [weak self] in self?.runsOnItsOwn($0) ?? false }
        clock.busy = { [weak self] in self?.waiting[$0] != nil }
        clock.fire = { [weak self] in self?.send($0, .named(HerdrClock.wakeEvent), .null) }
        observeCopies { [weak self] change in
            guard let self else { return }
            switch change {
            case .restarted(let name): self.clock.forget(name)
            case .removed(let id), .unloaded(let id): self.clock.forget { self.owner($0) == id }
            case .synced: break
            }
        }
        // Each gallery lane registers its handlers and providers in its own file; Lane 0 has none.
        ModLanes.register(self)
    }

    /// Whether this build runs Parts at all (Debug builds, until Parts ship).
    var isAvailable: Bool { PartsRunnerClient.isAvailable }

    // MARK: Watching

    /// Reads the folder and keeps reading it as it changes. Does nothing in a build without the runner.
    func start() {
        guard isAvailable, watcher == nil, let url = PartFiles.modsURL(in: folder) else { return }
        ended = false
        feed.watchSleep()
        // Fresh on every start (P3.1): what an agent reads before it writes a Part is this build's own.
        writeGuide()
        // Blocks live beside `mods/`, so the folder above both is what is watched.
        watcher = FolderWatcher(url.deletingLastPathComponent()) { [weak self] paths in
            // The guide is Coral's: an edit to it, or its removal, is put right at once (a write that changes
            // nothing touches no file, so Coral's own write ends here).
            if paths.contains(where: PartFiles.isGuide) { self?.writeGuide() }
            // Coral's own writes into a Part's folder change nothing a load reads.
            if !paths.isEmpty, paths.allSatisfy(PartFiles.isCoralsOwn) { return }
            self?.scan()
        }
        scan()
    }

    private func writeGuide() {
        let builtIns = PartGuide.builtInsMarkdown(CoralBuiltIns.list(), configAPI: configAPI)
        if !PartFiles.writeGuide(PartFiles.guideHost(for: folder), builtIns: builtIns, in: folder) {
            NSLog("Coral Terminal: the guide for agents could not be written into %@", folder.url.path)
        }
    }

    func stop() {
        watcher = nil
        ended = true
        retry?.cancel()
        // Nothing of a view's runs on its own once Coral stops reading the folder.
        feed.update(active: [])
        for task in ticks.values { task.cancel() }
        ticks = [:]
        clock.stopAll()
        broker?.flushScheduled()
        // Nothing is watched from here on: a status left behind would speak for saves nobody reads.
        guard statusWritten != nil else { return }
        statusWritten = nil
        PartFiles.setStatus(nil, in: folder)
    }

    /// Reads every Part again and loads the ones that changed. One scan at a time; a change during one starts
    /// another when it ends.
    func scan() {
        guard !scanning else {
            scanAgain = true
            return
        }
        scanning = true
        Task {
            repeat {
                scanAgain = false
                await scanOnce()
            } while scanAgain
            scanning = false
        }
    }

    /// The pane's Try again: the view is loaded again from what is on disk, exactly as a fresh save of its files
    /// would be (forgetting what it was last read as makes the next scan take it). Nothing for an id not shown.
    func retry(_ id: String) {
        guard parts[id] != nil else { return }
        seen[id] = nil
        retried.insert(id)
        scan()
    }

    /// How many changes on disk have loaded since the first scan: a new view, or a saved edit that passed. What was
    /// already there at start doesn't count, nor does Try again. The skill offer waits for one (`SkillOfferFlow`).
    private(set) var changesLoaded = 0
    @ObservationIgnored private var scannedOnce = false
    @ObservationIgnored private var retried: Set<String> = []

    /// For tests: returns when no scan runs and none waits.
    func settle() async {
        while scanning { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func scanOnce() async {
        let folder = folder
        let limit = Self.limit
        let known = Set(seen.keys)
        // Coral's own mods that are on (I3), read from the app's bundle, never from the person's folder.
        let bundled = BundledMods.sources(coralsOwn: loadsCoralsOwn)
        // The person's mods turned off in Settings › Mods (D3.1) aren't loaded; their folders and yeses stay.
        let off = offMods()
        let found = await Task.detached { () -> [(id: String, result: Result<PartSource, PartProblem>, fingerprint: String)] in
            // The Parts already here keep their places; new ones take what is left, so a crowd of new folders
            // never pushes a Part that runs out.
            let ids = PartFiles.ids(in: folder).filter { !off.contains($0) }
            // A bundled mod of the person's to turn on (GitHub) takes one of their places; Coral's own pieces none.
            let room = max(limit - bundled.filter { !RunnerLimits.isOwn($0.id) }.count, 0)
            let kept = ids.filter(known.contains).prefix(room)
            let chosen = (kept + ids.filter { !known.contains($0) }.prefix(room - kept.count)).sorted()
            return BundledMods.merge(chosen.map { id in
                let result: Result<PartSource, PartProblem>
                do throws(PartProblem) {
                    result = .success(try PartFiles.read(id, in: folder))
                } catch {
                    result = .failure(error)
                }
                return (id, result, PartFiles.fingerprint(result))
            }, bundled, fingerprint: PartFiles.fingerprint)
        }.value
        // A bundled mod that is off has no folder, and its yes is kept for when it is on again.
        if !scannedOnce { forgetMissing(PartFiles.ids(in: folder) + BundledMods.ids) }
        // What is gone goes first, so its place in the runner is free for what came.
        let ids = Set(found.map(\.id))
        // Coral's own mod turned off while a folder of the person's has its id: the bundled one goes first (I3).
        for id in BundledMods.ids where good[id]?.bundled == true && !bundled.contains(where: { $0.id == id }) { await remove(id, keepsWhatItHas: true) }
        for id in Array(seen.keys) + Array(parts.keys) where !ids.contains(id) && (seen[id] != nil || parts[id] != nil) {
            // Off (as this scan read it, so a flip back on meanwhile doesn't make it forgotten) or Coral's own: put away,
            // with its yes and what it kept. Else its folder is gone.
            await remove(id, keepsWhatItHas: PartFiles.coralsIDs.contains(id) || off.contains(id))
        }
        var again = false
        for (id, result, fingerprint) in found where seen[id] != fingerprint {
            // Recorded only when the answer is the Part's own: a runner that didn't answer is asked again.
            if await load(id, result) {
                seen[id] = fingerprint
                if scannedOnce, !retried.contains(id), parts[id]?.problem == nil { changesLoaded += 1 }
                retried.remove(id)
            } else {
                again = true
            }
        }
        scannedOnce = true
        writeStatus()
        if again {
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { self?.scan() }
            }
        }
    }

    // MARK: What the command line reads

    /// Writes what the window holds of each Part into `.status.json` when it changed (P3.2): `coral-terminal parts
    /// status` reads it, so an agent learns whether its save loaded.
    private func writeStatus() {
        guard !ended else { return }
        var status = PartsStatus(pid: getpid(), parts: [:])
        for (id, shown) in parts {
            guard let fingerprint = seen[id] else { continue }
            let state: PartsStatus.Part.State
            switch shown.problem {
            case nil: state = .loaded
            case .edit: state = good[id] == nil ? .error : .lastGood
            case .stopped: state = .stopped
            }
            status.parts[id] = PartsStatus.Part(state: state, fingerprint: fingerprint, problem: shown.problem?.text,
                                                warnings: shown.problem == nil ? warnings[id] ?? 0 : 0,
                                                notes: shown.problem == nil ? warningLines[id] : nil)
        }
        guard status != statusWritten else { return }
        statusWritten = status
        PartFiles.setStatus(status, in: folder)
    }

    // MARK: Loading

    /// Tries what was read (`PartTrial`: this build's rules, a load beside the version that runs, one draw, the
    /// check) and, when it passes, puts it in the Part's place. False when the runner gave no answer of the Part's
    /// own (it wasn't there, or was full): the same files are worth trying again.
    private func load(_ id: String, _ result: Result<PartSource, PartProblem>) async -> Bool {
        let source: PartSource
        switch result {
        case .failure(let problem): return refuse(id, PartTrial(problem, id: id))
        case .success(let read): source = read
        }
        await makeRoom(for: id)
        let trial = await PartTrial.run(source, id: id, as: id + Self.trial, data: composed(id, caching: false), client: client)
        guard trial.passes else { return refuse(id, trial) }
        // A mod that only changes Claude's working words (SW, docs/36 §6.2) has no view: nothing goes to the runner.
        if !source.hasView { return loadWords(id, source, trial) }
        // Its still pictures, decoded off the main thread (V1.6 security audit: a mod's PNGs held the window for
        // seconds), here with the trial's own wait, before anything of the Part changes: nothing else runs in between.
        let rasters = source.assets.filter { trial.svgs[$0.key] == nil && !PartSVG.sniff($0.value) }
        let (stills, allowed) = await Task.detached(priority: .userInitiated) {
            (PartPictures.stills(rasters), PartPictures.withinBudget(rasters))
        }.value

        // It passes: it takes the Part's place.
        let reply = await client.load(part: id, entry: "\(id)/\(source.entryFile)", files: source.modules(as: id))
        guard reply.status == .ok else {
            let settled = refuse(id, PartTrial(refused: reply, id: id, as: id, view: source.entryFile))
            // The old version went with the failed load: back in, from what is kept here.
            if let old = good[id], old.hasView { await client.load(part: id, entry: "\(id)/\(old.entryFile)", files: old.modules(as: id)) }
            return settled
        }
        good[id] = source
        // What its `data` runs (P2.8): read from what the runner found exported, checked by the broker on every run.
        let reads = ModData.read(reply.data)
        self.reads[id] = reads
        derives[id] = reply.derives ?? []
        holdsFound.holds = [:]
        let dropped = feed.setSpec(id, reads, manifest: source.manifest)
        // A load that says something, or a version the log hasn't named yet, starts with a line of its own: what came
        // before belongs to an earlier load. A quiet reload of the same version writes nothing.
        let said = reads.problems + dropped
        if !said.isEmpty || loadedMarked[id] != source.manifest.version {
            loadedMarked[id] = source.manifest.version
            PartFiles.log(lines: [Self.loadedLine(source.manifest, reads)] + said, for: id, in: folder)
        }
        generation[id, default: 0] += 1
        tell(.restarted(id))
        for name in blockNames(of: id) { tell(.restarted(name)) }
        switch ModData.tick(reply.every) {
        case .success(let seconds)?: tickEvery[id] = seconds
        case .failure(let failure)?:
            tickEvery[id] = nil
            PartFiles.log("every: \(failure.reason); the view doesn't tick\n", for: id, in: folder)
        case nil: tickEvery[id] = nil
        }
        // A new version ticks at its own pace.
        for name in Array(ticks.keys) where owner(name) == id {
            ticks.removeValue(forKey: name)?.cancel()
        }
        // A new version: a job whose entry or yes doesn't hold for it ends (P2.4).
        broker?.reloaded(source.manifest)
        // Its powers may have changed: each project it shows in is checked again (P2.5); Don't allow stays.
        consent?.reloaded(id)
        // A card a view's action raised was for the version that went (docs/39 section 3.3).
        ModActionAsks.shared.forget(id)
        failing[id] = nil
        warnings[id] = trial.remarks
        warningLines[id] = trial.remarkLines
        // An SVG as the trial read and drew it, off the main thread; one it refused shows nothing. Stills as decoded
        // above; an animated GIF, at most 512 px and 200 frames, is AppKit's to play.
        pictures[id] = source.assets.reduce(into: [:]) { kept, asset in
            if let svg = trial.svgs[asset.key] {
                kept[asset.key] = PartPictures.vector(svg)
            } else if let still = stills[asset.key] {
                kept[asset.key] = PartPicture(image: NSImage(cgImage: still.image, size: still.size))
            } else if allowed.contains(asset.key), case .success(let header) = PartPictures.raster(asset.value), header.animated,
                      let picture = PartPictures.picture(asset.value) {
                kept[asset.key] = picture
            }
        }
        parts[id] = PartShown(name: source.manifest.name, tree: parts[id]?.tree, problem: nil, loadedAt: Date())
        PartFiles.setError(nil, for: id, in: folder)
        if focused == id { await client.focus(part: id) }
        await draw(id)
        // Its copies in the window's blocks start over from the new version, as the view's own did.
        for name in blockNames(of: id) {
            let ran = blocksLoaded.remove(name) != nil
            // One that shows starts now, whether it ran before or waited for the view's first load. One nothing shows
            // (a stack's other face) ends here and starts from the new version when it shows.
            if showing[name] != nil {
                inLine { await $0.draw(name) }
            } else if ran {
                await client.unload(part: name)
            }
        }
        for name in showing.keys where owner(name) == id { checkConsent(name) }
        syncFeeds()
        return true
    }

    /// SW: a mod with no view takes its place without the runner. Its powers go to the broker and the card as any
    /// mod's; nothing of it draws or runs code.
    private func loadWords(_ id: String, _ source: PartSource, _ trial: PartTrial) -> Bool {
        // A view before it (review round 1, #3): everything of it ends as when it is put away, its copies in the
        // window's blocks too; nothing runs or ticks for a mod with no view.
        let hadView = good[id]?.hasView == true
        let blocks = blockNames(of: id)
        if hadView {
            let client = client
            Task { await client.unload(part: id) }
            for name in blocks where blocksLoaded.remove(name) != nil {
                Task { await client.unload(part: name) }
            }
        }
        for name in Array(ticks.keys) where owner(name) == id { ticks.removeValue(forKey: name)?.cancel() }
        _ = feed.setSpec(id, ModData.Read(), manifest: source.manifest)
        ModActionAsks.shared.forget(id)
        good[id] = source
        reads[id] = nil
        derives[id] = []
        holdsFound.holds = [:]
        if loadedMarked[id] != source.manifest.version {
            loadedMarked[id] = source.manifest.version
            PartFiles.log(lines: ["loaded v\(source.manifest.version) · Claude's working words only"], for: id, in: folder)
        }
        generation[id, default: 0] += 1
        tell(.restarted(id))
        tickEvery[id] = nil
        broker?.reloaded(source.manifest)
        consent?.reloaded(id)
        failing[id] = nil
        warnings[id] = trial.remarks
        warningLines[id] = trial.remarkLines
        pictures[id] = [:]
        parts[id] = PartShown(name: source.manifest.name, tree: nil, problem: nil, loadedAt: Date())
        PartFiles.setError(nil, for: id, in: folder)
        syncFeeds()
        return true
    }

    /// SW: every mod that runs now (each is on), by its manifest.
    var loadedManifests: [PartManifest] { good.values.map(\.manifest) }

    /// The edit didn't load: what runs keeps running, the reason is in the pane, and `view.error` holds what
    /// `parts check` would print for it.
    private func refuse(_ id: String, _ trial: PartTrial) -> Bool {
        var shown = parts[id] ?? PartShown(name: id)
        shown.problem = .edit(trial.words)
        parts[id] = shown
        PartFiles.setError(trial.report + "\n", for: id, in: folder)
        if let log = trial.log { PartFiles.log(log, for: id, in: folder, console: true) }
        return trial.answered
    }

    private func remove(_ id: String, keepsWhatItHas keeps: Bool) async {
        seen[id] = nil
        good[id] = nil
        failing[id] = nil
        pictures[id] = nil
        refusedEnds.removeValue(forKey: id)?.cancel()
        refusedSaid[id] = nil
        notes[id] = nil
        warnings[id] = nil
        warningLines[id] = nil
        parts[id] = nil
        data[id] = nil
        projectOf = projectOf.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        drawnProject = drawnProject.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        composedCache = composedCache.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        windowOfCopy = windowOfCopy.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        ownWindows = ownWindows.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        refusalLogged = refusalLogged.filter { !$0.key.hasPrefix(id + "\u{0}") && !$0.key.hasPrefix(id + ".b.") }
        pointerDown = pointerDown.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        drawnWith = drawnWith.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        if drawnBase.keys.contains(where: { $0 == id || $0.hasPrefix(id + ".b.") }) {
            drawnBase = drawnBase.filter { $0.key != id && !$0.key.hasPrefix(id + ".b.") }
        }
        reads[id] = nil
        derives[id] = nil
        waiting[id] = nil
        // A pane that still shows it keeps its claim on the keyboard for when the Part comes back.
        if focused == id, showing[id] == nil { focused = nil }
        await client.unload(part: id)
        // Gone from the folder: whatever it left running ends with it (docs/36 §7.3), and so does every yes it had,
        // so another mod given the same folder name later starts from the card.
        // Coral's own mod turned off keeps the person's yes for when it is on again; its jobs end all the same. So does
        // one of the person's turned off in Settings › Mods (D3.1), whose folder is still there, and what it kept (its
        // own files, picked folders, start yeses, keys) stays with it.
        if keeps {
            broker?.endJobs(of: id)
        } else {
            broker?.forget(id)
            consent?.forget(id)
        }
        ModActionAsks.shared.forget(id)
        holdsFound.holds = [:]
        feed.forget(id)
        for hook in unloadedHooks { hook(id) }
        if keeps {
            tell(.unloaded(id))
        } else {
            for hook in removedHooks { hook(id) }
            tell(.removed(id))
        }
        tickEvery[id] = nil
        for name in Array(ticks.keys) where owner(name) == id { ticks.removeValue(forKey: name)?.cancel() }
        // The layout may still hold its blocks: they wait for the view to come back.
        for name in blockNames(of: id) { await drop(name) }
    }

    // MARK: A view in the window's blocks (P4.2 L3)

    /// Whose a runner name is: a copy's view, or the name itself. A copy the layouts let go is still told by its
    /// name (`<id>.b.<key>`: a view's id has no dot).
    private func owner(_ name: String) -> String {
        blocks[name]?.id ?? name.range(of: ".b.").map { String(name[..<$0.lowerBound]) } ?? name
    }

    /// What of the runner's places the person's mods and their blocks hold, and what Coral's own pieces hold.
    private var personLoaded: Int {
        good.keys.filter { !RunnerLimits.isOwn($0) }.count + blocksLoaded.filter { !RunnerLimits.isOwn($0) }.count
    }
    /// What one of Coral's own pieces holds of its own places: each has its own (`RunnerLimits.ownPlaces`).
    private func ownLoaded(_ piece: String) -> Int {
        good.keys.filter { RunnerLimits.ownPiece($0) == piece }.count + blocksLoaded.filter { RunnerLimits.ownPiece($0) == piece }.count
    }

    /// Whether a runner name is a block's copy (`<id>.b.<key>`), not a view's own.
    private func blockName(_ name: String) -> Bool { name.contains(".b.") }

    private func blockNames(of id: String) -> [String] {
        blocks.filter { $0.value.id == id }.keys.sorted()
    }

    /// The blocks a window's layout holds, each with what it is for (`holder`: the window; an empty set when it
    /// closes). A copy that no window holds any more, or that is for something else now, ends with its state; the
    /// others go on. A new one starts the first time it shows. Two windows that hold the same block share its copy.
    func holdBlocks(_ places: [PartPlace: JSONValue?], for holder: AnyHashable = "window") {
        held[holder] = places.isEmpty ? nil : places
        var next: [String: (id: String, props: JSONValue)] = [:]
        for key in held.keys.sorted(by: { String(describing: $0) < String(describing: $1) }) {
            for (place, props) in held[key] ?? [:] where place.block != nil { next[place.name] = (place.id, props ?? .object([:])) }
        }
        let gone = blocks.filter { next[$0.key]?.props != $0.value.props }.keys.sorted()
        let new = next.keys.filter { blocks[$0] == nil }.sorted()
        blocks = next
        // The window each block's copy is in (docs/39 section 1.3): this one for what it holds now; one it let go goes
        // to another window that still holds it, or from the map.
        for place in places.keys where place.block != nil { windowOfCopy[place.name] = holder }
        for (name, window) in windowOfCopy where window == holder && blockName(name) && !places.keys.contains(where: { $0.name == name }) {
            windowOfCopy[name] = held.first { $0.value.keys.contains { $0.name == name } }?.key
        }
        // What is gone goes first, so its place in the runner is free for what came.
        defer {
            // A block that showed before the layout said it holds it (the window draws first) starts now.
            for name in new where showing[name] != nil { inLine { await $0.draw(name) } }
        }
        for name in gone {
            // One that is held again with other props starts over under the same name.
            let again = next[name] != nil
            inLine { manager in
                await manager.drop(name)
                if !again {
                    manager.data[name] = nil
                } else if manager.showing[name] != nil {
                    await manager.draw(name)
                }
            }
        }
    }

    /// Views come first in the runner: before a view is tried or loaded, blocks' copies give up the places it needs,
    /// the ones nothing shows first. A block that lost its copy is blank, and its view's log says why.
    private func makeRoom(for id: String) async {
        // Coral's own pieces have places of their own (`RunnerLimits.ownPlaces`): they make no room and take none.
        guard !RunnerLimits.isOwn(id) else { return }
        var over = personLoaded + (good[id] == nil ? 1 : 0) - Self.limit
        guard over > 0 else { return }
        let names = blocksLoaded.filter { !RunnerLimits.isOwn($0) }.sorted { (showing[$0] == nil ? 0 : 1, $0) < (showing[$1] == nil ? 0 : 1, $1) }
        for name in names where over > 0 {
            PartFiles.log("a block of the window stopped: the runner holds \(RunnerLimits.parts) mods and blocks at most, and mods come first\n",
                          for: owner(name), in: folder)
            await drop(name)
            over -= 1
        }
    }

    /// A copy drew: it no longer counts as failing, and its view is no longer "stopped" once none of its copies is.
    private func drewWell(_ name: String, of id: String) {
        failing[id]?.remove(name)
        guard failing[id]?.isEmpty ?? true else { return }
        failing[id] = nil
        if case .stopped = parts[id]?.problem {
            parts[id]?.problem = nil
            writeStatus()
        }
    }

    /// Ends a copy in the runner. What shows it is still counted: it starts again when its view is back.
    private func drop(_ name: String) async {
        tell(.restarted(name))
        blockTrees[name] = nil
        if drawnBase[name] != nil { drawnBase[name] = nil }
        drawnProject[name] = nil
        composedCache[name] = nil
        drawnWith[name] = nil
        pointerDown[name] = nil
        blockDrawn[name] = nil
        let id = owner(name)
        if failing[id]?.contains(name) == true { drewWell(name, of: id) }
        waiting[name] = nil
        if focused == name, showing[name] == nil { focused = nil }
        guard blocksLoaded.remove(name) != nil else { return }
        syncFeeds()
        await client.unload(part: name)
    }

    /// Starts a block's copy from the version of its view that runs. False when the runner didn't take it (it holds
    /// `RunnerLimits.parts` at most): the view's log says so.
    private func startBlock(_ name: String, of id: String) async -> Bool {
        guard let source = good[id] else { return false }
        // The views keep their places, and one stays free for an edit's trial: blocks take what is left. Coral's own
        // pieces' copies use their own places.
        let piece = RunnerLimits.ownPiece(name)
        guard piece.map { ownLoaded($0) < RunnerLimits.ownPlaces - 1 } ?? (personLoaded < Self.limit) else {
            PartFiles.log("a block of the window didn't start: the runner holds \(RunnerLimits.parts) mods and blocks at most\n", for: id, in: folder)
            return false
        }
        let reply = await client.load(part: name, entry: "\(name)/\(source.entryFile)", files: source.modules(as: name))
        guard reply.status == .ok else {
            PartFiles.log("a block of the window didn't start: \(Self.reason(reply, trial: name, id: id))\n", for: id, in: folder)
            return false
        }
        blocksLoaded.insert(name)
        tell(.restarted(name))
        if focused == name { await client.focus(part: name) }
        syncFeeds()
        return true
    }

    /// What a header's, a menu's or a notices' copy last drew for (L8, L11): the tab, or the notice, in the data its
    /// tree was made from. What is on screen names it, so a press counts only while it is still what shows.
    func drawnPaneTab(ofCopy name: String) -> String? { blockDrawn[name] }

    /// What a copy's data was for, as it was sent: a header's tab (`pane.tab`), the opening of a menu (`target.open`,
    /// L11: each right-click, so a tree drawn for the last one is never pressed for this one) or the notice a notices'
    /// copy draws (`notice.id`); nil for any other block.
    private static func paneTab(in sent: String) -> String? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(sent.utf8)), case .object(let data) = value else { return nil }
        for (key, field) in [("pane", "tab"), ("target", "open"), ("notice", "id")] {
            if case .object(let inner)? = data[key], let said = inner[field]?.string { return said }
        }
        return nil
    }

    /// The tree a place draws: the view's own, or its block's copy's.
    func tree(at place: PartPlace) -> PartNode? {
        place.block == nil ? parts[place.id]?.tree : blockTrees[place.name]
    }

    /// A reply's reason, with the name it was tried under never showing. What the Part's own code threw is marked
    /// as the Part's words: it shows under Coral's titles and an agent may read it from `view.error`.
    private static func reason(_ reply: RunnerReply, trial: String, id: String) -> String {
        let text = (reply.error ?? reply.status.rawValue)
            .replacingOccurrences(of: trial + "/", with: id + "/").replacingOccurrences(of: trial, with: id)
        let place = reply.file.flatMap { file in reply.line.map { "\(file):\($0): " } } ?? ""
        return place + (reply.status == .exception ? "Its code said: " + text : text)
    }

    // MARK: Drawing

    /// Draws a view's own copy, or one of its blocks' (`name`: `PartPlace.name`).
    private func draw(_ name: String) async {
        let id = owner(name)
        // A mod with no view (SW) draws nothing.
        guard let source = good[id], source.hasView else { return }
        let isBlock = name != id
        if isBlock, !blocksLoaded.contains(name) {
            guard blocks[name] != nil, await startBlock(name, of: id) else { return }
        }
        let base = data[name]
        let herdr = isHerdrMod(id)
        if herdr, clock.needsStart(name) { await startHerdr(name, of: id) }
        let sent = composed(name)
        drawnWith[name] = sent
        switch await client.render(part: name, data: sent) {
        case .superseded:
            break
        case .tree(let drawn, let took, let log):
            guard good[id] != nil else { return }
            let tree = PartLimits.held(drawn)
            drawCount[name, default: 0] += 1
            if herdr { clock.said(name, wake: await client.takeWake(name), took: took) }
            if let log { PartFiles.log(log, for: id, in: folder, console: true) }
            guard !isBlock else {
                // A copy the layout let go while it drew leaves nothing behind.
                if blocks[name] != nil {
                    if Self.keepsBase(name) { drawnBase[name] = base }
                    blockTrees[name] = tree
                    drawnProject[name] = projectOf[name]
                    blockDrawn[name] = Self.paneTab(in: sent)
                    drewWell(name, of: id)
                }
                return
            }
            // Before the tree, which is what a view watches: whoever looks then finds both.
            if Self.keepsBase(id) { drawnBase[id] = base }
            parts[id]?.tree = tree
            drawnProject[name] = projectOf[name]
            drewWell(id, of: id)
            let undrawn = PartNotes.undrawn(tree)
            if notes[id] != undrawn {
                notes[id] = undrawn
                PartFiles.log(lines: undrawn, for: id, in: folder)
            }
        case .failed(let reply, _):
            // A copy that failed is the view's failing: said where the view's own is.
            stopped(id, reply, as: name)
        }
    }

    /// herdr's `init` before the copy's first draw (S4): an event Coral sends, with the data the draw will have, so what
    /// it writes is stored and what it runs is held as a timer's (no press). One that throws stops the copy as a draw
    /// does; the draw that follows makes it again.
    private func startHerdr(_ name: String, of id: String) async {
        let reply = await client.event(part: name, .named(HerdrClock.startEvent), payload: "null", data: composed(name))
        if let log = reply.log { PartFiles.log(log, for: id, in: folder, console: true) }
        switch reply.status {
        case .ok:
            applyEffects(startEffects(reply.effects, copy: name, of: id), of: id, copy: name, event: HerdrClock.startEvent, activation: nil, at: nil)
            clock.said(name, wake: reply.wake, took: reply.ms ?? 0)
        // Not taken (the runner was reloading it): tried again at the next draw.
        case .refused, .unknownPart: clock.forget(name)
        default: stopped(id, reply, as: name)
        }
    }

    /// What of `init`'s acts goes on: all of them while the copy runs on its own; before (drawn at load, hidden, no yes
    /// yet, the Mac asleep) only its own storage and its commands, which wait for it to show (`ModExec`). A notice,
    /// a badge or a write is never made by a mod nobody sees (security review).
    nonisolated static let quietAtStart: Set<String> = ["store.set", "store.remove", "shared.set", "herdr.exec"]

    private func startEffects(_ json: String?, copy name: String, of id: String) -> String? {
        guard let json, !runsOnItsOwn(name),
              case .array(let all)? = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return json }
        let kept = all.filter { $0["kind"]?.string.map(Self.quietAtStart.contains) == true }
        if kept.count < all.count {
            PartFiles.log("init: \(all.count - kept.count) of what it asked for was not done: it does that only once on screen\n", for: id, in: folder)
        }
        return String(decoding: RunnerCoding.encode(JSONValue.array(kept)), as: UTF8.self)
    }

    private func stopped(_ id: String, _ reply: RunnerReply, as name: String? = nil) {
        // The runner started the copy over (or turned it off): what it asked for before is gone.
        tell(.restarted(name ?? id))
        guard parts[id] != nil else { return }
        // An edit that didn't load is the more useful thing to say.
        if case .edit = parts[id]?.problem { return }
        failing[id, default: []].insert(name ?? id)
        parts[id]?.problem = .stopped(Self.reason(reply, trial: name ?? id + Self.trial, id: id))
        if let log = reply.log { PartFiles.log(log, for: id, in: folder, console: true) }
        writeStatus()
    }

    /// What a Part's `view()` gets from the pane that shows it (§12.1's free data, a first cut): `{ project,
    /// agents, theme }`. The Part is drawn again when it changes. One Part has one data: shown in two tabs, it
    /// reads the tab that said so last.
    func setData(_ value: JSONValue, for id: String, project: String? = nil) { setData(value, at: PartPlace(id: id), project: project) }

    /// Whether the tree a place of one of Coral's own pieces shows was drawn from `value` (as `setData` takes it), so
    /// it shows what that data says (P4.6: Coral's own list is shown from its file only once it is). False for any
    /// other view: only Coral's own pieces' data, and their edited copies' (P4.6 c), is kept for this.
    func drew(_ place: PartPlace, with value: JSONValue) -> Bool {
        // As values: the encoder writes an object's keys in no fixed order.
        guard let base = drawnBase[place.name], let drawn = try? JSONDecoder().decode(JSONValue.self, from: Data(base.utf8)) else { return false }
        return drawn == value
    }

    /// The same for one place: a block's copy has its own data, with what the block is for in `props`.
    /// `project`: the id of the project the place shows, where its powers run (P2.4).
    func setData(_ value: JSONValue, at place: PartPlace, project: String? = nil) {
        let name = place.name
        if let project, projectOf[name] != project {
            projectOf[name] = project
            checkConsent(name)
            syncFeeds()
        }
        guard let json = String(data: RunnerCoding.encode(value), encoding: .utf8), json != data[name] else { return }
        data[name] = json
        if showing[name] != nil, good[place.id] != nil { inLine { await $0.draw(name) } }
    }

    func appeared(_ id: String, window: AnyHashable? = nil) { appeared(PartPlace(id: id), window: window) }

    /// `window`: the window the surface is in (`ObjectIdentifier` of its `WorkspaceUI`), when the surface knows it; a
    /// block's copy is told by `holdBlocks` instead (docs/39 section 1.3).
    func appeared(_ place: PartPlace, window: AnyHashable? = nil) {
        let name = place.name
        if let window {
            ownWindows[name, default: [:]][window, default: 0] += 1
            windowOfCopy[name] = window
        }
        showing[name, default: 0] += 1
        if good[place.id] != nil { inLine { await $0.draw(name) } }
        checkConsent(name)
        syncFeeds()
    }

    // MARK: Consent (P2.5)

    /// The manifest of the version of a mod that runs now: what the consent card's yes is checked against.
    func manifest(of id: String) -> PartManifest? { good[id]?.manifest }

    /// A copy shows in a project: the card asks there when the mod has powers and no yes there yet. Only a copy
    /// being shown starts this; nothing the mod sends does. `project`: the surface's own project when it knows it (a
    /// pane in a window behind is asked about its own project, not the front window's); else the copy's last.
    private func checkConsent(_ name: String, project: String? = nil) {
        guard let consent, project != nil || showing[name] != nil, let manifest = good[owner(name)]?.manifest,
              manifest.asksConsent, let projectID = project ?? projectOf[name],
              let folder = projectFolder?(projectID), let real = RealPath.of(folder) else { return }
        if realFolders[projectID] != real { realFolders[projectID] = real }
        consent.shown(manifest, project: real)
    }

    /// A surface of the copy came on screen, or its project changed (`PartSurface`).
    func surfaceShown(_ name: String, project: String?) { checkConsent(name, project: project) }

    /// What a copy is in a project (the surface's own, else the copy's last): `off` and `cantRun` draw a plain line in
    /// its place (`PartSurface`). Reads only what is kept here: no path is resolved while drawing.
    func gate(of name: String, project: String? = nil) -> ModConsent.Gate {
        guard let consent, let manifest = good[owner(name)]?.manifest, manifest.asksConsent,
              let projectID = project ?? projectOf[name], let real = realFolders[projectID] else { return .open }
        return consent.gate(mod: manifest.id, realProject: real)
    }

    /// The plain line's Ask again: the person asked, so the card comes.
    func askAgain(_ name: String, project: String? = nil) {
        guard let consent, let manifest = good[owner(name)]?.manifest, let projectID = project ?? projectOf[name],
              let folder = projectFolder?(projectID) else { return }
        consent.askAgain(manifest, project: folder)
    }

    func disappeared(_ id: String, window: AnyHashable? = nil) { disappeared(PartPlace(id: id), window: window) }

    /// `window`: the one `appeared` was told. When no surface there shows the copy any more, the copy is another
    /// window's that still shows it, or no window's (docs/39 section 1.3).
    func disappeared(_ place: PartPlace, window: AnyHashable? = nil) {
        let name = place.name
        if let window, let count = ownWindows[name]?[window] {
            ownWindows[name]?[window] = count > 1 ? count - 1 : nil
            if ownWindows[name]?.isEmpty == true { ownWindows[name] = nil }
            if count == 1, windowOfCopy[name] == window { windowOfCopy[name] = ownWindows[name]?.keys.first }
        }
        showing[name] = (showing[name] ?? 1) > 1 ? showing[name]! - 1 : nil
        // Gone from every surface: what its surface said of itself (its size, its tab) goes with it.
        if showing[name] == nil { workspace?.forget(name) }
        // Another pane of the same Part may be the one with the keyboard.
        if focused == name, showing[name] == nil { focus(name, false) }
        // Off screen, its data runs nothing.
        syncFeeds()
    }

    // MARK: What a person does in a Part

    func host(for id: String, project: String? = nil, tab: String? = nil) -> PartHost { host(at: PartPlace(id: id), project: project, tab: tab) }

    /// A picture of a view's `assets/`, as the view itself draws it: what a layout paints with when it names one
    /// (L6). Nil until the view has loaded.
    func picture(_ path: String, of id: String) -> PartPicture? {
        // What tells the window to look again: the view loading, or loading anew.
        _ = parts[id]?.loadedAt
        return pictures[id]?[path]
    }

    /// What a place's drawing sends back: its own copy gets it.
    /// `project`: the id of the project the surface shows, when it knows it: its consent gate and check are for that
    /// project (P2.5).
    /// `window`: the window the surface is in (`ObjectIdentifier` of its `WorkspaceUI`), when it knows it: a press there
    /// counts only while the copy is that window's (docs/39 section 1.3).
    /// `tab`: the tab a pane or a header sits on, for the copy's `here` (docs/39 section 2.1); nil anywhere else.
    func host(at place: PartPlace, project: String? = nil, window: AnyHashable? = nil, tab: String? = nil) -> PartHost {
        let name = place.name, id = place.id
        return PartHost(send: { [weak self] in self?.receive($0, from: name, surface: project, window: window) },
                        activate: { [weak self] in self?.receive($0, from: name, surface: project, window: window, activation: $1) },
                        // An https address is a picture from a declared domain (K11), fetched by Coral for this project.
                        picture: { [weak self] src in
                            guard let self else { return nil }
                            if src.hasPrefix("https://") { return ModNet.of(self)?.picture(src, mod: id, project: project) }
                            return self.pictures[id]?[src]
                        },
                        gate: { [weak self] in self?.gate(of: name, project: project) ?? .open },
                        askAgain: { [weak self] in self?.askAgain(name, project: project) },
                        project: project,
                        shown: { [weak self] in self?.surfaceShown(name, project: project) },
                        holdsFocus: { [weak self] in self?.focused == name },
                        modName: ModFiles.displayName(good[id]?.manifest.name ?? id),
                        dropFiles: { [weak self] urls, handler, payload in
                            guard let self, let files = ModFiles.of(self) else { return false }
                            return files.drop(urls, copy: name, handler: handler, payload: payload, surface: project, window: window)
                        },
                        dragFile: { [weak self] path, starting in self.flatMap(ModFiles.of)?.dragURL(path, copy: name, starting: starting) },
                        tab: tab,
                        resized: { [weak self] size in self?.surfaceSized?(name, size, tab) },
                        draws: { [weak self] in self?.drawCount[name] },
                        said: { [weak self] in self?.refusedSaid[id] })
    }

    /// `name`: the copy in the runner (`PartPlace.name`), a view's own or one of its blocks'. `surface` and `window`:
    /// the project and the window of the surface it came from, when that surface knows them. `activation`: how a
    /// person caused it, as the view that took it declared (docs/39 section 1.2); nil for anything else.
    func receive(_ signal: PartSignal, from name: String, surface: String? = nil, window: AnyHashable? = nil,
                 activation: ModActivation? = nil) {
        let id = owner(name)
        guard good[id] != nil, name == id || blocksLoaded.contains(name) else { return }
        // Where it was pressed, as it was then: an act it causes counts only while that still holds (`pressed`).
        let at = Pressed(drawnFor: drawnProject[name], surface: surface, window: window)
        let grant = activation.map(ModActivationGrant.init)
        switch signal {
        case .event(let event, let payload):
            // `tick` is Coral's own clock (`every`), and `herdr.*` a herdr mod's (S4): nothing a person presses is taken
            // for either.
            guard event != Self.tickEvent, !HerdrClock.isOwnEvent(event) else {
                PartFiles.log("an event named \(PartFinding.plain(event, limit: 64)) was not sent: it is Coral's clock; name the handler something else\n",
                              for: id, in: folder)
                return
            }
            send(name, .named(event), payload, activation: grant, at: at)
        case .key(let key, let modifiers):
            guard focused == name else { return }
            send(name, .key, .object(["key": .string(key), "modifiers": .array(modifiers.map(JSONValue.string))]), activation: grant, at: at)
        case .pointer(_, let kind, _, _):
            // Moves are spaced 16 ms apart, the latest winning; a press and a release always go.
            guard kind == .move || kind == .drag else {
                pointerWaiting[name] = nil
                return sendPointer(name, signal, at: at)
            }
            let since = pointerSent[name].map { ContinuousClock.now - $0 } ?? .seconds(1)
            if since >= .milliseconds(16), pointerWaiting[name] == nil { return sendPointer(name, signal, at: at) }
            let waits = pointerWaiting[name] != nil
            pointerWaiting[name] = signal
            guard !waits else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(16) - since)
                if let latest = pointerWaiting.removeValue(forKey: name) { sendPointer(name, latest, at: at) }
            }
        case .focus(let has):
            focus(name, has)
        case .action(let action):
            // The four that show, hide and turn pieces of the layout need nothing granted, nor do a header's own for
            // the tab it sits on (L8); the window runs them.
            if runsAction?(action, id, name) == true { return }
            if usePower(action, of: id, copy: name, surface: surface) { return }
            // Coral's named actions a view may run (docs/39 section 3, Lane B): held to the same rules as `run(…)`.
            if let manifest = good[id]?.manifest {
                let effect = ModEffect(kind: "run", args: ["name": .string(action.action), "args": .object(action.args)])
                let context = effectContext(of: id, copy: name, event: "action", activation: grant, at: at, manifest: manifest)
                if let refusal = admit(effect, context) {
                    logRefusals([(kind: "action " + PartFinding.plain(action.action, limit: 40), reason: refusal)], of: id, copy: name)
                } else if ModWindowActions.run(action, context: context) {
                    return
                }
            }
            PartFiles.log("action \(action.action) was not run: this build runs only \(LayoutClicks.Change.actions.joined(separator: ", ")), and from a pane's header \(PaneHeaderAction.actions.joined(separator: ", "))\n",
                          for: id, in: folder)
        }
    }

    /// A power a view's button asked for, handed to the broker, which checks it against the person's yes and the
    /// manifest and logs it. What it refused goes to the view's `.log`. False for an action that is no power.
    private func usePower(_ action: PartAction, of id: String, copy name: String, surface: String? = nil) -> Bool {
        guard Self.powerActions.contains(action.action) else { return false }
        // What was pressed was drawn for one project: a power runs only there, and only while the copy is still
        // that project's (a copy shown in two windows draws for whichever showed it last).
        if let drawn = drawnProject[name], drawn != projectOf[name] || (surface != nil && surface != drawn) {
            PartFiles.log("\(action.action) was not run: what was pressed was drawn for another project; it draws again for this one\n", for: id, in: folder)
            return true
        }
        if action.action == "data.refresh" {
            refreshData(action, of: id, copy: name)
            return true
        }
        // The project of the pane the button was pressed in, never just the one in front.
        guard let broker, let manifest = good[id]?.manifest, let projectID = projectOf[name],
              let project = projectFolder?(projectID) else {
            PartFiles.log("\(action.action) was not run: the pane shows no project with a folder\n", for: id, in: folder)
            return true
        }
        let folder = self.folder
        if action.action == "file.open" {
            if case .failure(let refusal) = broker.open(action.args["path"]?.string ?? "", for: manifest, project: project) {
                PartFiles.log("file.open was refused: \(refusal.reason)\n", for: id, in: folder)
            }
            return true
        }
        guard let request = CommandRequest(action.args) else {
            PartFiles.log("command.run was refused: it needs args.run, the command's words\n", for: id, in: folder)
            return true
        }
        // `onResult`: an event of the view's own that gets how the run went (P2.8), as data.
        var onResult = action.args["onResult"]?.string
        if let given = onResult, !Self.isEventName(given) {
            PartFiles.log("command.run: onResult is an event name of 1 to 64 characters, not key or pointer\n", for: id, in: folder)
            onResult = nil
        }
        let pressedIn = projectOf[name], pressedOn = generation[id]
        Task {
            let result = await broker.run(request, for: manifest, project: project)
            if case .failure(let refusal) = result {
                PartFiles.log("command.run was refused: \(refusal.reason)\n", for: id, in: folder)
            }
            guard let onResult else { return }
            // Only to the copy that was pressed, as it was: not after a new version loaded, nor once it shows another
            // project.
            guard self.generation[id] == pressedOn, self.projectOf[name] == pressedIn, self.good[id] != nil else {
                PartFiles.log("command.run: its result was not handed back: the view changed or shows another project since the press\n", for: id, in: folder)
                return
            }
            // A login in a URL (`https://user:token@host`, a remote's) never reaches a mod (O1.6b), as on herdr's path.
            self.send(name, .named(onResult), ModExec.masked(Self.resultPayload(result)))
        }
        return true
    }

    /// The actions that use a power. A key never sends one (`PartReorder`, a sheet's Return).
    nonisolated static let powerActions: Set<String> = ["command.run", "file.open", "data.refresh"]
    /// Coral's own clock event (`export const every`).
    nonisolated static let tickEvent = "tick"

    /// What `onResult` gets: `{ ok, code, stdout, stderr, truncated }` for a run that ended, `{ ok, job }` or
    /// `{ ok, tab }` for the others, `{ ok: false, error }` for a refusal. Text only, capped, never run.
    nonisolated static func resultPayload(_ result: Result<CommandReply, BrokerRefusal>) -> JSONValue {
        switch result {
        case .success(.output(let stdout, let stderr, let code, let cut)):
            return .object(["ok": .bool(code == 0), "code": .number(Double(code)),
                            "stdout": .string(String(decoding: stdout.prefix(resultBytes), as: UTF8.self)),
                            "stderr": .string(String(decoding: stderr.prefix(resultErrorBytes), as: UTF8.self)),
                            "truncated": .bool(cut || stdout.count > resultBytes || stderr.count > resultErrorBytes)])
        case .success(.job): return .object(["ok": .bool(true), "job": .bool(true)])
        case .success(.tab): return .object(["ok": .bool(true), "tab": .bool(true)])
        case .failure(let refusal): return .object(["ok": .bool(false), "error": .string(PartFinding.plain(refusal.reason, limit: 300))])
        }
    }

    /// What of a run's output `onResult` hands back: an event's values are at most 256 KB in all.
    nonisolated static let resultBytes = 64 * 1024
    nonisolated static let resultErrorBytes = 4 * 1024

    nonisolated static func isEventName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64 && name != "key" && name != "pointer" && name != tickEvent && !HerdrClock.isOwnEvent(name)
    }

    // MARK: The lanes' seams (docs/39 section 10.2)

    /// Hands every act of `kind` a mod asks for (`HostActs.kinds`) to `handler`, which decides and logs what it did.
    /// One handler a kind; a later one replaces it. A kind no lane handles is refused and written to the mod's `.log`.
    func handle(_ kind: String, with handler: @escaping ModEffectHandler) {
        precondition(HostActs.kinds[kind] != nil, "\(kind) is not an act coral/host queues")
        effectHandlers[kind] = handler
    }

    /// Adds `provider`'s keys to every copy's data from the next draw on (docs/39 section 10.2).
    func provide(_ provider: ModDataProvider) {
        dataProviders.append(provider)
    }

    /// Calls `hook` with a mod's id when the mod is removed from the folder (not when it is turned off or its yes is
    /// taken back), so what a lane keeps for it in memory goes with it.
    /// Put away, for good or while it is off: the hook ends what shows and runs for the mod, never what it kept.
    func whenUnloaded(_ hook: @escaping @MainActor (String) -> Void) {
        unloadedHooks.append(hook)
    }

    /// A mod removed from Settings › Mods whose folder went to the Trash while it was off (no scan puts it away):
    /// everything kept for it is forgotten, as the scan does for a folder that went.
    func forget(_ id: String) {
        guard ModsList.isPersons(id) else { return }
        broker?.forget(id)
        consent?.forget(id)
        ModActionAsks.shared.forget(id)
        feed.forget(id)
        for hook in unloadedHooks { hook(id) }
        for hook in removedHooks { hook(id) }
        tell(.removed(id))
    }

    /// Removed for good (its folder gone): the hook forgets what the mod kept. `whenUnloaded` hooks run first.
    func whenRemoved(_ hook: @escaping @MainActor (String) -> Void) {
        removedHooks.append(hook)
    }

    /// Calls `hook` each time what may run was worked out again (a yes, Don't allow, a pause, a new version, a copy shown
    /// or hidden), so a lane can drop what no longer holds.
    func whenSynced(_ hook: @escaping @MainActor () -> Void) {
        syncedHooks.append(hook)
    }

    /// Calls `hook` with a mod's id when the person took back a yes that let it read what a project shows (a screens
    /// grant, docs/39 section 7.2): what it kept and shared is forgotten, since it may hold what it read.
    func whenYesTakenBack(_ hook: @escaping @MainActor (String) -> Void) {
        yesTakenBackHooks.append(hook)
    }

    /// Tells every `whenYesTakenBack` hook (Lane F's feed calls it).
    func yesTakenBack(_ mod: String) {
        for hook in yesTakenBackHooks { hook(mod) }
    }

    /// Calls `hook` on each `data.refresh` a view asks for (docs/39 section 7.1: `{ key: "screens" }`), after the
    /// press's checks: a lane's own entries read again now. True when it took the key; a key no hook takes goes to the
    /// view's runs.
    func whenRefreshed(_ hook: @escaping @MainActor (_ mod: String, _ copy: String, _ key: String?) -> Bool) {
        refreshHooks.append(hook)
    }

    /// Whether the version of a mod that runs came from the app's bundle (`BundledMods`): set only by Coral's code.
    func isBundled(_ id: String) -> Bool { good[id]?.bundled == true }

    /// The person's mods that are off (`ModSwitch`); tests say their own.
    @ObservationIgnored var offMods: @MainActor () -> Set<String> = { ModSwitch.off }

    /// Whether the mod may use what the card names in the project (by its id): one that asks for nothing always may;
    /// one that asks needs its yes there, not paused, not Don't allow. Reads the grant: not for every draw.
    func hasYes(_ mod: String, project projectID: String?) -> Bool {
        guard let manifest = good[mod]?.manifest else { return false }
        guard manifest.asksConsent else { return true }
        guard let projectID, let broker, !broker.paused.contains(mod),
              let real = realFolders[projectID] ?? projectFolder?(projectID).flatMap(RealPath.of) else { return false }
        if let consent, consent.gate(mod: mod, realProject: real) != .open { return false }
        return broker.validGrant(manifest, project: real) != nil
    }

    /// The launch's first scan: what is kept for a mod whose folder is gone (grants, consent, kept values, picked
    /// folders) is forgotten as if it was removed while Coral ran, so a new mod given the same folder name later starts
    /// from nothing. Only when the mods folder could be listed.
    private func forgetMissing(_ ids: [String]) {
        guard forgetsMissingMods, let broker, PartFiles.modsFolderOpens(in: folder), let known = broker.store.modsWithData() else { return }
        // Coral's own marks are kept under names no mod can have (`*added-by-a-view`, `*when-added`): never a mod gone.
        for mod in known.subtracting(ids).sorted() where !mod.hasPrefix("*") {
            broker.forget(mod)
            consent?.forget(mod)
            for hook in unloadedHooks { hook(mod) }
            for hook in removedHooks { hook(mod) }
            tell(.removed(mod))
        }
    }

    /// What happens to copies, for a lane that keeps something per copy (Lane E's watches): `synced` whenever what
    /// shows, where, or with which yes may have changed (`syncFeeds`); `restarted` when a copy's runtime starts over (a
    /// new version, a block started or dropped, a failure), so what it asked for before is gone; `removed` when a
    /// mod is gone.
    enum CopyChange: Equatable {
        case synced
        case restarted(String)
        case removed(String)
        /// Put away while its folder stays (off): what runs for it ends, what it kept stays.
        case unloaded(String)
    }

    func observeCopies(_ handler: @escaping @MainActor (CopyChange) -> Void) {
        copyObservers.append(handler)
    }

    private func tell(_ change: CopyChange) {
        for observer in copyObservers { observer(change) }
    }

    /// A provider's values may have changed: the copies on screen among `copies` (all of them when nil) whose data
    /// is different now are drawn again; the others are not.
    func providedDataChanged(copies: Set<String>? = nil) {
        for name in showing.keys.sorted() where copies?.contains(name) ?? true {
            let id = owner(name)
            guard good[id] != nil, name == id || blocksLoaded.contains(name), composed(name) != drawnWith[name] else { continue }
            inLine { await $0.draw(name) }
        }
    }

    /// What a mod's `.log` says when a version of it loads: its version and how many `data` entries its view has.
    /// The run entries counted are the ones that run: dropped as the feed drops them (`ModData`).
    static func loadedLine(_ manifest: PartManifest, _ reads: ModData.Read) -> String {
        let running = ModData.withoutJobClash(reads.runs).runs.filter { (try? ModData.entry($0, in: manifest.powers).get()) != nil }
        let entries = running.count + reads.subscribes.count + reads.others.count
        return "loaded v\(manifest.version) · \(entries) data \(entries == 1 ? "entry" : "entries")"
    }

    /// The window that holds a copy's surface, by the copy's name (`ObjectIdentifier` of the window's
    /// `WorkspaceUI`): the one that said so last. Nil when none did.
    func window(ofCopy name: String) -> AnyHashable? { windowOfCopy[name] }
    /// The project a copy's powers run in now (K9: a notice or badge goes when it changes).
    func project(ofCopy name: String) -> String? { projectOf[name] }
    /// Which load of a mod runs now: a new version, a reload or a removal changes it (K9: an old notice's click).
    func loadGeneration(of mod: String) -> Int? { good[mod] == nil ? nil : generation[mod] }

    /// A copy as a provider or a handler sees it; nil while its mod has no version that runs.
    func modCopy(_ name: String) -> ModCopy? {
        let id = owner(name)
        guard let manifest = good[id]?.manifest else { return nil }
        let block = name.hasPrefix(id + ".b.") ? String(name.dropFirst(id.count + 3)) : nil
        return ModCopy(name: name, mod: id, block: block, project: projectOf[name], window: windowOfCopy[name],
                       read: reads[id] ?? ModData.Read(), manifest: manifest)
    }

    /// Every copy on screen now, by name.
    var shownCopies: [String] { showing.keys.filter { name in good[owner(name)] != nil && (name == owner(name) || blocksLoaded.contains(name)) }.sorted() }

    /// A mod's key command (docs/39 section 5, Lane D): `onEvent("command", { name })` to each of its copies on screen,
    /// as a person's activation; with `window`, only to the copies that window holds. Nothing is sent when none shows.
    func sendCommand(_ command: String, of mod: String, window: AnyHashable? = nil) {
        for name in shownCopies where owner(name) == mod && (window == nil || windowOfCopy[name] == window) {
            send(name, .named("command"), .object(["name": .string(command)]), activation: ModActivationGrant(.command))
        }
    }

    /// A click on a notice a copy posted (K9, docs/39 section 11): `onEvent(event, { id })` to that copy, with a notice's
    /// activation (no power, nothing that opens or moves), only while it still shows the project it posted from. False
    /// when it went nowhere.
    func sendNoticeEvent(_ event: String, id: String, to copy: String, project: String?) -> Bool {
        guard Self.isEventName(event), shownCopies.contains(copy), projectOf[copy] == project else { return false }
        send(copy, .named(event), .object(["id": .string(id)]), activation: ModActivationGrant(.notice))
        return true
    }

    /// A click on a notice whose `action` names one of Coral's actions (herdr's `notify({ action })`): the same `run` a
    /// view's code asks for, under a notice's activation (nothing that opens, moves or uses a power), with every rule
    /// of K3 (`dispatch`). Only while the copy still shows the project it posted from, in the window it posted to.
    @discardableResult
    func runNoticeAction(_ name: String, args: [String: JSONValue], copy: String, project: String?, window: AnyHashable?) -> ModEffectOutcome {
        let id = owner(copy)
        guard shownCopies.contains(copy), projectOf[copy] == project, let manifest = good[id]?.manifest else {
            return .refused("the mod that posted it isn't on screen in that project now")
        }
        let effect = ModEffect(kind: "run", args: ["name": .string(name), "args": .object(args), "onResult": .null])
        let context = effectContext(of: id, copy: copy, event: "notice", activation: ModActivationGrant(.notice),
                                    at: Pressed(drawnFor: .some(project), surface: project, window: window), manifest: manifest)
        return dispatch([effect], context).first ?? .refused("nothing ran")
    }

    /// What one event's reply asked for, decided on in order (`dispatch`).
    /// Where a person's event was pressed, as it was when it was: the project the tree was drawn for, and the surface's
    /// own project and window (docs/39 sections 1.3, 2.1). An act it causes counts only while all still agree.
    struct Pressed {
        let drawnFor: String??
        let surface: String?
        let window: AnyHashable?
    }

    /// The context an act of `name` is decided in: its activation, where it was pressed and whether that still holds.
    private func effectContext(of id: String, copy name: String, event: String, activation: ModActivationGrant?, at: Pressed?,
                               manifest: PartManifest) -> ModEffectContext {
        let project = projectOf[name], version = generation[id]
        var stale = false
        if let at {
            // Drawn for another project than the copy's now, or pressed on a surface of another project or window.
            if case .some(let drawn) = at.drawnFor {
                stale = drawn != project || (at.surface != nil && at.surface != drawn)
            } else if let surface = at.surface {
                stale = surface != project
            }
            if let window = at.window, let holds = windowOfCopy[name], window != holds { stale = true }
        }
        return ModEffectContext(
            mod: id, copy: name, event: event, activation: activation, project: project, window: windowOfCopy[name], manifest: manifest,
            stale: stale,
            answer: { [weak self] answer, payload in
                guard let self, Self.isEventName(answer), self.generation[id] == version, self.projectOf[name] == project, self.good[id] != nil,
                      name == id || self.blocksLoaded.contains(name) else { return false }
                self.send(name, .named(answer), payload)
                return true
            },
            holds: { [weak self] in
                guard let self else { return false }
                return self.generation[id] == version && self.projectOf[name] == project && self.good[id] != nil
                    && (name == id || self.blocksLoaded.contains(name))
            })
    }

    /// Whether what runs of this mod is a herdr mod's: the entry Coral wrote for it, as Coral writes it (P8.9).
    func isHerdrMod(_ id: String) -> Bool { good[id]?.files[PartSource.entry] == HerdrMod.entry }

    /// What one event's reply asked for, decided on in order (`dispatch`).
    private func applyEffects(_ json: String?, of id: String, copy name: String, event: String, activation: ModActivationGrant?,
                              at: Pressed?) {
        guard let json else { return }
        let effects: [ModEffect]
        switch ModEffect.read(json) {
        case .failure(let failure):
            logRefusals([("coral/host", "\(failure.reason); none of it was done")], of: id, copy: name)
            return
        case .success(let read): effects = read
        }
        guard !effects.isEmpty, let manifest = good[id]?.manifest else { return }
        dispatch(effects, effectContext(of: id, copy: name, event: event, activation: activation, at: at, manifest: manifest))
    }

    /// Why `effect` may not run in `context`, before any handler sees it; nil when it may. Its values must be its
    /// kind's (`ModEffectShape`). One that needs a person (`ModActivationRules`) needs an activation of a kind that may
    /// do it, pressed where the copy still is, with room left in that activation's budget, which it then takes.
    func admit(_ effect: ModEffect, _ context: ModEffectContext) -> String? {
        if let problem = ModEffectShape.problem(effect) { return problem }
        guard let allowed = ModActivationRules.allowed(effect) else { return nil }
        guard let grant = context.activation else {
            return "only a press, a menu item, a key or a command may do it, and \(PartFinding.plain(context.event, limit: 64)) is none"
        }
        guard allowed.contains(grant.kind) else {
            return "only a press, a menu item, a command or a pointer down may do it, not a \(grant.kind.rawValue)"
        }
        guard !context.stale else { return "what was pressed was drawn for another project or window; it draws again for this one" }
        // A key command's acts are decided when its reply comes: a card, a sheet or secure input up by then holds them.
        if grant.kind == .command, let held = commandHeld?(context) { return held }
        if let over = grant.take(ModActivationRules.costs(effect)) {
            return "one press does at most \(ModActivationRules.caps[over] ?? 0) \(over)"
        }
        return nil
    }

    /// Hands each act to its kind's handler, in order. Refused before any handler sees it: what `admit` refuses, and
    /// a kind no lane handles yet. A refusal stops the rest of that kind in the event. Refusals go to the mod's `.log`
    /// (`logRefusals`). For tests: what became of each.
    @discardableResult
    func dispatch(_ effects: [ModEffect], _ context: ModEffectContext) -> [ModEffectOutcome] {
        var stopped: Set<String> = []
        var refused: [(kind: String, reason: String)] = []
        let outcomes = effects.map { effect -> ModEffectOutcome in
            let outcome: ModEffectOutcome
            if stopped.contains(effect.kind) {
                outcome = .refused("an earlier one in the same event was refused")
            } else if let refusal = admit(effect, context) {
                outcome = .refused(refusal)
            } else if let handler = effectHandlers[effect.kind] {
                outcome = handler(effect, context)
            } else {
                outcome = .refused("not in this build yet")
            }
            if case .refused(let reason) = outcome {
                stopped.insert(effect.kind)
                refused.append((effect.kind, reason))
            }
            return outcome
        }
        logRefusals(refused, of: context.mod, copy: context.copy)
        return outcomes
    }

    /// The last time each copy's refusal of a kind, for a reason, was written, and how many like it were held back
    /// since: one line per copy, kind and reason every `refusalSpacing`, so a mod refused on every tick or pointer move
    /// never fills or starts over its `.log`.
    /// The version each mod's `.log` last said was loaded (`loadedLine`).
    @ObservationIgnored private var loadedMarked: [String: PartVersion] = [:]
    @ObservationIgnored private var refusalLogged: [String: (at: ContinuousClock.Instant, held: Int)] = [:]
    nonisolated static let refusalSpacing = Duration.seconds(10)

    private func logRefusals(_ refused: [(kind: String, reason: String)], of id: String, copy name: String) {
        guard !refused.isEmpty else { return }
        let now = ContinuousClock.now
        var lines: [String] = []
        for (kind, reason) in refused {
            let key = name + "\u{0}" + kind + "\u{0}" + reason
            if let last = refusalLogged[key], now - last.at < Self.refusalSpacing {
                refusalLogged[key] = (last.at, last.held + 1)
                continue
            }
            let held = refusalLogged[key]?.held ?? 0
            refusalLogged[key] = (now, 0)
            lines.append("\(PartFinding.plain(kind, limit: 32)) was not done: \(reason)" + (held > 0 ? " (and \(held) more like it before)" : ""))
        }
        if refusalLogged.count > 512 { refusalLogged = refusalLogged.filter { now - $0.value.at < Self.refusalSpacing } }
        PartFiles.log(lines: lines, for: id, in: folder)
    }

    // MARK: Live data (P2.8)

    /// What a copy is drawn with: the pane's data, and beside it what the view's `data` runs gave in that copy's
    /// project (or the placeholders, before a project or a run).
    /// Every view gets `runs`, `{}` when its data runs nothing. Kept per copy: drawn again with the same pane data,
    /// project and feed values (a tick, an event), nothing is decoded or encoded again.
    /// `caching`: false for an edit's trial, which draws before its version's `data` is read, so nothing it composes
    /// stands for the version that loads.
    private func composed(_ name: String, caching: Bool = true) -> String {
        let base = data[name] ?? Self.promisedData[owner(name)] ?? Self.noData
        let id = owner(name)
        let project = projectOf[name]
        let target = project.map { ModDataFeed.Target(mod: id, project: $0) }
        let version = feed.hasRuns(id) ? target.map { feed.versions[$0] ?? 0 } ?? -1 : -2
        // What the lanes' providers give this copy (docs/39 section 10.2), each with its own version; nothing of theirs
        // for a copy that is off or can't run in its project.
        let shown = self.gate(of: name)
        let off = shown == .off || { if case .cantRun = shown { true } else { false } }()
        let copy = dataProviders.isEmpty || off ? nil : modCopy(name)
        let provided = copy.map { copy in dataProviders.map { $0.version(copy) } } ?? []
        // The version that runs, whose `data` export says what may be filled.
        let loaded = generation[id] ?? 0
        if caching, let cached = composedCache[name], cached.base == base, cached.project == project, cached.version == version,
           cached.provided == provided, cached.loaded == loaded { return cached.json }
        let values = feed.hasRuns(id) ? (target.map(feed.values) ?? feed.placeholders(id)) : [ModData.statusKey: .object([:])]
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(base.utf8)) else { return base }
        var merged = ModData.merge(decoded, values)
        if let copy, case .object(var object) = merged {
            let allowed = Self.providable(copy)
            for provider in dataProviders {
                for (key, value) in provider.values(copy) where allowed.contains(key) { object[key] = value }
            }
            merged = .object(object)
        }
        guard let json = String(data: RunnerCoding.encode(merged), encoding: .utf8) else { return base }
        if caching { composedCache[name] = (base, project, version, provided, loaded, json) }
        return json
    }

    /// The keys a provider may fill in a copy's data: its area, its tab, its kept and shared values and its channels;
    /// `workspace` with its subscribe key only when it subscribed and declared `reads: ["workspace"]`, `focus` and
    /// `app` only when it subscribed; its lane entries' keys. Never what the surface hands it or a run's key.
    static func providable(_ copy: ModCopy) -> Set<String> {
        var keys: Set<String> = ["size", "here", "stored", "shared", "channels"]
        for (key, resource) in copy.read.subscribes {
            switch resource {
            case "workspace":
                guard copy.manifest.powers.reads.contains("workspace") else { continue }
                keys.formUnion([key, resource])
            case "focus", "app": keys.formUnion([key, resource])
            default: keys.insert(key)
            }
        }
        keys.formUnion(copy.read.others.map(\.key))
        return keys.subtracting(ModData.hostKeys).subtracting(copy.read.runs.map(\.key))
    }

    /// Which mods' data may run now, and where: a copy is on screen in a project, the mod has a yes for its powers
    /// there, its consent gate is open and it isn't paused. Called whenever any of that may have changed.
    func syncFeeds() {
        // Stopped: nothing of a view's runs on its own (code review).
        guard !ended else {
            feed.update(active: [])
            for task in ticks.values { task.cancel() }
            ticks = [:]
            clock.stopAll()
            tell(.synced)
            return
        }
        if !watchingTrust { watchTrust() }
        holdsFound.holds = [:]
        // A yes given or taken back: what was refused for good may hold otherwise now, every copy draws again (none
        // keeps what it drew before a take-back), and a loop that ended for want of a yes starts again where one
        // holds now (`clearRefusals` wakes every target).
        if let broker, broker.grantsVersion != grantsSeen {
            grantsSeen = broker.grantsVersion
            feed.clearRefusals()
        }
        var next: Set<ModDataFeed.Target> = []
        var granted: Set<ModDataFeed.Target> = []
        if let broker {
            let home = RealPath.of(broker.home) ?? broker.home
            for name in showing.keys {
                let id = owner(name)
                guard feed.hasRuns(id), name == id || blocksLoaded.contains(name), let manifest = good[id]?.manifest,
                      let projectID = projectOf[name], !broker.paused.contains(id), gate(of: name) == .open,
                      let folder = projectFolder?(projectID), let real = realFolders[projectID] ?? RealPath.of(folder),
                      broker.validGrant(manifest, project: real) != nil else { continue }
                // Kept, so `grantHolds` reads it while drawing without resolving anything.
                if realFolders[projectID] != real { realFolders[projectID] = real }
                let target = ModDataFeed.Target(mod: id, project: projectID)
                // A folder never handed to a mod runs no data, said once in the mod's log rather than nothing at all.
                if let refusal = ModFileRules.rootRefusal(real, home: home) {
                    if rootRefusalsLogged.insert(target).inserted {
                        PartFiles.log("data runs nothing in this project: \(refusal)\n", for: id, in: self.folder)
                    }
                    continue
                }
                next.insert(target)
            }
            // A `scope: "granted"` entry (the user, 2026-11-14): every project the mod has a valid yes in, where it is
            // not off, while one of its copies runs somewhere with a yes. A project without one is never in it.
            granted = projectsWithYes(Set(next.map(\.mod)).filter(feed.hasGranted), broker: broker)
        }
        // A command with `while: "open"` (I3): every project a window holds where the mod has a valid yes, isn't off
        // and isn't paused, whether or not a copy shows. A project without one is never in it.
        let open = broker.map { projectsWithYes(Set(good.keys.filter(feed.hasWhileOpen)), broker: $0) } ?? []
        feed.update(active: next, granted: granted, open: open)
        syncTicks()
        for hook in syncedHooks { hook() }
        tell(.synced)
    }

    /// Every project a window holds where each of `mods` has a valid yes, isn't off and isn't paused: where a
    /// `scope: "granted"` entry and a `while: "open"` command run. Home, the disk and the system's folders never join
    /// (docs/39 section 2.4, the lead's review).
    private func projectsWithYes(_ mods: Set<String>, broker: PartBroker) -> Set<ModDataFeed.Target> {
        guard !mods.isEmpty else { return [] }
        var out: Set<ModDataFeed.Target> = []
        for projectID in Set(knownProjects()) {
            guard let folder = projectFolder?(projectID), let real = realFolders[projectID] ?? RealPath.of(folder),
                  ModFileRules.rootRefusal(real, home: RealPath.of(broker.home) ?? broker.home) == nil else { continue }
            if realFolders[projectID] != real { realFolders[projectID] = real }
            for id in mods {
                guard let manifest = good[id]?.manifest, !broker.paused.contains(id), broker.validGrant(manifest, project: real) != nil,
                      consent.map({ $0.gate(mod: id, realProject: real) == .open }) ?? true else { continue }
                out.insert(ModDataFeed.Target(mod: id, project: projectID))
            }
        }
        return out
    }

    /// Whether a mod's yes in a project holds now: a window holds the project, the grant is valid for these powers, the
    /// mod isn't off there or paused. Reads only what is kept (`realFolders`): nothing is resolved while drawing.
    private func grantHolds(_ target: ModDataFeed.Target) -> Bool {
        guard let broker else { return false }
        if holdsFound.grants != broker.grantsVersion { holdsFound = (broker.grantsVersion, [:]) }
        if let found = holdsFound.holds[target] { return found }
        let holds = !broker.paused.contains(target.mod) && projectFolder?(target.project) != nil
            && realFolders[target.project].map { ModFileRules.rootRefusal($0, home: RealPath.of(broker.home) ?? broker.home) == nil } == true
            && yesGiven(target)
        holdsFound.holds[target] = holds
        return holds
    }

    /// Whether the mod still has its yes in a project (a valid grant, its consent gate open), whether or not a window
    /// holds it or the mod is paused. Unknown (no folder read yet) counts as given: nothing is dropped on a guess.
    private func yesGiven(_ target: ModDataFeed.Target) -> Bool {
        guard let broker, let manifest = good[target.mod]?.manifest else { return false }
        guard let real = realFolders[target.project] else { return true }
        return broker.validGrant(manifest, project: real) != nil
            && (consent.map { $0.gate(mod: target.mod, realProject: real) == .open } ?? true)
    }

    /// A view tick runs for each copy on screen while the Mac is awake: `onEvent("tick", { at })` every so often,
    /// under the same call budget and failure rules as any event. It needs no power: nothing runs but the view.
    private func syncTicks() {
        var wanted: [String: Int] = [:]
        if !feed.asleep {
            for name in showing.keys {
                let id = owner(name)
                // A mod that is off or still asked about in its project runs nothing, its clock included.
                guard let seconds = tickEvery[id], good[id] != nil, name == id || blocksLoaded.contains(name), gate(of: name) == .open else { continue }
                wanted[name] = seconds
            }
        }
        for name in Array(ticks.keys) where wanted[name] == nil { ticks.removeValue(forKey: name)?.cancel() }
        clock.sync()
        for (name, seconds) in wanted where ticks[name] == nil {
            ticks[name] = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled, let self else { return }
                    // One tick waits at a time: a view slower than its clock is never sent a pile of them.
                    guard self.waiting[name] == nil else { continue }
                    self.send(name, .named("tick"), .object(["at": .string(ModData.iso(Date()))]))
                }
            }
        }
    }

    /// For tests: whether a copy's tick runs.
    func ticking(_ name: String) -> Bool { ticks[name] != nil }

    /// Whether a copy's own clock may run (a herdr mod's timers, and the commands they run, S4): it shows, its gate is
    /// open, the Mac is awake and Coral reads the folder, as a view tick's.
    func runsOnItsOwn(_ name: String) -> Bool {
        let id = owner(name)
        return !ended && !feed.asleep && showing[name] != nil && good[id] != nil && (name == id || blocksLoaded.contains(name))
            && gate(of: name) == .open
    }

    /// A yes given or taken back, a mod paused or resumed: what may run is worked out again.
    private func watchTrust() {
        watchingTrust = true
        withObservationTracking {
            _ = consent?.gates
            _ = broker?.paused
            _ = broker?.grantsVersion
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.watchingTrust = false
                self?.syncFeeds()
            }
        }
    }

    private func runData(_ target: ModDataFeed.Target, _ request: CommandRequest) async -> Result<CommandReply, BrokerRefusal> {
        guard let broker, let manifest = good[target.mod]?.manifest, let folder = projectFolder?(target.project) else {
            return .failure(BrokerRefusal("the pane shows no project with a folder", counts: false))
        }
        return await broker.run(request, for: manifest, project: folder, scheduled: true)
    }

    private func feedChanged(_ target: ModDataFeed.Target) {
        for name in showing.keys where owner(name) == target.mod && projectOf[name] == target.project {
            inLine { await $0.draw(name) }
        }
    }

    /// `data.refresh` (args `{ key? }`): the view's data runs again now, through the same checks.
    private func refreshData(_ action: PartAction, of id: String, copy name: String) {
        // A lane's own entries first (a screen entry, docs/39 section 7.1): a key one of them took is done.
        let key = action.args["key"]?.string
        let lanes = refreshHooks.map { $0(id, name, key) }.contains(true)
        if lanes, key != nil { return }
        guard feed.hasRuns(id) else {
            if lanes { return }
            PartFiles.log("data.refresh ran nothing: this view's data runs no command\n", for: id, in: folder)
            return
        }
        guard let projectID = projectOf[name] else {
            PartFiles.log("data.refresh ran nothing: the pane shows no project\n", for: id, in: folder)
            return
        }
        if !feed.refresh(ModDataFeed.Target(mod: id, project: projectID), key: action.args["key"]?.string) {
            PartFiles.log("data.refresh ran nothing: it isn't on screen with your yes, the key is not in data, or it was asked a moment ago\n",
                          for: id, in: folder)
        }
    }

    private func sendPointer(_ name: String, _ signal: PartSignal, at: Pressed? = nil) {
        guard case .pointer(let node, let kind, let x, let y) = signal else { return }
        let now = ContinuousClock.now
        pointerSent[name] = now
        // A down is the person's; the up on the same node soon after it is the same gesture, with the same budget, so
        // the two count once. A move, a drag or a leave never is.
        var grant: ModActivationGrant?
        switch kind {
        case .down:
            let down = ModActivationGrant(.pointerDown)
            pointerDown[name] = (node, now, down)
            grant = down
        case .up:
            if let down = pointerDown.removeValue(forKey: name), down.node == node, now - down.at <= Self.activationWindow {
                grant = ModActivationGrant(.pointerUp, sharing: down.grant)
            }
        case .move, .drag, .leave:
            break
        }
        send(name, .pointer(node: node), .object(["kind": .string(kind.rawValue), "x": .number(x), "y": .number(y), "button": .number(0)]),
             activation: grant, at: at)
    }

    /// `activation`: how a person caused it (docs/39 section 1.2); only then may its acts that need one run. Everything
    /// Coral sends on its own (a tick, an `onResult`) has none. `at`: where it was pressed, as it was then.
    private func send(_ name: String, _ event: PartEvent, _ payload: JSONValue, activation: ModActivationGrant? = nil, at: Pressed? = nil) {
        let json = String(data: RunnerCoding.encode(payload), encoding: .utf8) ?? "null"
        waiting[name, default: 0] += 1
        inLine { manager in
            let id = manager.owner(name)
            // A block's copy the layout let go since: its event goes with it.
            guard name == id || manager.blocksLoaded.contains(name) else {
                manager.waiting[name] = nil
                return
            }
            let eventName: String
            switch event {
            case .named(let given): eventName = given
            case .key: eventName = "key"
            case .pointer: eventName = "pointer"
            }
            // `onEvent`'s fourth argument is what view() last drew with: the runner keeps it (docs/39 section 1.1).
            // What an earlier event kept, shared or was sent on a channel since that draw is in it too, so getItem and
            // shared() in an event that waited behind another read what that one wrote.
            let reply = await manager.client.event(part: name, event, payload: json, data: manager.eventData(name))
            let more = (manager.waiting[name] ?? 1) > 1
            manager.waiting[name] = more ? manager.waiting[name]! - 1 : nil
            if let log = reply.log { PartFiles.log(log, for: id, in: manager.folder, console: true) }
            switch reply.status {
            // Drawn after the last event that waits, not after each: a draw takes longer than a pointer move. What it
            // asked for through coral/host is decided on first, so a kept value is in the data it is drawn with.
            case .ok:
                manager.applyEffects(reply.effects, of: id, copy: name, event: eventName, activation: activation, at: at)
                if manager.isHerdrMod(id) { manager.clock.said(name, wake: reply.wake, took: reply.ms ?? 0) }
                if !more { await manager.draw(name) }
            // Not the Part's doing: a key without focus, a node that no longer asks for the pointer.
            case .refused, .unknownPart: break
            default: manager.stopped(id, reply, as: name)
            }
        }
    }

    /// Coral's own kept, shared and channel values that changed since the copy's last draw, laid over what it drew
    /// with; nil when none did (the runner's kept data is used).
    private func eventData(_ name: String) -> String? {
        guard let drawn = drawnWith[name] else { return nil }
        let now = composed(name)
        guard now != drawn,
              case .object(var base)? = try? JSONDecoder().decode(JSONValue.self, from: Data(drawn.utf8)),
              case .object(let fresh)? = try? JSONDecoder().decode(JSONValue.self, from: Data(now.utf8)) else { return nil }
        var changed = false
        for key in ["stored", "shared", "channels"] where base[key] != fresh[key] {
            base[key] = fresh[key]
            changed = true
        }
        guard changed else { return nil }
        return String(data: RunnerCoding.encode(JSONValue.object(base)), encoding: .utf8)
    }

    private func focus(_ name: String, _ has: Bool) {
        if has { focused = name } else if focused == name { focused = nil } else { return }
        let now = focused
        // A block's copy that doesn't run yet is told when it starts (`startBlock`).
        inLine { manager in
            if let now, now != manager.owner(now), !manager.blocksLoaded.contains(now) { return }
            await manager.client.focus(part: now)
        }
    }

    private func inLine(_ work: @escaping @MainActor (PartsManager) async -> Void) {
        let before = line
        line = Task { [weak self] in
            await before?.value
            guard let self else { return }
            await work(self)
        }
    }

    /// For tests: returns when every event sent so far was handled and drawn.
    func idle() async {
        await line?.value
    }
}

/// Tells when anything under a folder changes (FSEvents), with the paths that did, on the main actor, a moment after
/// the change. Made, used and let go on the main actor only; its stream calls back on the main queue.
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let changed: @MainActor ([String]) -> Void

    init?(_ url: URL, latency: TimeInterval = 0.05, changed: @escaping @MainActor ([String]) -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                           copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let names = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            MainActor.assumeIsolated { watcher.changed(names) }
        }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// A Part's picture files as something to draw. The bytes are a Part's, and they are decoded in the app, so only
/// what is plainly a small PNG, JPEG or GIF gets that far: the type is read from the data (never the file's name),
/// the size from its header before any pixel is decoded, and a still picture is drawn from a bounded copy. Text that
/// starts with `<` is an SVG to Coral's own reader (`PartSVG`, V1.4), never to ImageIO or WebKit.
enum PartPictures {
    static let types: Set<String> = ["public.png", "public.jpeg", "com.compuserve.gif"]
    /// The most pixels a still picture's file may hold: a 4096 px square, about 64 MB for a moment to decode.
    nonisolated static let stillPixels = 16_777_216
    /// The longest side of a still picture, and of an animated one (every frame of which may be held).
    static let side = 2_048
    static let animatedSide = 512
    static let frames = 200

    @MainActor static func picture(_ data: Data) -> PartPicture? {
        // An SVG is read only (History's previews draw it off the main thread, under the slow-draw check); a load's
        // and a remote one's come through `svg`, which times them.
        if PartSVG.sniff(data) { return (try? PartSVG.read(data)).map(vector) }
        guard case .success(let header) = raster(data) else { return nil }
        if header.animated {
            // AppKit plays the file itself, so the file's own size is the limit.
            guard let image = NSImage(data: data), image.isValid else { return nil }
            return PartPicture(image: image, animated: true)
        }
        guard let still = still(header.source, width: header.width, height: header.height, side: side) else { return nil }
        return PartPicture(image: NSImage(cgImage: still.image, size: still.size))
    }

    /// A still picture decoded, ready to draw.
    struct Still: @unchecked Sendable {
        let image: CGImage
        let size: CGSize
    }

    /// All of one mod's pictures once decoded, together (P8.9 S6b security audit: with 256 pictures, small files of
    /// 2,048 px squares would hold 4 GB): 32 megapixels, about 128 MB, what 8 full-size stills held before. Past it,
    /// pictures in name order draw nothing. The bytes' own limits (`PartFiles.assetTotal`) don't see this: a flat PNG
    /// of 2,048 px is 15 KB.
    nonisolated static let modPixels = 33_554_432

    /// What a picture holds once decoded, from its header: a still's bounded copy, or every frame of an animated one.
    nonisolated static func cost(_ header: Header) -> Int {
        if header.animated { return header.width * header.height * header.frames }
        let longest = max(header.width, header.height)
        let scale = longest > side ? Double(side) / Double(longest) : 1
        return Int((Double(header.width) * scale).rounded(.up)) * Int((Double(header.height) * scale).rounded(.up))
    }

    /// The PNG, JPEG and GIF pictures among `assets` that fit `modPixels` together, taken in name order; nothing decoded.
    nonisolated static func withinBudget(_ assets: [String: Data]) -> Set<String> {
        var total = 0
        var kept = Set<String>()
        for key in assets.keys.sorted() {
            guard let data = assets[key], case .success(let header) = raster(data) else { continue }
            let cost = cost(header)
            guard total + cost <= modPixels else { continue }
            total += cost
            kept.insert(key)
        }
        return kept
    }

    /// The still pictures among `assets`, each through `raster`'s rules and decoded to its bounded copy, within the
    /// mod's budget. Off the main thread: decoding a large PNG takes a moment.
    nonisolated static func stills(_ assets: [String: Data]) -> [String: Still] {
        let allowed = withinBudget(assets)
        return assets.reduce(into: [:]) { kept, asset in
            guard allowed.contains(asset.key), case .success(let header) = raster(asset.value), !header.animated,
                  let still = still(header.source, width: header.width, height: header.height, side: side) else { return }
            kept[asset.key] = Still(image: still.image, size: still.size)
        }
    }

    /// What the header of a PNG, JPEG or GIF says, read before any pixel is decoded.
    struct Header: @unchecked Sendable {
        let source: CGImageSource
        let type: String
        let width: Int
        let height: Int
        let frames: Int
        /// Bits a color, as the header says (8 when it doesn't).
        let depth: Int
        /// A GIF of more than one frame within the animated limits: AppKit plays it.
        var animated: Bool { frames > 1 }
    }

    /// The one place the rules for a mod's PNG, JPEG and GIF are kept: `picture` draws what passes, `refusal` says why
    /// what doesn't, `ModNet` reads the header and adds its own side.
    nonisolated static func header(_ data: Data) -> Result<Header, PartSVG.Refusal> {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, types.contains(type) else {
            return .failure(PartSVG.Refusal("it isn't a PNG, JPEG, GIF or SVG (the type is read from the bytes, not the name)"))
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return .failure(PartSVG.Refusal("its size can't be read")) }
        return .success(Header(source: source, type: type, width: width, height: height, frames: CGImageSourceGetCount(source),
                               depth: properties[kCGImagePropertyDepth] as? Int ?? 8))
    }

    nonisolated static func raster(_ data: Data) -> Result<Header, PartSVG.Refusal> {
        header(data).flatMap { header in
            if header.frames > 1 {
                guard header.type == "com.compuserve.gif" else { return .failure(PartSVG.Refusal("it has more than one frame, and only a GIF may move")) }
                guard header.frames <= frames, max(header.width, header.height) <= animatedSide else {
                    return .failure(PartSVG.Refusal("an animated GIF is at most \(animatedSide) px a side and \(frames) frames"))
                }
                return .success(header)
            }
            // A still is drawn from a copy at most `side` long, and nothing of one more than four times that.
            guard max(header.width, header.height) <= side * 4 else { return .failure(PartSVG.Refusal("it is over \(side * 4) px a side")) }
            // A PNG is decoded whole before the copy is made, so its pixels and depth are the memory it takes, as
            // for a background (V1.6 security audit: a 535 KB 8192 px 16-bit PNG took 0.43 s and 220 MB).
            guard header.width <= stillPixels / header.height, header.depth <= 8 else {
                return .failure(PartSVG.Refusal("it is over \(stillPixels / 1_000_000) megapixels or deeper than 8 bits a color"))
            }
            return .success(header)
        }
    }

    /// An SVG as a picture: the view draws `svg` itself; the `NSImage` draws the same at whatever size it is drawn,
    /// its ink the theme's in the appearance it is drawn in.
    nonisolated static func vector(_ svg: PartSVG) -> PartPicture { vector(PartSVGPicture(svg)) }

    nonisolated static func vector(_ picture: PartSVGPicture) -> PartPicture {
        let svg = picture.svg
        let image = NSImage(size: NSSize(width: svg.width, height: svg.height), flipped: true) { rect in
            guard !picture.slow, let context = NSGraphicsContext.current?.cgContext else { return false }
            svg.draw(in: context, rect: rect, currentColor: Theme.textPrimaryNS.cgColor)
            return true
        }
        return PartPicture(image: image, svg: picture)
    }

    /// The side `svg` draws a picture at, and the most that draw may take.
    nonisolated static let checkSide = 256
    nonisolated static let checkSeconds = 0.1

    /// An SVG read and drawn once, as the window would draw it: one that takes long here would be dropped there.
    /// Off the main thread: a mod's trial does this for every SVG of a save.
    nonisolated static func svg(_ data: Data, seconds limit: Double = checkSeconds) -> Result<PartSVGPicture, PartSVG.Refusal> {
        switch PartSVG.result(data) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let svg):
            func timed(_ side: Int) -> Double {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = svg.image(width: side, height: side, currentColor: CGColor(gray: 0, alpha: 1))
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            }
            // Twice, small then at the check's size: what grows between the two is what each pixel costs, apart from
            // what every draw costs whatever its size (the paths' setup).
            let small = timed(checkSide / 4)
            let seconds = timed(checkSide)
            guard seconds <= limit else {
                return .failure(PartSVG.Refusal("it takes \(Int(seconds * 1000)) ms to draw at \(checkSide) px, over \(Int(limit * 1000)); use fewer shapes stacked on one another"))
            }
            let pixels = Double(checkSide * checkSide - (checkSide / 4) * (checkSide / 4))
            return .success(PartSVGPicture(svg, secondsPerPixel: max(seconds - small, 0) / pixels))
        }
    }

    /// Why a picture's bytes aren't drawn, in words for `mods check`; nil when they are.
    nonisolated static func refusal(_ data: Data) -> String? {
        let result: Result<Void, PartSVG.Refusal> = PartSVG.sniff(data) ? svg(data).map { _ in } : raster(data).map { _ in }
        if case .failure(let why) = result { return why.reason }
        return nil
    }

    /// A bounded copy of a still picture whose header says `width` × `height`: at most `side` along its longer one,
    /// and nothing at all of a picture more than four times that. With its size in points as the file says, never
    /// larger than its pixels.
    nonisolated static func still(_ source: CGImageSource, width: Int, height: Int, side: Int) -> (image: CGImage, size: CGSize)? {
        guard max(width, height) <= side * 4 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let scale = CGFloat(image.width) / CGFloat(width)
        return (image, CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale))
    }

    /// A picture a layout paints with (L6), from bytes of `backgrounds/`: a PNG or a JPEG by what the data says, one
    /// frame, its size read from the header before any pixel is decoded, drawn from a bounded copy. Off the main
    /// thread: a photo the window's size takes a moment.
    nonisolated static func background(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, backgroundTypes.contains(type), CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        // A PNG is decoded whole before it is made smaller: the pixels its header says are the memory it takes, and
        // twice that at 16 bits a color, which a copy kept that deep would cost again. 8 bits or none.
        guard width <= backgroundPixels / height, (properties[kCGImagePropertyDepth] as? Int ?? 8) <= 8 else { return nil }
        return still(source, width: width, height: height, side: backgroundSide)?.image
    }

    nonisolated static let backgroundTypes: Set<String> = ["public.png", "public.jpeg"]
    /// The longest side a background is drawn from, in pixels: a large window's width on a screen that draws two
    /// pixels a point is wider still, and is drawn a little soft.
    nonisolated static let backgroundSide = 3_840
    /// The most pixels a background's file may hold: a 36-megapixel photo and an 8K wallpaper pass, and decoding the
    /// largest takes about 160 MB for a moment.
    nonisolated static let backgroundPixels = 40_000_000
}

/// The free data a Part's `view()` gets (docs/36 §12.1), a first cut: the project by name, its agents, the theme and
/// the slot the view shows in. No path, no transcript, nothing a Part would need a power for.
enum PartData {
    static let empty = JSONValue.object(["project": .object(["name": .string("")]), "agents": .array([]), "theme": .string("light"),
                                         "slot": .string(LayoutSlot.pane.rawValue), "props": .object([:])])

    /// For a view beside a tab: the tab's project.
    @MainActor static func snapshot(_ model: any WorkspaceReading, tab: TabItem, dark: Bool, slot: LayoutSlot = .pane) -> JSONValue {
        snapshot(model, project: tab.projectID, dark: dark, slot: slot)
    }

    /// For a view in one of the window's own slots (P4.1): the open project.
    /// `props`: what a block of the window's tree is for (`api: 2`), as the layout says it; `{}` anywhere else.
    @MainActor static func snapshot(_ model: any WorkspaceReading, project id: String?, dark: Bool, slot: LayoutSlot,
                                    props: JSONValue? = nil) -> JSONValue {
        let project = model.projects.first { $0.id == id }
        let agents = model.tabs.filter { $0.projectID == id && $0.isAgent }.map(agent)
        return .object(["project": .object(["name": .string(project?.name ?? "")]), "agents": .array(agents),
                        "theme": .string(dark ? "dark" : "light"), "slot": .string(slot.rawValue), "props": props ?? .object([:])])
    }

    /// One agent as a Part reads it. The guide lists these fields (`PartGuide.agentFields`); a test holds the two
    /// together.
    static func agent(_ agent: TabItem) -> JSONValue {
        .object([
            "id": .string(agent.id), "name": .string(SecretScrub.cached(agent.agentName)), "agent": .string(agent.kind.rawValue),
            "status": .string(agent.status.rawValue), "title": .string(SecretScrub.cached(agent.title)), "branch": .string(agent.branch),
        ])
    }
}

extension PartData {
    /// For a mod floating over a node of the tree (L10): the open project and, in `placement`, where it sits, as
    /// herdr's `placement()` says it. The guide lists the fields (`PartGuide.placementFields`); a test holds the two
    /// together.
    @MainActor static func floating(_ model: any WorkspaceReading, project id: String?, dark: Bool, props: JSONValue?,
                                    edge: LayoutFloat.Edge, align: LayoutFloat.Align, hovered: Bool, dragging: Bool) -> JSONValue {
        guard case .object(var data) = snapshot(model, project: id, dark: dark, slot: .floating, props: props) else { return empty }
        data["placement"] = .object([
            "edge": .string(edge.rawValue), "align": .string(align.rawValue), "vertical": .bool(edge.isSide),
            "hovered": .bool(hovered), "dragging": .bool(dragging),
        ])
        return .object(data)
    }

    /// For a layout's header on one side of the canvas: the tab's project and, in `pane`, the tab itself as Coral's
    /// own row showed it. The guide lists the fields (`PartGuide.paneFields`); a test holds the two together.
    @MainActor static func header(_ model: any WorkspaceReading, tab: TabItem, dark: Bool, props: JSONValue?, facts: PaneFacts) -> JSONValue {
        guard case .object(var data) = snapshot(model, project: tab.projectID, dark: dark, slot: .window, props: props) else { return empty }
        data["slot"] = .string(PartGuide.header)
        var pane: [String: JSONValue] = [
            "tab": .string(tab.id), "name": .string(SecretScrub.cached(tab.isAgent ? tab.agentName : tab.title)), "line": .string(tab.headerLine),
            "agent": .string(tab.kind.rawValue), "status": .string(tab.status.rawValue), "title": .string(SecretScrub.cached(tab.title)),
            "face": .string(facts.face.rawValue), "switches": .bool(facts.switches), "focused": .bool(facts.open),
            "side": .string(facts.sideName), "zoomed": .bool(facts.zoomed), "compact": .bool(facts.compact),
            "position": .string(facts.position.rawValue),
        ]
        if let changes = facts.changes { pane["changes"] = .string(changes) }
        data["pane"] = .object(pane)
        return .object(data)
    }
}

extension PartData {
    /// For a layout's notices mod (L11): the open project and, in `notice`, the notice in herdr's words. The guide
    /// lists the fields (`PartGuide.noticeFields`); a test holds the two together.
    @MainActor static func notice(_ model: any WorkspaceReading, toast: Toast, dark: Bool) -> JSONValue {
        guard case .object(var data) = snapshot(model, project: model.selectedProjectID, dark: dark, slot: .window) else { return empty }
        data["slot"] = .string(PartGuide.notice)
        var notice: [String: JSONValue] = [
            "id": .string(toast.id.uuidString), "title": .string(SecretScrub.cached(toast.text)), "body": .string(""), "level": .string(toast.level),
        ]
        if let action = toast.action { notice["action"] = .string(action) }
        if let key = toast.key { notice["key"] = .string(key) }
        data["notice"] = .object(notice)
        return .object(data)
    }
}
