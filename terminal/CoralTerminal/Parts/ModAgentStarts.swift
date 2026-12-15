import AppKit
import CoralKit
import CoralParts
import Foundation
import GRDB

/// What a start needs from a window (K10): its model, the start card's choice, the starter and Coral's composer.
/// `WorkspaceWindowController` is one; tests stand one in.
@MainActor
protocol ModStartHost: AnyObject {
    /// What `PartsManager.window(ofCopy:)` names it by, as `ModActionWindow.modWindowID`.
    var modWindowID: AnyHashable { get }
    var startWorkspace: any WorkspaceReading { get }
    /// The start card's agent (`TabStarter.defaultKind`): Settings' Default agent, the last one, the first one here.
    func defaultAgentKind() -> AgentKind?
    /// Opens the tab and starts the agent through the app's own path (`TabStarter.startForMod`).
    func startForMod(_ start: ModStart) async -> ModStartOutcome
    /// Coral's ⌘N composer, filled in from the offer; false when it can't show now (one is up already, a start is in
    /// flight).
    func offerStart(_ offer: ModStartOffer) -> Bool
    /// The offer Coral's composer holds now, if any.
    var shownOffer: ModStartOffer.ID? { get }
}

/// `run("agent.start", { kind?, model?, task?, where?, branch?, from?, project?, group? })` read strictly (docs/39
/// section 12.2.1). No argv, flags, environment, tab name or folder: Coral builds the command itself from the person's
/// permissions (`StartCommand.make`), so a key it doesn't know is refused with words, never dropped.
struct ModStartRequest: Equatable {
    enum Where: Equatable {
        case project, worktree
        case tab(String)
    }

    /// Nil: the start card's choice ("default" or left out).
    var kind: AgentKind?
    var model: String?
    /// Cleaned (`AgentSendText.clean`): no controls but line breaks and tabs, nothing hidden. Nil: no message.
    var task: String?
    var place: Where = .project
    var branch: String?
    var from: String?
    var project: String?
    var group: String?

    static let keys = ["kind", "model", "task", "where", "branch", "from", "project", "group"]
    /// What a mod's task may not start with (after spaces): the agents' own command marks.
    static let commandStarts: Set<Character> = ["/", "!", "@", "#"]

    /// herdr's names for the same kinds, so a mod written for `knownAgents()` reads as it does there.
    static let kindNames: [String: AgentKind] = [
        "claudeCode": .claudeCode, "claude": .claudeCode, "claude-code": .claudeCode, "codex": .codex, "copilot": .copilot,
        "openCode": .openCode, "opencode": .openCode, "antigravity": .antigravity, "agy": .antigravity,
    ]

    static func read(_ args: [String: JSONValue]) -> Result<ModStartRequest, ModData.Failure> {
        func fail(_ why: String) -> Result<ModStartRequest, ModData.Failure> { .failure(ModData.Failure(why)) }
        // K12a: herdr's `machine` on a start is this Mac; another is refused in plain words.
        var args = args
        if let other = ModMachine.take("machine", from: &args) { return fail(other) }
        for key in args.keys.sorted() where !keys.contains(key) {
            switch key {
            case "argv", "command", "args", "flags", "env", "environment", "cmd", "permissionMode", "dangerouslySkipPermissions":
                return fail("Coral starts the agent itself, with your permission settings; \(PartFinding.plain(key, limit: 32)) isn't taken")
            case "name", "title":
                return fail("a mod doesn't name the tab: its title comes from the task, as Coral's own starts do")
            case "folder", "cwd", "path":
                return fail("a mod names no folder: use where: \"project\", \"worktree\" or { tab }")
            default:
                return fail("agent.start takes \(keys.joined(separator: ", ")), not \(PartFinding.plain(key, limit: 32))")
            }
        }
        var request = ModStartRequest()
        func text(_ key: String, limit: Int) -> Result<String?, ModData.Failure> {
            switch args[key] {
            case nil, .null?: return .success(nil)
            case .string(let value)?:
                guard !value.isEmpty, value.utf8.count <= limit else { return .failure(ModData.Failure("\(key) is 1 to \(limit) characters")) }
                return .success(value)
            default: return .failure(ModData.Failure("\(key) is text"))
            }
        }
        switch text("kind", limit: 40) {
        case .failure(let failure): return .failure(failure)
        case .success(let kind?) where kind != "default":
            guard let known = kindNames[kind] else {
                return fail("Coral doesn't start \(PartFinding.plain(kind, limit: 40)) agents: it starts claudeCode, codex, copilot, openCode and antigravity (data.app.agents)")
            }
            request.kind = known
        case .success: break
        }
        switch text("model", limit: 200) {
        case .failure(let failure): return .failure(failure)
        case .success(let model):
            if let model, !AgentModelLists.isSafeID(model) { return fail("model is an id from data.app.agents[i].models") }
            request.model = model
        }
        switch args["task"] {
        case nil, .null?: break
        case .string(let raw)?:
            guard !raw.unicodeScalars.contains("\u{0}") else { return fail("task holds a NUL") }
            let cleaned = AgentSendText.clean(raw).text
            guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return fail("task is empty once cleaned; leave it out to start with no message")
            }
            guard cleaned.utf8.count <= ModAgentStarts.taskBytes else { return fail("task is at most \(ModAgentStarts.taskBytes / 1024) KB") }
            // An agent reads these first as its own: a slash command, a shell line, a file to read in, a memory to write.
            // Claude Code trims before it looks, so no leading space would stop one. A person may type one; a mod not.
            if let first = cleaned.trimmingCharacters(in: .whitespacesAndNewlines).first, ModStartRequest.commandStarts.contains(first) {
                return fail("task can't start with \(first): the agent would run it as a command, not read it as a message")
            }
            request.task = cleaned
        default: return fail("task is text")
        }
        switch args["where"] {
        case nil, .null?, .string("project")?: request.place = .project
        case .string("worktree")?: request.place = .worktree
        case .object(let fields)? where fields.keys.sorted() == ["tab"]:
            guard let tab = fields["tab"]?.string, !tab.isEmpty, tab.utf8.count <= 128 else { return fail("where: { tab } names a tab's id") }
            request.place = .tab(tab)
        default: return fail("where is \"project\", \"worktree\" or { tab }")
        }
        for key in ["branch", "from"] {
            switch text(key, limit: Worktrees.branchBytes) {
            case .failure(let failure): return .failure(failure)
            case .success(nil): continue
            case .success(let value?):
                guard request.place == .worktree else { return fail("\(key) goes with where: \"worktree\"") }
                if key == "from", value == "HEAD" { continue }
                if let problem = Worktrees.branchProblem(value) { return fail("\(key): \(problem)") }
                if key == "branch" { request.branch = value } else { request.from = value }
            }
        }
        for key in ["project", "group"] {
            switch text(key, limit: 128) {
            case .failure(let failure): return .failure(failure)
            case .success(let value): if key == "project" { request.project = value } else { request.group = value }
            }
        }
        return .success(request)
    }

    /// What the power log says: the kind, the place, lengths. Never the task or the branch.
    var summary: String {
        let place = switch place {
        case .project: "project folder"
        case .worktree: "new worktree"
        case .tab: "a tab's folder"
        }
        var words = [kind?.displayName ?? "default agent", place]
        if let task { words.append("task \(task.utf8.count) bytes") }
        if let branch { words.append("branch \(branch.utf8.count) bytes") }
        return words.joined(separator: " · ")
    }
}

/// What the person settled on Coral's composer: the mod's fill or their own changes.
struct ModStartChoice: Equatable {
    var task: String
    var kind: AgentKind
    var model: String?
    var worktree: Bool
    var group: String?
    var newGroup = false
}


/// A start a mod asked for that waits on Coral's composer (K10b.1, K10b.2): what fills it, the lines Coral draws above
/// the task, and the two ways it ends (the person's Start, or the composer closed). Ends once; its ends are dropped
/// then, so nothing it held is kept alive.
@MainActor
final class ModStartOffer: Identifiable {
    let id = UUID()
    let mod: String
    /// As Coral draws it (`ModSender`): never one that passes for Coral's or GitHub's.
    let modName: String
    let projectID: String
    /// Cleaned, secret-looking runs masked (`SecretScrub`): what the composer shows; the person may type over it.
    let task: String
    let kind: AgentKind?
    let model: String?
    let worktree: Bool
    /// The branch the mod named, nil for Coral's `wt/<slug>`.
    let branch: String?
    let from: String?
    /// A `{ tab }` start's tab; its folder is checked again on Start.
    let tab: String?
    let group: String?
    /// The mod's first start in this project: its Start is the yes for the ones after.
    let firstUse: Bool
    /// Where it starts when that isn't the project open in the window, or is a tab's folder: "in web-app", "in
    /// Claude 2's folder". Nil for the open project's own folder.
    let place: String?
    fileprivate(set) var settled = false
    fileprivate var onStart: (@MainActor (ModStartChoice) async -> String?)?
    fileprivate var onClose: (@MainActor () -> Void)?

    init(mod: String, modName: String, projectID: String, task: String, kind: AgentKind?, model: String?, worktree: Bool,
         branch: String?, from: String?, tab: String?, group: String?, firstUse: Bool, place: String? = nil) {
        self.mod = mod
        // Printed in Coral's quotes on the composer: no quote marks of its own, and never an app's or Coral's name, as on
        // the action card (V1.6 security audit).
        self.modName = ModFiles.displayName(ModConsentText.name(modName))
        self.projectID = projectID
        self.task = task
        self.kind = kind
        self.model = model
        self.worktree = worktree
        self.branch = branch
        self.from = from
        self.tab = tab
        self.group = group
        self.firstUse = firstUse
        self.place = place
    }

    /// "From mod “Kanban” · 12 lines", with "· in web-app" when it starts elsewhere: the words aren't the person's.
    var sourceLine: String {
        let lines = task.isEmpty ? 0 : task.split(separator: "\n", omittingEmptySubsequences: false).count
        let count = lines == 0 ? "no message" : lines == 1 ? "1 line" : "\(lines) lines"
        let from = modName == ModFiles.displayName("") ? "From a mod" : "From mod “\(modName)”"
        return "\(from) · \(count)" + (place.map { " · \($0)" } ?? "")
    }

    /// The first-use line: the consent, folded into the composer (D4), naming the project when it isn't the open one.
    var firstUseLine: String {
        "First start from \(modName)\(place.map { " " + $0 } ?? ""). Next time its buttons start agents with no message right away."
    }

    /// The worktree chip's branch: the mod's, else Coral's `wt/<slug>`.
    func branchShown(task: String) -> String { branch ?? "wt/" + Worktrees.slug(task, empty: "agent") }

    /// The person's Start: checked again, then started. Nil when the tab opened; else why not, in words.
    func start(_ choice: ModStartChoice) async -> String? {
        guard !settled, let onStart else { return "this start was already answered" }
        settled = true
        self.onStart = nil
        onClose = nil
        return await onStart(choice)
    }

    /// Esc, ⌘N, a click on the dim, another composer: nothing starts.
    func close() {
        guard !settled, let onClose else { return }
        settled = true
        self.onClose = nil
        onStart = nil
        onClose()
    }
}

/// What Coral keeps of mods' starts across launches (K10): the person's first-use yes per mod and project (with the
/// grant it was given under, so a yes taken back and given again asks once more), and the tabs each mod started, so
/// "8 open" holds across a restart. The app's is `terminal.sqlite` (migration `mod_starts`); tests use memory.
protocol ModStartStore: AnyObject, Sendable {
    /// The grant the first-use yes was given under; nil when none.
    func startYes(mod: String, project: String) -> String?
    /// Nil takes it back.
    func setStartYes(_ grant: String?, mod: String, project: String)
    func startedTabs(mod: String, project: String) -> [String]
    func addStartedTab(_ tab: String, mod: String, project: String)
    /// Keeps only these of the mod's tabs in the project (the rest closed).
    func keepStartedTabs(_ tabs: Set<String>, mod: String, project: String)
    /// Everything kept for the mod: only when the mod is gone or its yes taken back.
    func forgetStarts(mod: String)
}

final class MemoryStartStore: ModStartStore, @unchecked Sendable {
    private let lock = NSLock()
    private var yes: [String: String] = [:]
    private var tabs: [String: [String]] = [:]

    func startYes(mod: String, project: String) -> String? { lock.withLock { yes[mod + "\u{0}" + project] } }
    func setStartYes(_ grant: String?, mod: String, project: String) { lock.withLock { yes[mod + "\u{0}" + project] = grant } }
    func startedTabs(mod: String, project: String) -> [String] { lock.withLock { tabs[mod + "\u{0}" + project] ?? [] } }
    func addStartedTab(_ tab: String, mod: String, project: String) { lock.withLock { tabs[mod + "\u{0}" + project, default: []].append(tab) } }
    func keepStartedTabs(_ keep: Set<String>, mod: String, project: String) {
        lock.withLock { tabs[mod + "\u{0}" + project] = tabs[mod + "\u{0}" + project]?.filter(keep.contains) }
    }
    func forgetStarts(mod: String) {
        lock.withLock {
            yes = yes.filter { !$0.key.hasPrefix(mod + "\u{0}") }
            tabs = tabs.filter { !$0.key.hasPrefix(mod + "\u{0}") }
        }
    }
}

extension TerminalDatabase: ModStartStore {
    func startYes(mod: String, project: String) -> String? {
        (try? writer.read { db in
            try String.fetchOne(db, sql: "SELECT grant_key FROM mod_start_yes WHERE mod = ? AND project = ?", arguments: [mod, project])
        }) ?? nil
    }

    func setStartYes(_ grant: String?, mod: String, project: String) {
        try? writer.write { db in
            if let grant {
                try db.execute(sql: "INSERT OR REPLACE INTO mod_start_yes (mod, project, grant_key, time) VALUES (?, ?, ?, ?)",
                               arguments: [mod, project, grant, Date().timeIntervalSince1970])
            } else {
                try db.execute(sql: "DELETE FROM mod_start_yes WHERE mod = ? AND project = ?", arguments: [mod, project])
            }
        }
    }

    func startedTabs(mod: String, project: String) -> [String] {
        (try? writer.read { db in
            try String.fetchAll(db, sql: "SELECT tab FROM mod_start_tab WHERE mod = ? AND project = ? ORDER BY time", arguments: [mod, project])
        }) ?? []
    }

    func addStartedTab(_ tab: String, mod: String, project: String) {
        try? writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO mod_start_tab (mod, project, tab, time) VALUES (?, ?, ?, ?)",
                           arguments: [mod, project, tab, Date().timeIntervalSince1970])
        }
    }

    func keepStartedTabs(_ keep: Set<String>, mod: String, project: String) {
        let gone = Set(startedTabs(mod: mod, project: project)).subtracting(keep)
        guard !gone.isEmpty else { return }
        try? writer.write { db in
            for tab in gone {
                try db.execute(sql: "DELETE FROM mod_start_tab WHERE mod = ? AND project = ? AND tab = ?", arguments: [mod, project, tab])
            }
        }
    }

    func forgetStarts(mod: String) {
        try? writer.write { db in
            for table in ["mod_start_yes", "mod_start_tab"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE mod = ?", arguments: [mod])
            }
        }
    }

    /// K10: the tables of `ModStartStore`. Registered by `TerminalDatabase.migrator` as `mod_starts`.
    static func createModStarts(_ db: Database) throws {
        try db.create(table: "mod_start_yes") { t in
            t.column("mod", .text).notNull()
            t.column("project", .text).notNull()
            t.column("grant_key", .text).notNull()
            t.column("time", .double).notNull()
            t.primaryKey(["mod", "project"])
        }
        try db.create(table: "mod_start_tab") { t in
            t.column("mod", .text).notNull()
            t.column("project", .text).notNull()
            t.column("tab", .text).notNull()
            t.column("time", .double).notNull()
            t.primaryKey(["mod", "tab"])
        }
    }
}

/// A start's place in the counts from the moment it is admitted until it opened a tab or ended (K10): starts in
/// flight count toward the 8 open tabs and 8 worktrees, so concurrent presses can't pass them together.
@MainActor
final class ModStartReservation {
    let place: String
    let worktree: Bool
    private var held = true

    fileprivate init(place: String, worktree: Bool) {
        self.place = place
        self.worktree = worktree
    }

    func release() {
        guard held else { return }
        held = false
        ModAgentStarts.release(self)
    }
}

/// K10 · starting agents from a mod (docs/39 section 12.2.4, rules 1 to 10, in order):
///
/// 1. Only a press, a menu item or a mod command (`ModActivationRules.starting`).
/// 2. The copy's window, on screen, with no agent's question up there.
/// 3. The broker (`checkStart`): `agents: ["start"]`, the yes for these powers in the target project, not paused; and
///    no company rules that refuse starts.
/// 4. The copy's project, or one where the mod has its yes; never one a view added, never Home.
/// 5. A kind on this Mac, a model from its list, a group of that project, a tab of it in its folder or a listed worktree.
/// 6. A task cleaned, 1 byte to 32 KB. 7, 8. A branch and a `from` held to `Worktrees.branchProblem`, then git.
/// 9. Counts: 4 a press, one composer a press, 6 a minute, 30 an hour, 8 open tabs (kept across launches) and 8 of
///    Coral's worktrees of the repo on disk, with starts in flight counted; 30 s of quiet after the person closed its
///    composer.
/// 10. Every refusal answers `onResult` and is logged; 3 to 9 count toward the pause, but for the person's own timing.
///
/// Every check of 1 to 5 runs again right before the tab opens (after the async look for agents, and on the person's
/// Start). A start with a message, and a mod's first start in a project, wait on Coral's composer and the person's
/// Start; one with no message after that opens at once, toasting the mod's name. Every start goes through
/// `TabStarter.startForMod` and the person's own permissions: no argv, flags or environment from the mod ever.
@MainActor
enum ModAgentStarts {
    /// The kinds Coral starts, in its own order (`app.agents`).
    /// Not pi: no Coral guard reaches it and it asks before nothing, so an agent or mod bound by Coral's rules could
    /// hand its work to pi to get around them. The person starts pi from New agent.
    nonisolated static let kinds: [AgentKind] = [.claudeCode, .codex, .copilot, .openCode, .antigravity]
    nonisolated static let taskBytes = 32 * 1024
    static let perMinute = 6
    static let perHour = 30
    static let openTabs = 8
    static let worktreesKept = 8
    static var quiet: TimeInterval = 30

    static var hosts: @MainActor () -> [any ModStartHost] = { WorkspaceWindowController.all }
    static var broker: @MainActor () -> PartBroker = { .shared }
    static var store: ModStartStore = TerminalSettings.shared.database ?? MemoryStartStore()
    /// What is on this Mac and each kind's model ids; read once the first look ended.
    static var catalog: @MainActor () async -> (installed: Set<AgentKind>, models: [AgentKind: [String]]) = {
        let catalog = AgentCatalog.shared
        if !catalog.hasLoaded { await catalog.refreshNow() }
        return (Set(catalog.installed.map(\.kind)), catalog.models.mapValues { $0.options.map(\.id) })
    }
    /// F.8: company rules Coral can't read refuse every start.
    static var refusesStarts: @MainActor () -> Bool = { PermissionsStore.app.refusesAgentStarts() }
    static var stillMay: @MainActor (ModEffectContext) -> String? = { ModWindowActions.liveStillMay($0) }
    static var now: () -> Date = { Date() }
    static var log: @MainActor (_ mod: String, _ line: String) -> Void = { _, _ in }
    /// Coral's worktrees of the project's repo on disk now (`git worktree list` under Coral's root).
    static var worktreesOnDisk: @MainActor (_ projectFolder: String) async -> Int = liveWorktreesOnDisk
    static let liveWorktreesOnDisk: @MainActor (_ projectFolder: String) async -> Int = { folder in
        await Worktrees.coralWorktreeCount(projectFolder: folder, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    private static var stamps: [String: [Date]] = [:]
    private static var quietUntil: [String: Date] = [:]
    /// The composer each mod fills now, if any.
    private static var offers: [String: ModStartOffer] = [:]
    /// Starts admitted and not yet ended, by mod and project's real folder, and those that make a worktree.
    private static var inFlight: [String: Int] = [:]
    private static var inFlightWorktrees: [String: Int] = [:]

    static func register(_ manager: PartsManager) {
        let folder = manager.folder
        log = { mod, line in PartFiles.log(line + "\n", for: mod, in: folder) }
        manager.whenRemoved { mod in store.forgetStarts(mod: mod) }
    }

    #if DEBUG
    static let sampleTask = """
    Fix login redirect loop (card #412)
    Users who sign in from /settings land back on /login.
    Steps:
    1. Sign out, then open /settings.
    2. Sign in with email and password.
    3. The page reloads /login again and again.
    Expected: back on /settings after sign in.
    Likely in auth/redirect.ts, in safeNext().
    Tests: auth.redirect.test.ts covers the plain case only.
    Add a test for a next= that points back at /login.
    Keep the fix small; no new dependencies.
    Card: kanban://core-api/412
    """

    /// `-SampleModStart message|first` (SampleMenu): Coral's composer filled by a made-up "Kanban" mod in the open
    /// project, for looking and captures (Figma K10b.1, K10b.2). Nothing it holds can start: a sample project runs nothing.
    static func showSample(firstUse: Bool) {
        guard let host = hosts().first, let project = host.startWorkspace.selectedProject else { return }
        let offer = ModStartOffer(mod: "kanban", modName: "Kanban", projectID: project.id, task: sampleTask, kind: .claudeCode, model: nil,
                                  worktree: true, branch: "fix/login-412", from: nil, tab: nil, group: nil, firstUse: firstUse)
        offer.onStart = { _ in "a sample start runs nothing" }
        guard host.offerStart(offer) else { return }
        // `-SampleModStartShot PATH.png`: the window drawn into a picture a moment later, even under other windows.
        if let path = LaunchArgument.string("SampleModStartShot"), path.hasPrefix("/"), path.hasSuffix(".png"),
           let view = (host as? WorkspaceWindowController)?.window.contentView {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
    }
    #endif

    /// Tests start clean.
    static func reset() {
        stamps = [:]
        quietUntil = [:]
        offers = [:]
        inFlight = [:]
        inFlightWorktrees = [:]
    }

    fileprivate static func release(_ reservation: ModStartReservation) {
        inFlight[reservation.place] = max(0, (inFlight[reservation.place] ?? 0) - 1)
        if reservation.worktree { inFlightWorktrees[reservation.place] = max(0, (inFlightWorktrees[reservation.place] ?? 0) - 1) }
    }

    /// The first-use yes for this mod in this project, under its current grant. One under an older grant is dropped.
    static func hasYes(_ manifest: PartManifest, project folder: String) -> Bool {
        guard let real = RealPath.of(folder), let grant = broker().startGrantKey(manifest, project: folder) else { return false }
        guard let kept = store.startYes(mod: manifest.id, project: real) else { return false }
        if kept != grant { store.setStartYes(nil, mod: manifest.id, project: real) }
        return kept == grant
    }

    static func recordYes(_ manifest: PartManifest, project folder: String) {
        guard let real = RealPath.of(folder), let grant = broker().startGrantKey(manifest, project: folder) else { return }
        store.setStartYes(grant, mod: manifest.id, project: real)
    }

    /// Why the copy's window can't take a start now: gone, hidden, or an agent's question up there (rule 2).
    private static func windowProblem(_ context: ModEffectContext, toast: Bool) -> String? {
        guard let key = context.window, let window = ModWindowActions.windows().first(where: { $0.modWindowID == key }) else {
            return "the view is in no window now"
        }
        guard window.isShownForMods else { return "the window isn't on screen, or Coral is hidden" }
        if window.askIsUp {
            if toast { window.showModToast(Toast(text: "Not started: answer the agent's question first."), action: nil) }
            return "answer the agent's question first"
        }
        return nil
    }

    /// Rules 1 to 3 again, right before the tab opens: the mod the same and on, the window, the broker, company rules.
    /// The reason, and whether the broker logged it already.
    private static func recheck(_ context: ModEffectContext, folder: String, summary: String) -> (why: String, logged: Bool)? {
        if let why = stillMay(context) { return (why, false) }
        if let why = windowProblem(context, toast: true) { return (why, false) }
        if case .failure(let refusal) = broker().checkStart(context.manifest, project: folder, summary: summary) { return (refusal.reason, true) }
        if refusesStarts() { return ("your company's settings don't let agents start now", false) }
        return nil
    }

    /// One `agent.start`, from `run(…)` or a press's `action`. Refusals before anything async come back here (and to
    /// `onResult`); the rest, and how the start went, go to `onResult` and the logs.
    static func run(_ args: [String: JSONValue], context: ModEffectContext, onResult: String?) -> ModEffectOutcome {
        let mod = context.mod
        let answer: @MainActor (JSONValue) -> Void = { payload in if let onResult { _ = context.answer(onResult, payload) } }
        func refused(_ why: String, counts: Bool, summary: String = "start", logged: Bool = false) -> ModEffectOutcome {
            if !logged { broker().refuseStart(mod, summary: summary, reason: why, counts: counts) }
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
            return .refused(why)
        }
        // 1. The person's press, menu item or command (admitted already; held here too, as the rule is this lane's).
        guard let grant = context.activation, ModActivationRules.starting.contains(grant.kind), !context.stale else {
            return refused("only a press, a menu item or a mod command starts an agent", counts: false)
        }
        // 2. The copy's window, shown, no agent's question up there.
        if let why = windowProblem(context, toast: true) { return refused(why, counts: false) }
        guard let key = context.window, let host = hosts().first(where: { $0.modWindowID == key }) else {
            return refused("the view is in no window now", counts: false)
        }
        // 3 to 9, in order.
        let request: ModStartRequest
        switch ModStartRequest.read(args) {
        case .success(let read): request = read
        // K12a: another machine is a herdr mod's ordinary words, not a power asked out of turn: it doesn't count toward
        // the pause, as the broker's own refusal doesn't.
        case .failure(let failure): return refused(failure.reason, counts: !failure.reason.hasPrefix(ModMachine.noOthers))
        }
        let summary = request.summary
        let model = host.startWorkspace
        guard let projectID = request.project ?? context.project else { return refused("the view shows no project", counts: false, summary: summary) }
        guard let project = model.projects.first(where: { $0.id == projectID }) else {
            return refused("there is no project \(PartFinding.plain(projectID, limit: 40)) in this window", counts: true, summary: summary)
        }
        if model.isHome(projectID) { return refused("agents never start in Home", counts: true, summary: summary) }
        guard let folder = project.folder, let real = RealPath.of(folder) else {
            return refused("a sample project starts nothing", counts: false, summary: summary)
        }
        // Never where a view added the project, its own copy's included: a mod can't widen its reach that way.
        if broker().isAddedByView(real) {
            return refused("a project a view added gets no starts from mods", counts: true, summary: summary)
        }
        if case .failure(let refusal) = broker().checkStart(context.manifest, project: folder, summary: summary) {
            return refused(refusal.reason, counts: refusal.counts, summary: summary, logged: true)
        }
        if refusesStarts() { return refused("your company's settings don't let agents start now", counts: false, summary: summary) }
        if let group = request.group, model.group(group)?.projectID != projectID {
            return refused("there is no group \(PartFinding.plain(group, limit: 40)) in that project", counts: true, summary: summary)
        }
        if case .tab(let tab) = request.place, model.tabs.first(where: { $0.id == tab })?.projectID != projectID {
            return refused("there is no tab \(PartFinding.plain(tab, limit: 40)) in that project", counts: true, summary: summary)
        }
        let time = now()
        if let until = quietUntil[mod], time < until {
            // The person's own Esc and their next press: their timing, never toward the pause.
            return refused("the person closed this mod's last start; the next waits \(Int(quiet)) s", counts: false, summary: summary)
        }
        if let offer = offers[mod], offer.settled || !hosts().contains(where: { $0.shownOffer == offer.id }) { offers[mod] = nil }
        if offers[mod] != nil { return refused("a start of this mod waits on Coral's composer already", counts: false, summary: summary) }
        let recent = (stamps[mod] ?? []).filter { time.timeIntervalSince($0) < 3600 }
        stamps[mod] = recent
        if recent.filter({ time.timeIntervalSince($0) < 60 }).count >= perMinute {
            return refused("more than \(perMinute) starts a minute", counts: true, summary: summary)
        }
        if recent.count >= perHour { return refused("more than \(perHour) starts an hour", counts: true, summary: summary) }
        let place = mod + "\u{0}" + real
        if openStarted(mod: mod, project: real) + (inFlight[place] ?? 0) >= openTabs {
            return refused("\(openTabs) tabs this mod started are open in this project", counts: true, summary: summary)
        }
        stamps[mod, default: []].append(time)
        let worktree = request.place == .worktree
        inFlight[place, default: 0] += 1
        if worktree { inFlightWorktrees[place, default: 0] += 1 }
        let reservation = ModStartReservation(place: place, worktree: worktree)
        Task { @MainActor in
            await settle(request, host: host, context: context, folder: folder, real: real, projectID: projectID, summary: summary,
                         reservation: reservation, answer: answer)
        }
        return .done
    }

    /// The rest, once the agents on this Mac are known: the kind, the model, a tab's folder, the worktrees on disk; then
    /// Coral's composer, or (every check run again first) the tab at once.
    private static func settle(_ request: ModStartRequest, host: any ModStartHost, context: ModEffectContext, folder: String, real: String,
                               projectID: String, summary: String, reservation: ModStartReservation,
                               answer: @escaping @MainActor (JSONValue) -> Void) async {
        let mod = context.mod
        func refused(_ why: String, counts: Bool, logged: Bool = false) {
            reservation.release()
            if !logged { broker().refuseStart(mod, summary: summary, reason: why, counts: counts) }
            log(mod, "agent.start was not done: \(PartFinding.plain(why, limit: 300))")
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
        }
        let found = await catalog()
        let kind: AgentKind
        if let asked = request.kind {
            guard found.installed.contains(asked) else { return refused("\(asked.displayName) isn't on this Mac", counts: true) }
            kind = asked
        } else {
            guard let chosen = host.defaultAgentKind(), found.installed.contains(chosen) else { return refused("no agent is on this Mac", counts: false) }
            kind = chosen
        }
        if let model = request.model, found.models[kind]?.contains(model) != true {
            return refused("not one of \(kind.displayName)'s models here", counts: true)
        }
        var tabFolder: String?
        var tabID: String?
        if case .tab(let tab) = request.place {
            tabID = tab
            switch await broker().tabFolder(tab, root: real) {
            case .success(let checked): tabFolder = checked
            case .failure(let refusal): return refused(refusal.reason, counts: refusal.counts)
            }
        }
        if request.place == .worktree, await worktreesOnDisk(folder) + (inFlightWorktrees[reservation.place] ?? 1) - 1 >= worktreesKept {
            return refused("\(worktreesKept) of Coral's worktrees of this project are on disk", counts: true)
        }
        let name = ModSender(id: mod, name: context.manifest.name).name
        let firstUse = !hasYes(context.manifest, project: folder)
        let bytes = request.task?.utf8.count ?? 0
        let where_ = placeWords(host.startWorkspace, projectID: projectID, tab: tabID)
        if request.task != nil || firstUse {
            let offer = ModStartOffer(mod: mod, modName: name, projectID: projectID, task: request.task.map(SecretScrub.scrub) ?? "",
                                      kind: kind, model: request.model, worktree: request.place == .worktree, branch: request.branch,
                                      from: request.from, tab: tabID, group: request.group, firstUse: firstUse, place: where_)
            offer.onStart = { [weak offer] choice in
                guard let offer else {
                    reservation.release()
                    return "the composer went"
                }
                return await confirm(offer, choice, host: host, context: context, folder: folder, real: real, reservation: reservation,
                                     answer: answer)
            }
            offer.onClose = {
                reservation.release()
                offers[mod] = nil
                quietUntil[mod] = now().addingTimeInterval(quiet)
                broker().noteStart(mod, .declined, summary: summary, bytes: bytes)
                log(mod, "agent.start: the person closed Coral's composer")
                answer(.object(["ok": .bool(false), "error": .string("not started: you closed it")]))
            }
            // The person may have answered an agent's question or left meanwhile: the composer shows only when it can.
            if let problem = recheck(context, folder: folder, summary: summary) { return refused(problem.why, counts: false, logged: problem.logged) }
            guard host.offerStart(offer) else { return refused("Coral's composer is open already; nothing filled it", counts: false) }
            offers[mod] = offer
            broker().noteStart(mod, .offered, summary: summary, bytes: bytes)
            log(mod, "agent.start: Coral's composer shows it; nothing starts before the person's Start")
            return
        }
        // No composer: every check again, right before the tab opens.
        if let problem = recheck(context, folder: folder, summary: summary) { return refused(problem.why, counts: false, logged: problem.logged) }
        let place: ModStart.Place = switch request.place {
        case .project: .project
        case .worktree: .newWorktree(branch: request.branch, from: request.from)
        case .tab: .folder(tabFolder ?? folder)
        }
        let start = ModStart(kind: kind, model: request.model, task: "", place: place, projectID: projectID, groupID: request.group,
                             announcedBy: name, announcedIn: where_)
        finish(await host.startForMod(start), context: context, real: real, kind: kind, model: request.model, how: "started",
               summary: summary, bytes: 0, reservation: reservation, answer: answer)
    }

    /// "in web-app" when the project isn't the one the window shows; "in Claude 2's folder" for a `{ tab }` start.
    static func placeWords(_ model: any WorkspaceReading, projectID: String, tab: String?) -> String? {
        if let tab, let item = model.tabs.first(where: { $0.id == tab }) {
            return "in \(AgentSendText.name(item.isAgent ? item.agentName : item.title, limit: 40))'s folder"
        }
        guard projectID != model.selectedProjectID, let project = model.projects.first(where: { $0.id == projectID }) else { return nil }
        return "in \(AgentSendText.name(project.name, limit: 40))"
    }

    /// The person's Start on the composer: every check again (the mod may have changed, gone, been paused or lost its
    /// yes meanwhile; the window may be hidden or hold an agent's question), the yes kept, then the start. Nil when the
    /// tab opened.
    private static func confirm(_ offer: ModStartOffer, _ choice: ModStartChoice, host: any ModStartHost, context: ModEffectContext,
                                folder: String, real: String, reservation: ModStartReservation,
                                answer: @escaping @MainActor (JSONValue) -> Void) async -> String? {
        let mod = context.mod
        offers[mod] = nil
        let summary = [choice.kind.displayName, choice.worktree ? "new worktree" : offer.tab != nil ? "a tab's folder" : "project folder",
                       choice.task.isEmpty ? nil : "task \(choice.task.utf8.count) bytes",
                       choice.worktree ? offer.branch.map { "branch \($0.utf8.count) bytes" } : nil].compactMap { $0 }.joined(separator: " · ")
        func refused(_ why: String, counts: Bool, logged: Bool = false) -> String {
            reservation.release()
            if !logged { broker().refuseStart(mod, summary: summary, reason: why, counts: counts) }
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
            return why
        }
        if let problem = recheck(context, folder: folder, summary: summary) { return refused(problem.why, counts: false, logged: problem.logged) }
        let found = await catalog()
        guard found.installed.contains(choice.kind) else { return refused("\(choice.kind.displayName) isn't on this Mac", counts: false) }
        if openStarted(mod: mod, project: real) + (inFlight[reservation.place] ?? 1) - 1 >= openTabs {
            return refused("\(openTabs) tabs this mod started are open in this project", counts: false)
        }
        var startPlace: ModStart.Place = .project
        if choice.worktree {
            if await worktreesOnDisk(folder) >= worktreesKept {
                return refused("\(worktreesKept) of Coral's worktrees of this project are on disk", counts: false)
            }
            startPlace = .newWorktree(branch: offer.branch, from: offer.from)
        } else if let tab = offer.tab {
            // The tab's folder again, right before the start: it may have gone or changed while the composer was up.
            switch await broker().tabFolder(tab, root: real) {
            case .success(let checked): startPlace = .folder(checked)
            case .failure(let refusal): return refused(refusal.reason, counts: false)
            }
        }
        // Awaited above: once more, as the tab opens now.
        if let problem = recheck(context, folder: folder, summary: summary) { return refused(problem.why, counts: false, logged: problem.logged) }
        recordYes(context.manifest, project: folder)
        let start = ModStart(kind: choice.kind, model: choice.model, task: choice.task, place: startPlace, projectID: offer.projectID,
                             groupID: choice.group, newGroup: choice.newGroup, announcedBy: nil)
        let outcome = await host.startForMod(start)
        finish(outcome, context: context, real: real, kind: choice.kind, model: choice.model, how: "composer", summary: summary,
               bytes: choice.task.utf8.count, reservation: reservation, answer: answer)
        if case .failed(let why) = outcome { return why }
        return nil
    }

    private static func finish(_ outcome: ModStartOutcome, context: ModEffectContext, real: String, kind: AgentKind, model: String?,
                               how: String, summary: String, bytes: Int, reservation: ModStartReservation,
                               answer: @MainActor (JSONValue) -> Void) {
        let mod = context.mod
        switch outcome {
        case .started(let tab, let branch, _):
            store.addStartedTab(tab, mod: mod, project: real)
            reservation.release()
            broker().noteStart(mod, .started, summary: summary, bytes: bytes)
            log(mod, "agent.start ran: \(kind.displayName)" + (how == "composer" ? " after the person's Start" : ""))
            answer(.object(["ok": .bool(true), "tab": .string(tab), "kind": .string(kind.rawValue), "model": model.map(JSONValue.string) ?? .null,
                            "branch": branch.map(JSONValue.string) ?? .null, "how": .string(how)]))
        case .failed(let why):
            reservation.release()
            broker().noteStart(mod, .failed, summary: summary, reason: why, bytes: bytes)
            log(mod, "agent.start failed: \(PartFinding.plain(why, limit: 300))")
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
        }
    }

    /// The tabs a mod started in a project that are still open in some window (kept across launches); the closed ones
    /// are dropped.
    private static func openStarted(mod: String, project real: String) -> Int {
        let open = Set(hosts().flatMap { $0.startWorkspace.tabs.map(\.id) })
        let kept = store.startedTabs(mod: mod, project: real)
        let still = Set(kept).intersection(open)
        if still.count != kept.count, !hosts().isEmpty { store.keepStartedTabs(still, mod: mod, project: real) }
        return still.count
    }
}

extension WorkspaceWindowController: ModStartHost {
    var startWorkspace: any WorkspaceReading { actions.workspace }
    func defaultAgentKind() -> AgentKind? { starter.defaultKind() }
    func startForMod(_ start: ModStart) async -> ModStartOutcome { await starter.startForMod(start) }
    func offerStart(_ offer: ModStartOffer) -> Bool { ui.showComposer(model: actions.workspace, offer: offer) }
    var shownOffer: ModStartOffer.ID? { ui.composerShown ? ui.composerOffer?.id : nil }
}
