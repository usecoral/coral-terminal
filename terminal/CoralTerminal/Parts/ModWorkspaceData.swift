import AppKit
import CoralKit
import CoralParts
import Foundation
import Observation

/// K2 · workspace data (docs/39 section 2, Lane A): what a view sees of Coral's projects and tabs (`workspace`), of its
/// window (`focus`) and of the app (`app`), and, for every copy, its own area (`size`) and a pane's own tab (`here`).
///
/// - Opt in: `workspace` only for a copy that subscribed and declared `reads: ["workspace"]`, `focus` and `app` only
///   for one that subscribed (`PartsManager.providable` holds it again). A mod that asks for none costs nothing: no
///   snapshot is built and nothing is observed until a copy wants one.
/// - Built once per model change, at most `perSecond` times a second, and cached per window as plain JSON: a window's
///   copies share it, and only the copies that subscribed are drawn again.
/// - Never a payload: an ask is its kind and since, not what it says. Paths are `~` display strings; a mod never needs
///   one (commands and files take a project or a tab). Titles go through `SecretScrub` and are cut at 200 characters.
/// - At most 64 projects of 128 tabs each, and `byteLimit` as JSON: past that, `truncated: true`.
/// - Coral's: no data entry of a mod's can take these keys (`ModData.providedKeys`, `ModData.read`).
@MainActor
final class ModWorkspaceData {

    /// One window as the data reads it. `model` is its workspace; the rest is the window's own state, read when the
    /// snapshot is built.
    struct Window {
        let id: AnyHashable
        let model: any WorkspaceReading
        var width: Double = 0
        var height: Double = 0
        var fullScreen = false
        var active = false
        var dark = false
        /// The layout in use (`"coral"` for Coral's own) and the list's.
        var layout = "coral"
        var layouts: [String] = ["coral"]
        /// What an agent block shows (L12), when it isn't the open tab.
        var agent: String?
    }

    struct Limits {
        var projects = 64
        var tabs = 128
        var title = 200
        var bytes = 256 * 1024
        /// The most snapshots a second.
        var perSecond = 10.0
    }

    /// Every window, the one in front first. The app's are `WorkspaceWindowController.all`; a test gives its own.
    var windows: @MainActor () -> [Window] = { [] }
    var limits = Limits()
    /// Waits this long; a test puts a clock of its own here.
    var sleep: @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    /// Told when what a copy reads may have changed: the manager draws again those of them on screen whose data did.
    var changed: (@MainActor (_ copies: Set<String>?) -> Void)?
    /// The copies shown now, with what they asked for (`PartsManager.shownCopies`, `modCopy`).
    var copies: @MainActor () -> [ModCopy] = { [] }

    /// Goes up with every change; a copy's version is the last stamp that touched what it reads.
    private var stamp = 0
    private var copyStamp: [String: Int] = [:]
    /// Each window's snapshot as built, while nothing it read has changed.
    private var cache: [AnyHashable: Built] = [:]
    private var lastBuild: Date?
    private var pending: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    /// What each copy's surface last said: its area in whole points, and a pane's own tab.
    private(set) var sizes: [String: (width: Int, height: Int)] = [:]
    private(set) var heres: [String: String] = [:]
    /// Snapshots built (tests read it).
    private(set) var builds = 0

    struct Built {
        let workspace: JSONValue
        let projects: [String: JSONValue]
        /// The window's open project, when it is in `projects`.
        let open: String?
        let seq: Int
    }

    // MARK: The manager's seam

    /// One per manager (`PartsManager.workspace`). The app's reads its windows once they exist (`useLiveWindows`).
    static func register(_ manager: PartsManager) {
        let data = ModWorkspaceData()
        manager.workspace = data
        data.attach(to: manager)
    }

    func attach(to manager: PartsManager) {
        changed = { [weak manager] copies in manager?.providedDataChanged(copies: copies) }
        copies = { [weak manager] in
            guard let manager else { return [] }
            return manager.shownCopies.compactMap(manager.modCopy)
        }
        manager.surfaceSized = { [weak self] copy, size, tab in self?.surface(copy, size: size, tab: tab) }
        manager.provide(ModDataProvider(version: { [weak self] in self?.version($0) ?? 0 },
                                        values: { [weak self] in self?.values($0) ?? [:] }))
    }

    /// The app's windows (`WorkspaceWindowController`): what the snapshot reads, the projects and tabs a data entry
    /// runs for (`each`, `scope: "granted"`), and the folder of a tab the broker checks for `cwd: "tab"`. The window
    /// facts no model holds (size, key, full screen, appearance) change with the window: each makes the snapshots stale.
    func useLiveWindows(manager: PartsManager, broker: PartBroker) {
        guard observers.isEmpty else { return }
        windows = { Self.liveWindows() }
        manager.knownProjects = { Self.liveModels().flatMap { $0.projects.map(\.id) } }
        manager.projectTabs = { project in
            guard let model = Self.liveModels().first(where: { $0.projects.contains { $0.id == project } }) else { return [] }
            return Self.feedTabs(model, project: project)
        }
        broker.tabFolders = { tab in
            for model in Self.liveModels() {
                if let found = Self.tabFolder(model, tab: tab) { return found }
            }
            return nil
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didChangeScreenNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard note.object is WorkspaceWindow else { return }
                MainActor.assumeIsolated { self?.windowChanged() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowChanged() }
        })
    }

    /// The app's windows, the one in front first.
    private static func liveControllers() -> [WorkspaceWindowController] {
        let front = WorkspaceWindowController.current
        return [front].compactMap { $0 } + WorkspaceWindowController.all.filter { $0 !== front }
    }

    private static func liveModels() -> [any WorkspaceReading] { liveControllers().map(\.model) }

    private static func liveWindows() -> [Window] {
        let entries = YoursLayout.shared.entries
        let chosen = YoursLayout.shared.chosenEntry.name ?? "coral"
        return liveControllers().map { controller in
            let window = controller.window
            let frame = window.contentLayoutRect
            return Window(id: AnyHashable(ObjectIdentifier(controller.ui)), model: controller.model,
                          width: frame.width.rounded(), height: frame.height.rounded(),
                          fullScreen: window.styleMask.contains(.fullScreen), active: window.isKeyWindow,
                          dark: window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                          layout: chosen, layouts: entries.map { $0.name ?? "coral" })
        }
    }

    /// A surface's area changed, or the tab it sits on (`PartSurface`, through the copy's host): whole points, so a
    /// sub-point change is none.
    func surface(_ copy: String, size: CGSize, tab: String?) {
        let rounded = (width: Int(size.width.rounded()), height: Int(size.height.rounded()))
        let sameSize = sizes[copy].map { $0 == rounded } ?? false
        guard !sameSize || heres[copy] != tab else { return }
        sizes[copy] = rounded
        heres[copy] = tab
        stamp += 1
        copyStamp[copy] = stamp
        schedule(copies: [copy])
    }

    /// A copy is gone for good: nothing of it is kept.
    func forget(_ copy: String) {
        sizes[copy] = nil
        heres[copy] = nil
        copyStamp[copy] = nil
    }

    /// A window's model changed (its observation fired): that window's `workspace` is built again on its next read.
    func modelChanged(window: AnyHashable? = nil) {
        if let window {
            cache[window] = nil
            observed.remove(window)
        } else {
            cache = [:]
            observed = []
        }
        stamp += 1
        modelStamp = stamp
        schedule(copies: nil)
    }

    /// A window's own facts changed (size, key, full screen, appearance): `focus` and `app` are read again; `workspace`
    /// stays as it was built.
    func windowChanged() {
        apps = [:]
        stamp += 1
        windowStamp = stamp
        schedule(copies: nil)
    }

    /// At most `perSecond` redraws a second for any number of changes: the first after a quiet spell goes on the next
    /// turn; the ones after it wait for the gap. `copies`: the copies whose own values changed; nil, every copy that
    /// reads the shared snapshot.
    private func schedule(copies: Set<String>?) {
        if let copies { pendingCopies.formUnion(copies) } else { pendingShared = true }
        guard pending == nil else { return }
        let gap = 1 / max(limits.perSecond, 0.1)
        let wait = lastBuild.map { max(0, gap - Date().timeIntervalSince($0)) } ?? 0
        pending = Task { [weak self] in
            if wait > 0 { await self?.sleep(wait) } else { await Task.yield() }
            guard let self else { return }
            self.pending = nil
            self.lastBuild = Date()
            var copies = self.pendingCopies
            if self.pendingShared { copies.formUnion(self.subscribers()) }
            self.pendingCopies = []
            self.pendingShared = false
            if !copies.isEmpty { self.changed?(copies) }
        }
    }

    private var pendingCopies: Set<String> = []
    private var pendingShared = false
    private var modelStamp = 0
    private var windowStamp = 0
    /// Windows whose model is watched now: one isn't watched twice.
    private var observed: Set<AnyHashable> = []
    private var apps: [AnyHashable: JSONValue] = [:]

    /// The shown copies that read anything of the shared snapshot.
    private func subscribers() -> Set<String> {
        Set(copies().filter(Self.readsShared).map(\.name))
    }

    static func readsWorkspace(_ copy: ModCopy) -> Bool {
        copy.manifest.powers.reads.contains("workspace") && copy.read.subscribes.values.contains("workspace")
    }

    static func readsShared(_ copy: ModCopy) -> Bool {
        readsWorkspace(copy) || copy.read.subscribes.values.contains { $0 == "focus" || $0 == "app" }
    }

    // MARK: The provider

    func version(_ copy: ModCopy) -> Int {
        let reads = Set(copy.read.subscribes.values)
        var latest = copyStamp[copy.name] ?? 0
        if Self.readsWorkspace(copy) || reads.contains("focus") { latest = max(latest, modelStamp) }
        if reads.contains("focus") || reads.contains("app") { latest = max(latest, windowStamp) }
        return latest
    }

    func values(_ copy: ModCopy) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        if let size = sizes[copy.name] {
            out["size"] = .object(["width": .number(Double(size.width)), "height": .number(Double(size.height))])
        } else {
            out["size"] = .object(["width": .number(0), "height": .number(0)])
        }
        // A pane's own tab: only a copy shown beside one says so (a block, a slot and a floating copy have none).
        out["here"] = heres[copy.name].map { .object(["tab": .string($0)]) } ?? .null
        guard Self.readsShared(copy) else { return out }
        let all = windows()
        guard let window = all.first(where: { $0.id == copy.window }) ?? all.first else { return out }
        for (key, resource) in copy.read.subscribes {
            switch resource {
            case "workspace" where Self.readsWorkspace(copy):
                guard let built = workspace(of: window) else { continue }
                // "open" is the copy's own window's: a copy no window holds has none.
                let filter = copy.read.projectFilter[key]
                out[key] = filter == "open" && copy.window == nil ? Self.empty(built) : Self.filtered(built, project: filter, here: copy.project)
            case "focus": out[key] = focus(window)
            case "app":
                let app = apps[window.id] ?? self.app(window)
                apps[window.id] = app
                out[key] = app
            default: break
            }
        }
        return out
    }

    static func empty(_ built: Built) -> JSONValue {
        .object(["seq": .number(Double(built.seq)), "machines": ModMachine.machines, "projects": .array([]), "truncated": .bool(false)])
    }

    /// `where: { project }`: one project's, by id, `"open"` (the window's) or `"here"` (the copy's own).
    static func filtered(_ built: Built, project: String?, here: String?) -> JSONValue {
        guard let project else { return built.workspace }
        let id: String?
        switch project {
        case "open": id = built.open
        case "here": id = here
        default: id = project
        }
        let list = id.flatMap { built.projects[$0] }.map { [$0] } ?? []
        return .object(["seq": .number(Double(built.seq)), "machines": ModMachine.machines, "projects": .array(list),
                        "truncated": built.workspace.objectValue?["truncated"] ?? .bool(false)])
    }

    /// The snapshot of a copy's window (the one in front when it has none), built when stale, with the model observed
    /// while it is: the next change makes that window's stale again.
    func snapshot(for window: AnyHashable?) -> Built? {
        let all = windows()
        return (all.first(where: { $0.id == window }) ?? all.first).flatMap(workspace(of:))
    }

    private func workspace(of window: Window) -> Built? {
        if let built = cache[window.id] { return built }
        let id = window.id
        let watch = !observed.contains(id)
        let built: Built
        if watch {
            observed.insert(id)
            let key = WindowKey(value: id)
            built = withObservationTracking { build(window) } onChange: { [weak self] in
                // Before the change lands: read again on a later turn.
                Task { @MainActor in self?.modelChanged(window: key.value) }
            }
        } else {
            built = build(window)
        }
        builds += 1
        cache[id] = built
        return built
    }

    // MARK: Building

    /// Every project and tab, each project's JSON encoded once to count its bytes; past `limits.bytes`, fewer tabs a
    /// project (down to none), then fewer projects, worked out from those counts, never by encoding again.
    func build(_ window: Window) -> Built {
        let model = window.model
        let seq = modelStamp
        let splits = model.splits
        let pairOf: [String: (with: String, side: String, zoomed: Bool)] = Dictionary(
            splits.flatMap { [($0.left, ($0.right, "left", $0.zoomed)), ($0.right, ($0.left, "right", $0.zoomed))] },
            uniquingKeysWith: { a, _ in a })
        let servers = Dictionary(grouping: model.serverGroups().flatMap(\.servers).filter { !$0.stopped && $0.job == nil && !$0.tabID.isEmpty },
                                 by: \.tabID)
        var truncated = model.projects.count > limits.projects
        let encoder = JSONEncoder()
        func size(_ value: JSONValue) -> Int { (try? encoder.encode(value).count) ?? 0 }
        struct Piece { let id: String; var fields: [String: JSONValue]; let tabs: [JSONValue]; let tabBytes: [Int]; let bytes: Int }
        var pieces: [Piece] = []
        for project in model.projects.prefix(limits.projects) {
            let ordered = Self.order(model, project: project.id)
            if ordered.count > limits.tabs { truncated = true }
            let tabs = ordered.prefix(limits.tabs).enumerated().map { index, tab in
                tabJSON(tab, index: index, model: model, pair: pairOf[tab.id], servers: servers[tab.id] ?? [])
            }
            let agents = ordered.filter(\.isAgent)
            let status: JSONValue = model.activity(project.id).map { .string($0.rawValue) } ?? (agents.isEmpty ? .null : .string("idle"))
            let groups = model.groups(in: project.id).map { group -> JSONValue in
                .object(["id": .string(group.id), "name": .string(Self.clip(SecretScrub.cached(group.name), 200)),
                         "tint": .string(group.tint.rawValue), "collapsed": .bool(model.isCollapsed(group.id))])
            }
            let fields: [String: JSONValue] = [
                "id": .string(project.id), "name": .string(project.name), "path": .string(Self.display(project.path)),
                "color": .string(CoralData.hex(project.color)), "pinned": .bool(project.pinned), "home": .bool(model.isHome(project.id)),
                "open": .bool(project.id == model.selectedProjectID), "status": status, "needsYou": .number(Double(model.needsCount(project.id))),
                "branch": Self.projectBranch(ordered, launches: model.launches), "machine": .null,
                "groups": .array(groups), "tabs": .array([]),
            ]
            let tabBytes = tabs.map { size($0) + 1 }
            pieces.append(Piece(id: project.id, fields: fields, tabs: tabs, tabBytes: tabBytes, bytes: size(.object(fields)) + 1))
        }
        // The largest tab count a project keeps, and how many projects, that fit.
        func total(_ tabs: Int, _ projects: Int) -> Int {
            pieces.prefix(projects).reduce(2) { $0 + $1.bytes + $1.tabBytes.prefix(tabs).reduce(0, +) }
        }
        var perTabs = limits.tabs, shown = pieces.count
        while total(perTabs, shown) > limits.bytes {
            truncated = true
            if perTabs > 1 { perTabs /= 2 } else if perTabs == 1 { perTabs = 0 } else if shown > 0 { shown -= max(1, shown / 4) } else { break }
        }
        var byID: [String: JSONValue] = [:], list: [JSONValue] = []
        for piece in pieces.prefix(shown) {
            var fields = piece.fields
            if piece.tabs.count > perTabs { truncated = true }
            fields["tabs"] = .array(Array(piece.tabs.prefix(perTabs)))
            let value = JSONValue.object(fields)
            byID[piece.id] = value
            list.append(value)
        }
        // K12a: herdr's machines, with only this Mac (`ModMachine`); every project is on it.
        let workspace = JSONValue.object(["seq": .number(Double(seq)), "machines": ModMachine.machines, "projects": .array(list),
                                          "truncated": .bool(truncated)])
        let open = byID[model.selectedProjectID] == nil ? nil : model.selectedProjectID
        return Built(workspace: workspace, projects: byID, open: open, seq: seq)
    }

    private func tabJSON(_ tab: TabItem, index: Int, model: any WorkspaceReading, pair: (with: String, side: String, zoomed: Bool)?,
                         servers: [ServerItem]) -> JSONValue {
        let launch = model.launches[tab.id]
        let worktree: JSONValue = launch?.worktree.map {
            .object(["path": .string(Self.display($0.path)), "branch": .string($0.branch)])
        } ?? .null
        let ask: JSONValue = model.asks[tab.id].map { request in
            // Its kind and since only: never what it asks, which may hold a command, a path or a secret's name.
            .object(["kind": .string(CoralData.askKind(request.content).rawValue),
                     "since": tab.since.map { .string(ModData.iso($0)) } ?? .null])
        } ?? .null
        // Who started it (a tab id) and the start of its task, scrubbed like the title.
        let startedBy: JSONValue = tab.startedBy.map(JSONValue.string) ?? .null
        let startedTask: JSONValue = tab.startedTask.map { JSONValue.string(Self.clip(SecretScrub.cached($0), 2_000)) } ?? .null
        // AS9: a snooze's time; "indefinitely" until woken.
        let snoozedUntil: JSONValue = model.snoozeTime(tab.id).map { .string($0 == .distantFuture ? "indefinitely" : ModData.iso($0)) } ?? .null
        let settledAt: JSONValue = model.putAwayAt(tab.id).map { .string(ModData.iso($0)) } ?? .null
        let pairValue: JSONValue = pair.map { .object(["with": .string($0.with), "side": .string($0.side), "zoomed": .bool($0.zoomed)]) } ?? .null
        return .object([
            "id": .string(tab.id), "project": .string(tab.projectID), "group": tab.groupID.map(JSONValue.string) ?? .null,
            "index": .number(Double(index)), "kind": .string(tab.isAgent ? "agent" : "terminal"), "agent": .string(tab.kind.rawValue),
            "name": .string(Self.clip(SecretScrub.cached(tab.agentName), limits.title)),
            "title": .string(Self.clip(SecretScrub.cached(tab.title), limits.title)),
            "model": tab.model.map(JSONValue.string) ?? .null,
            "status": tab.isAgent ? .string(tab.status.rawValue) : .null,
            "since": tab.since.map { .string(ModData.iso($0)) } ?? .null,
            "pinned": .bool(tab.pinned), "branch": .string(tab.branch), "worktree": worktree,
            // Put away on this window (herdr's `settled`, `settled_at`), still running.
            "settled": .bool(model.isPutAway(tab.id)), "settledAt": settledAt, "snoozedUntil": snoozedUntil,
            // Where Coral started it (its worktree or the project), never what a shell inside says of itself.
            "folder": launch.map { .string(Self.display($0.workingFolder)) } ?? .null,
            "open": .bool(tab.id == model.selectedTabID),
            "pair": pairValue,
            "ask": ask,
            "servers": .array(servers.compactMap { server in
                Int(server.port.trimmingCharacters(in: CharacterSet(charactersIn: ":"))).map {
                    .object(["port": .number(Double($0)), "label": .string(Self.clip(SecretScrub.cached(server.label), 200))])
                }
            }),
            "startedBy": startedBy, "startedTask": startedTask,
            "handedOffTo": tab.handedOffTo.map(JSONValue.string) ?? .null,
            "continuedFrom": tab.continuedFrom.map(JSONValue.string) ?? .null,
        ])
    }

    private func focus(_ window: Window) -> JSONValue {
        let model = window.model
        let tab = model.selectedTabID
        var side: JSONValue = .null
        if let tab {
            if let split = model.split(of: tab) { side = .string(split.left == tab ? "left" : "right") } else { side = .string("only") }
        }
        return .object([
            "project": .string(model.selectedProjectID), "tab": tab.map(JSONValue.string) ?? .null, "side": side,
            "agent": (window.agent ?? model.selectedTab.flatMap { $0.isAgent ? $0.id : nil }).map(JSONValue.string) ?? .null,
            "overview": .bool(tab == nil),
            "window": .object(["width": .number(window.width), "height": .number(window.height), "fullScreen": .bool(window.fullScreen),
                               "active": .bool(window.active), "appearance": .string(window.dark ? "dark" : "light")]),
        ])
    }

    private func app(_ window: Window) -> JSONValue {
        // The names a view may run (docs/39 section 3): never one Coral keeps from views.
        let commands = CoralAction.Name.allCases.filter { $0.fromViews != .never }.map { name -> JSONValue in
            .object(["name": .string(name.rawValue), "args": .array(name.arguments.map(JSONValue.string)),
                     "title": .string(CommandList.entry(for: name)?.title ?? name.rawValue)])
        }
        return .object(["layout": .string(window.layout), "layouts": .array(window.layouts.map(JSONValue.string)),
                        "commands": .array(commands), "keys": .array([]), "themes": .array([]), "agents": trackedAgents()])
    }

    /// `app.agents`, read again when the agents on this Mac, their models or the Default agent change: what it read is
    /// observed, and a change makes `app` be built again as a window's facts do.
    private func trackedAgents() -> JSONValue {
        withObservationTracking { Self.knownAgents() } onChange: { [weak self] in
            Task { @MainActor in self?.windowChanged() }
        }
    }

    /// `app.agents` (K10, herdr's `knownAgents`): every kind Coral starts, whether it is on this Mac, whether it is the
    /// start card's choice, and its models (the model chip's lists). What `run("agent.start", { kind, model })` takes.
    static var knownAgents: @MainActor () -> JSONValue = {
        let catalog = AgentCatalog.shared
        // The start card's own rule, not a copy of it.
        let chosen = TabStarter.defaultKind(settings: .shared, lastStarts: .shared, catalog: catalog)
        let isDefault = { (kind: AgentKind) in chosen == kind }
        return ModWorkspaceData.agentsValue(installed: Set(catalog.installed.map(\.kind)), models: catalog.models, isDefault: isDefault)
    }

    /// The list `app.agents` holds, in Coral's order: names and ids only, each id one `AgentModelLists.isSafeID` takes.
    static func agentsValue(installed: Set<AgentKind>, models: [AgentKind: ModelList], isDefault: (AgentKind) -> Bool) -> JSONValue {
        .array(ModAgentStarts.kinds.map { kind in
            let list = (models[kind]?.options ?? []).filter { AgentModelLists.isSafeID($0.id) }.prefix(64).map { option -> JSONValue in
                .object(["id": .string(option.id), "name": .string(SecretScrub.cached(String(option.name.prefix(80))))])
            }
            return .object(["kind": .string(kind.rawValue), "name": .string(kind.displayName), "installed": .bool(installed.contains(kind)),
                            "isDefault": .bool(installed.contains(kind) && isDefault(kind)), "models": .array(Array(list))])
        })
    }

    // MARK: Pieces

    /// A project's tabs as an `each` entry reads them, in the sidebar's order. Its branch is the tab's own; the name is
    /// scrubbed like a title.
    static func feedTabs(_ model: any WorkspaceReading, project: String) -> [ModDataFeed.Tab] {
        order(model, project: project).map {
            ModDataFeed.Tab(id: $0.id, agent: $0.isAgent, branch: $0.branch, name: SecretScrub.cached($0.agentName))
        }
    }

    /// Where Coral started a tab, with its project's folder: its worktree or the project's own folder. What a shell in
    /// it says of itself is never used: a program could say anything.
    static func tabFolder(_ model: any WorkspaceReading, tab id: String) -> (project: String, folder: String)? {
        guard let tab = model.tabs.first(where: { $0.id == id }),
              let project = model.projects.first(where: { $0.id == tab.projectID })?.folder else { return nil }
        return (project, model.launches[id]?.workingFolder ?? project)
    }

    /// A project's tabs in the sidebar's order; a tab the sidebar can't place goes last (as `CoralData` does).
    static func order(_ model: any WorkspaceReading, project: String) -> [TabItem] {
        var ordered = model.sidebarOrder(project)
        let placed = Set(ordered.map(\.id))
        ordered += model.tabs(in: project).filter { !placed.contains($0.id) }
        return ordered
    }

    /// The branch of the project's own folder, as a tab started there says it; nil when none does.
    static func projectBranch(_ tabs: [TabItem], launches: [String: TabLaunch]) -> JSONValue {
        tabs.first { launches[$0.id]?.worktree == nil && !$0.branch.isEmpty }.map { .string($0.branch) } ?? .null
    }

    /// A path as the person reads it: `~/…` under their home. Only for showing.
    static func display(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

}

/// A window's key, carried into an observation's change handler; only read back on the main actor.
private struct WindowKey: @unchecked Sendable { let value: AnyHashable }

private extension JSONValue {
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
}
