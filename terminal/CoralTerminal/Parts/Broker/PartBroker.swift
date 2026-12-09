import AppKit
import CryptoKit
import CoralKit
import CoralParts
import Foundation
import Network
import Observation
import TerminalKit
import UniformTypeIdentifiers

/// Why the broker said no, in plain words for the mod's `.log` and the power log.
struct BrokerRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    var reason: String
    /// Whether it counts toward the pause (§12.4): the mod asked for something its powers don't allow. A limit hit
    /// in normal use (two runs already, a job already running, no yes yet) is refused and logged but doesn't count.
    var counts = true
    /// Whether asking again later may go otherwise (a limit, a time out, a command that failed): a view's data tries
    /// again later then. Anything else stops its data until the mod or its yes changes (P2.8).
    var retryable = false
    init(_ reason: String, counts: Bool = true, retryable: Bool = false) {
        self.reason = reason
        self.counts = counts
        self.retryable = retryable
    }
    var description: String { reason }
}

/// A mod asking to run one of its commands: `run` names it by its fixed words as `mod.json` has them, up to its
/// first slot (`gh pr list`), and `values` fills its slots by name (and its `stdin`, by the name of that slot).
struct CommandRequest: Equatable, Sendable {
    var run: String
    var values: [String: String] = [:]
    /// Values that were neither text nor a whole number (`true`, `null`, `1.5`, a list): the request is refused,
    /// never run with something guessed in their place.
    var wrongTypes: [String] = []
    /// `keep: "tail"`: output past the cap keeps its last part and the command runs to its end (a CI log matters at
    /// the end); without it, output past the cap stops the command.
    var keepTail = false
    /// The tab a view's `each` entry runs for (docs/39 section 2.4): set by Coral's data feed from its own model, never
    /// from what a mod sent (`init(_:)` reads no such key). A command with `cwd: "tab"` runs in that tab's folder.
    var tab: String?
    /// A `scope: "granted"` data entry's run in a project where no copy may show (the user's decision 4): set by the
    /// feed, never from a mod's args, and refused unless the command's `mod.json` entry says `"scope": "granted"`.
    var everyProject = false
    /// Which of the manifest's `runs` it is, when Coral matched a whole command itself (`HerdrPowers.match`, P8.9 S5b):
    /// its fixed words alone may start several. Never from a mod's args (`init(_:)` reads no such key).
    var entry: Int?
    /// K12a: why the machine `on` named isn't this Mac (herdr's `exec(…, { on })`); nil when it is or none was named.
    var otherMachine: String?

    /// From a `command.run` action's args: `{ run: "gh pr list", values: { limit: 20 } }`. A whole number is taken
    /// as its digits; anything else that isn't text makes the request refused.
    init?(_ args: [String: JSONValue]) {
        guard let run = args["run"]?.string else { return nil }
        self.run = run
        switch args["values"] {
        case nil, .null?: break
        case .object(let given)?:
            for (name, value) in given {
                switch value {
                case .string(let text): values[name] = text
                case .number(let n) where n.rounded() == n && abs(n) <= Double(ArgvTemplate.intMax): values[name] = String(Int(n))
                default: wrongTypes.append(name)
                }
            }
        default: wrongTypes.append("values")
        }
        wrongTypes.sort()
        keepTail = args["keep"]?.string == "tail"
        otherMachine = ModMachine.refusal(args["on"], key: "on")
    }

    init(run: String, values: [String: String] = [:]) {
        self.run = run
        self.values = values
    }
}

/// What a granted command gave back.
enum CommandReply: Equatable, Sendable {
    /// A `once` run that ended: its output (capped), what it wrote to stderr (the first 16 KB) and its exit code.
    case output(stdout: Data, stderr: Data, exitCode: Int32, cut: Bool = false)
    /// A `job` that now runs, by its id in `PartBroker.jobs`.
    case job(String)
    /// A command tab (`in: tab`) was opened.
    case tab
}

/// A mod's long-running command (`mode: job`, docs/36 §7.3), as Running servers lists it.
struct ModJob: Identifiable, Equatable, Sendable {
    let id: String
    let mod: String
    /// `PartBroker.entryKey` of the entry it runs.
    let entry: String
    /// The mod's name, which Running servers shows as the owner.
    let modName: String
    /// The project's folder, real path.
    let project: String
    /// The command as the power log has it.
    let summary: String
    let pid: pid_t
    let started: Date
}

/// The mods' jobs that run now, for Running servers (`PartBroker.jobs`). Set by the app, so a model in a test lists
/// none unless the test says so.
@MainActor
enum ModJobs {
    static var current: @MainActor () -> [ModJob] = { [] }
}

/// A command tab to open (`in: tab`, the user's pick of 2026-11-14, "Argv tabs"): a Terminal in the project's folder
/// whose session starts with `command` as its own process, no shell in between, so nothing a mod filled in is ever
/// parsed by one. The PTY host takes such a create only from the app and checks it again. From then on it is the
/// person's tab: the mod can't type into it or read it.
struct ModTabCommand: Equatable, Sendable {
    let mod: String
    let modName: String
    let project: String
    /// argv[0] is the pinned program's real path, checked when the tab was asked for; the environment is the minimal
    /// one (the host adds only what makes it a terminal).
    let command: OpenRequest.Create.Command
    let title: String
}

/// The broker (docs/36 §12.4): the one place a mod's powers are used. It lives in the app, outside the sandboxed
/// runner, which only says what a mod asked for. For every request it:
/// 1. finds the person's yes for this mod in this project (`ModGrant`) and checks the powers are the ones they
///    said yes to (the powers hash, with each program's pinned path);
/// 2. checks the request against a declared power: one `runs` entry, its slots filled with values each slot takes;
///    paths resolved with links followed and still inside the project; the program still the file it was pinned to;
/// 3. runs it with `posix_spawn` and no shell, in the project's folder, with a minimal environment, a time limit, an
///    output cap and at most two runs at once per mod;
/// 4. logs it (`power_use`) and hands back plain data. Anything that doesn't match is refused and logged; three
///    refusals in a minute pause the mod (`paused`, `onPause`).
///
/// Grants are made only by the consent card (P2.5), through `grant(_:project:)`; nothing a mod sends can make one.
@MainActor
@Observable
final class PartBroker {
    static let shared = PartBroker(store: PartBroker.appStore())

    struct Limits: Sendable {
        var spawn = CommandSpawn.Limits()
        /// Runs of one mod at once (§7.3).
        var runsAtOnce = 2
        /// This many refusals inside `refusalWindow` seconds pause the mod (§12.4).
        var refusals = 3
        var refusalWindow: Double = 60
        /// What is kept of a job's output, for the Log tail block.
        var jobTailBytes = 64 * 1024
        /// A stopped job gets this long after SIGTERM before SIGKILL.
        var stopGrace: Double = 2
        /// Command tabs one mod may open in a minute.
        var tabsPerMinute = 3
    }

    /// The mods' jobs that run now, oldest first. Running servers lists them under each mod's name.
    private(set) var jobs: [ModJob] = []
    /// Mods paused after three refusals in a minute; they ask nothing until `resume`.
    private(set) var paused: Set<String> = []
    /// Goes up whenever a yes is given or taken back: what a view's data may run is worked out again at once.
    private(set) var grantsVersion = 0

    @ObservationIgnored let store: ModPowerStore
    @ObservationIgnored var limits = Limits()
    /// The person's PATH, where a program is looked up when they say yes, and the PATH a command gets.
    @ObservationIgnored var searchPath: @Sendable () async -> [String] = {
        await InstalledAgents.loginPATH() ?? (ConnectionsReader.cliEnvironment()["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
    }
    /// Every project folder Coral knows: no program is pinned inside one, and none inside one ever runs.
    @ObservationIgnored var projectFolders: @MainActor () -> [String] = { [] }
    /// A tab by its id: its project's folder and the folder Coral started it in (its worktree, else the project's).
    /// Nil when no window holds it. What `cwd: "tab"` runs in, after `tabFolder(_:root:)` checks it.
    @ObservationIgnored var tabFolders: @MainActor (_ tab: String) -> (project: String, folder: String)? = { _ in nil }
    /// Where Coral makes worktrees (`Worktrees.root`): a tab's folder that isn't the project must be inside it.
    @ObservationIgnored var worktreesRoot: String? = Worktrees.root(home: FileManager.default.homeDirectoryForCurrentUser).path
    /// The git that answers where a worktree's repo is; a test may point it elsewhere.
    @ObservationIgnored var gitPath = Worktrees.git.path
    @ObservationIgnored var home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Opens a checked file in the app for its kind. Tests put their own here.
    @ObservationIgnored var opener: @MainActor (_ file: URL, _ kind: FileOpenCheck.Kind) -> Bool = PartBroker.openInViewer
    /// Opens a link in the person's browser or mail app (`url.open`, docs/39 section 3.4); tests put a stand-in here.
    @ObservationIgnored var linkOpener: @MainActor (_ url: URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// Opens a command tab; nil opens none (no window).
    @ObservationIgnored var opensTab: (@MainActor (ModTabCommand) -> Bool)?
    /// Whether the version of a mod that runs is a herdr one (`PartsManager.isHerdrMod`).
    @ObservationIgnored var isHerdr: @MainActor (_ mod: String) -> Bool = { _ in false }
    /// Told when a mod is paused, for its banner.
    @ObservationIgnored var onPause: (@MainActor (_ mod: String) -> Void)?
    @ObservationIgnored var now: @Sendable () -> Date = { Date() }

    @ObservationIgnored private var running: [String: Int] = [:]
    /// The runs that end on their own going now, by mod and project's real folder: a yes taken back stops them.
    @ObservationIgnored private var inFlight: [String: [ObjectIdentifier: CommandSpawn.Cancel]] = [:]
    @ObservationIgnored private var refusedAt: [String: [Date]] = [:]
    @ObservationIgnored private var jobHandles: [String: JobHandle] = [:]
    @ObservationIgnored private var tabsOpened: [(mod: String, at: Date)] = []
    @ObservationIgnored private var lastRefusal: [String: (key: String, at: Date, power: String, summary: String, reason: String, repeats: Int)] = [:]
    /// The last line written for each scheduled run (a view's `data`, P2.8), by mod and command: the same outcome
    /// again within `scheduledQuiet` is counted, not written, so a board that runs every minute is a line an hour.
    @ObservationIgnored private var lastScheduled: [String: (outcome: PowerUse.Outcome, at: Date, repeats: Int)] = [:]
    /// How long a scheduled run that ends the same way as the last one stays out of the power log.
    @ObservationIgnored var scheduledQuiet: Double = 3600

    init(store: ModPowerStore) {
        self.store = store
    }

    /// `terminal.sqlite` when the settings have it open, else memory (a build or a test without one).
    private static func appStore() -> ModPowerStore {
        TerminalSettings.shared.database ?? MemoryPowerStore()
    }

    // MARK: Grants (the card's seam, P2.5)

    /// The full path of every program the manifest's `runs` name, looked up through the person's PATH and never
    /// inside a project (§7.3). What the card shows, and what `grant` stores. A program found nowhere is refused.
    func pinPrograms(for manifest: PartManifest) async -> Result<[String: String], BrokerRefusal> {
        let path = await searchPath()
        let projects = realProjects()
        var programs: [String: String] = [:]
        for run in manifest.powers.runs {
            let name = run.argv.program
            if programs[name] != nil { continue }
            guard let found = ProgramPin.find(name, searchPath: path, projects: projects) else {
                return .failure(BrokerRefusal("\(name) is not on this Mac's PATH outside a project"))
            }
            programs[name] = found
        }
        return .success(programs)
    }

    /// The programs of `pinPrograms` that are there, each by the same look-up; one that isn't is left out.
    func pinFound(for manifest: PartManifest) async -> [String: String] {
        let path = await searchPath()
        let projects = realProjects()
        return Set(manifest.powers.runs.map(\.argv.program)).reduce(into: [:]) { found, name in
            found[name] = ProgramPin.find(name, searchPath: path, projects: projects)
        }
    }

    /// Stores the person's yes to `manifest`'s powers in `project`, with `programs` as the card showed them
    /// (`pinPrograms`). Only the card calls this (P2.5), and tests.
    @discardableResult
    func grant(_ manifest: PartManifest, project: String, programs: [String: String]) -> Result<ModGrant, BrokerRefusal> {
        guard PartFiles.isID(manifest.id) else { return .failure(BrokerRefusal("not a mod's id")) }
        guard let real = RealPath.of(project) else { return .failure(BrokerRefusal("the project's folder is gone", counts: false)) }
        let names = Set(manifest.powers.runs.map(\.argv.program))
        guard Set(programs.keys) == names, programs.values.allSatisfy({ ProgramPin.runnable($0, outside: realProjects() + [real]) != nil }) else {
            return .failure(BrokerRefusal("every program must be pinned to a file outside the projects"))
        }
        let grant = ModGrant(mod: manifest.id, project: real, version: manifest.version.description,
                             powersHash: ModGrant.hash(of: manifest, programs: programs), programs: programs,
                             grantedAt: now())
        store.save(grant)
        store.addConsent(mod: manifest.id, keys: ModGrant.powerKeys(of: manifest, programs: programs))
        store.setRevoked(false, mod: manifest.id, project: real)
        store.setDenied(false, mod: manifest.id, project: real)
        grantsVersion += 1
        return .success(grant)
    }

    /// The powers the card must list for this mod with these programs: the ones the person hasn't said yes to in any
    /// project. Empty: the mod may be granted in another project without the card (`extend`). A new version or an
    /// edit that adds a power, or changes a command's template or program, lists only that.
    func newPowers(_ manifest: PartManifest, programs: [String: String]) -> Set<String> {
        ModGrant.powerKeys(of: manifest, programs: programs).subtracting(store.consented(mod: manifest.id))
    }

    /// A herdr mod's yes is for the projects its card named, and any other asks once (the user, 2026-11-24): its yes
    /// never carries over. Kept, so a mod edited after it came in is held to it too; `isHerdr` holds one whose yes was
    /// taken back everywhere since (which clears what is kept).
    func markAsksInEach(_ mod: String) { store.setRevoked(true, mod: mod, project: Self.asksInEach) }
    func asksInEachProject(_ mod: String) -> Bool { store.isRevoked(mod: mod, project: Self.asksInEach) || isHerdr(mod) }
    /// No real path, so no project is ever called it.
    nonisolated static let asksInEach = "*asks-in-each-project"

    /// The mod in `project` with no card, when it asks for nothing the person hasn't already said yes to elsewhere.
    @discardableResult
    func extend(_ manifest: PartManifest, to project: String, programs: [String: String]) -> Result<ModGrant, BrokerRefusal> {
        guard !ModGrant.powerKeys(of: manifest, programs: programs).isEmpty, newPowers(manifest, programs: programs).isEmpty else {
            return .failure(BrokerRefusal("the mod asks for something new, so the card asks first", counts: false))
        }
        // A project the person took the yes back from needs the card again, whatever they said elsewhere.
        guard let real = RealPath.of(project), !store.isRevoked(mod: manifest.id, project: real) else {
            return .failure(BrokerRefusal("you took this mod's yes back here, so the card asks first", counts: false))
        }
        guard !asksInEachProject(manifest.id) else {
            return .failure(BrokerRefusal("its yes is for the projects you chose, so the card asks first here", counts: false))
        }
        // A project a mod's view added (docs/39 section 3.3): no mod's yes carries over to it; each mod's card asks there.
        guard !store.isRevoked(mod: Self.addedByAView, project: real) else {
            return .failure(BrokerRefusal("a mod added this project, so each mod's card asks first here", counts: false))
        }
        // A project where the person said Don't allow: a yes from elsewhere never carries over (P2.5).
        guard !store.isDenied(mod: manifest.id, project: real) else {
            return .failure(BrokerRefusal("you said Don't allow for this mod here", counts: false))
        }
        return grant(manifest, project: project, programs: programs)
    }

    /// What the card's line for a command says (the user, 2026-11-14): `quiet` for a local git read, run hardened;
    /// `amber`, "runs with your login", for everything else.
    nonisolated static func risk(of run: PartPowers.Run) -> CommandRisk { CommandRisk.of(run) }

    /// Takes the yes back, in one project or all. The mod's jobs there end.
    func revoke(_ mod: String, project: String? = nil) {
        let scope = project.map { RealPath.of($0) ?? $0 }
        store.revoke(mod: mod, project: scope)
        if let scope { store.setRevoked(true, mod: mod, project: scope) }
        grantsVersion += 1
        // A run on its way there is stopped, not only dropped when it ends.
        for (key, runs) in inFlight where key.hasPrefix(mod + "\u{0}") && (scope == nil || key == mod + "\u{0}" + scope!) {
            for cancel in runs.values { cancel.fire() }
        }
        for job in jobs where job.mod == mod && (scope == nil || job.project == scope) { stop(job.id) }
        // SW: a typed `claude`'s words follow at once (review round 2, H5).
        NotificationCenter.default.post(name: ModSpinner.grantsChanged, object: nil)
    }

    /// The mod's grant here when it still holds for these powers; nil means the card must ask (again). The person's
    /// Don't allow here outranks a yes kept from an earlier version (V1.6 security audit: a mod.json put back to that
    /// version must not bring its powers back). Every power goes through this one check.
    func validGrant(_ manifest: PartManifest, project: String) -> ModGrant? {
        guard !store.isDenied(mod: manifest.id, project: project),
              let grant = store.grant(mod: manifest.id, project: project),
              grant.powersHash == ModGrant.hash(of: manifest, programs: grant.programs) else { return nil }
        return grant
    }

    func resume(_ mod: String) {
        lastRefusal[mod] = nil
        paused.remove(mod)
        refusedAt[mod] = nil
    }

    // MARK: Commands

    /// Runs one of the mod's declared commands for it: a `once` run gives back its output, a `job` starts and is
    /// listed in `jobs`, a command tab (`in: tab`) opens.
    ///
    /// `scheduled`: a view's `data` asked for it (P2.8: shown, on its `every`, or a refresh), not a press. It is the
    /// same power and goes through every check a pressed one does; it may only be a run that ends, in the background;
    /// its refusals are logged and never count toward the pause (they repeat on a clock, not because the mod tried
    /// something new), and its lines in the power log are coalesced (`scheduledQuiet`).
    func run(_ request: CommandRequest, for manifest: PartManifest, project: String, scheduled: Bool = false) async -> Result<CommandReply, BrokerRefusal> {
        let mod = manifest.id
        let summaryGuess = request.run
        let prepared: Prepared
        switch await prepare(request, manifest: manifest, project: project) {
        case .failure(var refusal):
            // A herdr mod's whole command (P8.9 S5b) was one the person allowed: what its folder or path didn't allow
            // is refused, and is not the mod trying something new.
            if request.entry != nil { refusal.counts = false }
            return refuse(mod, power: "runs", summary: summaryGuess, refusal, scheduled: scheduled)
        case .success(let ready):
            prepared = ready
        }
        // A run with no press: only a command that repeats on its own (`every`, which the card shows), ends, and is
        // not a tab. Not `gh pr merge` because a view showed.
        if scheduled, let refusal = PartPowers.dataRefusal(prepared.entry) {
            return refuse(mod, power: "runs", summary: prepared.summary, BrokerRefusal(refusal), scheduled: true)
        }
        switch (prepared.entry.mode, prepared.entry.place) {
        case (_, .tab): return openTab(prepared, manifest: manifest)
        case (.job, .background): return startJob(prepared, manifest: manifest)
        case (.once, .background): break
        }
        guard running[mod, default: 0] < limits.runsAtOnce else {
            return refuse(mod, power: "runs", summary: prepared.summary, BrokerRefusal("\(limits.runsAtOnce) of its commands run already", counts: false, retryable: true),
                          scheduled: scheduled)
        }
        // A tab's folder, checked again right before the spawn: still the real path that was checked, no link swapped in.
        if prepared.directory != prepared.project {
            let still = RealPath.of(prepared.directory) == prepared.directory
            guard still, await listedWorktree(prepared.directory, of: prepared.project) else {
                return refuse(mod, power: "runs", summary: prepared.summary, BrokerRefusal("the tab's folder changed before it ran", counts: false, retryable: true),
                              scheduled: scheduled)
            }
        }
        running[mod, default: 0] += 1
        defer { running[mod, default: 1] -= 1 }
        var spawnLimits = limits.spawn
        spawnLimits.keepTail = request.keepTail
        let cancel = CommandSpawn.Cancel()
        spawnLimits.cancel = cancel
        let flightKey = mod + "\u{0}" + prepared.project
        inFlight[flightKey, default: [:]][ObjectIdentifier(cancel)] = cancel
        defer {
            inFlight[flightKey]?[ObjectIdentifier(cancel)] = nil
            if inFlight[flightKey]?.isEmpty == true { inFlight[flightKey] = nil }
        }
        let output = await Task.detached(priority: .utility) {
            CommandSpawn.run(executable: prepared.executable, argv: prepared.argv, directory: prepared.directory,
                             environment: prepared.environment, input: prepared.stdin.map { Data($0.utf8) }, limits: spawnLimits)
        }.value
        // A scheduled run's line waits when it ended as the last one of the same command did.
        func note(_ outcome: PowerUse.Outcome, reason: String? = nil, bytes: Int = 0, exitCode: Int? = nil) {
            if scheduled, quietly(mod, prepared.project, prepared.summary, outcome) { return }
            log(mod, "runs", prepared.summary, outcome, reason: reason, bytes: bytes, exitCode: exitCode)
        }
        guard let output else {
            note(.failed, reason: "it could not be started")
            return .failure(BrokerRefusal("it could not be started", counts: false, retryable: true))
        }
        switch output.end {
        case .exited(let code):
            // Never its output, nor its stderr: either may hold what the command read. Only how much and how it ended.
            note(code == 0 ? .ran : .failed, reason: code == 0 ? nil : "exit \(code)", bytes: output.stdout.count, exitCode: Int(code))
            return .success(.output(stdout: output.stdout, stderr: output.stderr, exitCode: code, cut: output.cut))
        case .signaled(let signal):
            note(.failed, reason: "ended by signal \(signal)", bytes: output.stdout.count)
            return .failure(BrokerRefusal("it ended by signal \(signal)", counts: false, retryable: true))
        case .timedOut:
            note(.timedOut, reason: "ran past \(Int(spawnLimits.seconds)) s", bytes: output.stdout.count)
            return .failure(BrokerRefusal("it ran past \(Int(spawnLimits.seconds)) s and was stopped", counts: false, retryable: true))
        case .cancelled:
            note(.failed, reason: "your yes was taken back while it ran", bytes: output.stdout.count)
            return .failure(BrokerRefusal("your yes was taken back while it ran", counts: false))
        case .tooLarge:
            note(.tooLarge, reason: "more than \(spawnLimits.outputBytes) bytes of output", bytes: output.stdout.count)
            return .failure(BrokerRefusal("its output passed \(spawnLimits.outputBytes / 1024) KB and it was stopped", counts: false, retryable: true))
        }
    }

    /// A request checked against the grant and the manifest, ready to spawn.
    struct Prepared: Sendable {
        var entry: PartPowers.Run
        var index: Int
        /// The file spawned: the pinned program's real path, read right before the run.
        var executable: String
        /// argv[0] is the pinned path.
        var argv: [String]
        var stdin: String?
        /// The project's real folder: what the yes and the logs are for.
        var project: String
        /// Where it runs: the project's folder, or a tab's own (`cwd: "tab"`), checked to be the project's.
        var directory: String
        var environment: [String: String]
        var summary: String
    }

    func prepare(_ request: CommandRequest, manifest: PartManifest, project: String) async -> Result<Prepared, BrokerRefusal> {
        let mod = manifest.id
        guard !paused.contains(mod) else { return .failure(BrokerRefusal("the mod is paused after refusals", counts: false)) }
        // K12a: only this Mac runs a mod's commands; another machine is refused before anything else is looked at.
        if let other = request.otherMachine { return .failure(BrokerRefusal(other, counts: false)) }
        guard let root = RealPath.of(project), root != "/" else {
            return .failure(BrokerRefusal("the project's folder is gone", counts: false, retryable: true))
        }
        // Never in the home folder (Coral's Home project), what holds it, ~/Library or a system folder (docs/39 §6, Lane E).
        if let refusal = ModFileRules.rootRefusal(root, home: RealPath.of(home) ?? home) { return .failure(BrokerRefusal(refusal, counts: false)) }
        guard !store.isDenied(mod: mod, project: root) else {
            return .failure(BrokerRefusal("you said Don't allow to this mod in this project", counts: false))
        }
        guard store.grant(mod: mod, project: root) != nil else {
            return .failure(BrokerRefusal("the mod has no yes for this project yet", counts: false))
        }
        guard let grant = validGrant(manifest, project: root) else {
            return .failure(BrokerRefusal("the mod's powers changed since your yes, so it asks again", counts: false))
        }
        if let wrong = request.wrongTypes.first {
            return .failure(BrokerRefusal("\(PartFinding.plain(wrong, limit: 40)) is neither text nor a whole number"))
        }
        // One entry, named by its fixed words: the one whose fixed words are exactly these, else the one they start.
        let index: Int
        switch request.entry.map({ manifest.powers.runs.indices.contains($0) ? PartPowers.EntryMatch.one($0) : .none }) ?? manifest.powers.entry(named: request.run) {
        case .one(let found): index = found
        case .none: return .failure(BrokerRefusal("\"\(PartFinding.plain(request.run, limit: 60))\" is not a command under powers.runs"))
        case .several:
            // Two entries the same words reach is the manifest's to fix, not the mod asking out of turn.
            return .failure(BrokerRefusal("\"\(PartFinding.plain(request.run, limit: 60))\" names more than one command; name it with more of its words", counts: false))
        }
        let entry = manifest.powers.runs[index]
        if let refusal = Self.cwdRefusal(entry) { return .failure(BrokerRefusal(refusal)) }
        if request.everyProject, entry.scope != "granted" {
            return .failure(BrokerRefusal("it runs in every project you allow only when mod.json says \"scope\": \"granted\" for it"))
        }
        // Where it runs. `cwd: "tab"`: the tab Coral named, in this project, at a folder that is the project's or a
        // worktree Coral made of it; the mod never names a path.
        var directory = root
        if entry.cwd == "tab" {
            guard let tab = request.tab else {
                return .failure(BrokerRefusal("it runs in each tab's folder, so only a data entry with each runs it", counts: false))
            }
            switch await tabFolder(tab, root: root) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let folder): directory = folder
            }
        }
        let program = entry.argv.program
        // No program pinned in a project, in this tab's folder or in any worktree Coral made.
        let projects = realProjects() + [root] + (directory == root ? [] : [directory]) + (worktreesRoot.flatMap(RealPath.of).map { [$0] } ?? [])
        guard let pinned = grant.programs[program], let executable = ProgramPin.runnable(pinned, outside: projects) else {
            return .failure(BrokerRefusal("\(program) is no longer the file you said yes to, so the mod asks again", counts: false))
        }
        // The values as given, each held to its slot. Paths are made real last, right before the spawn.
        if case .failure(let malformed) = entry.filled(with: request.values) { return .failure(BrokerRefusal(malformed.description)) }
        if entry.mode == .job, entry.stdin != nil {
            return .failure(BrokerRefusal("a job takes no stdin", counts: false))
        }
        if entry.place == .tab, entry.stdin != nil { return .failure(BrokerRefusal("a command tab takes no stdin", counts: false)) }
        let path = await searchPath()
        var environment = Self.environment(program: program, searchPath: path, projects: projects, home: home)
        var quietDrivers: CommandRisk.Drivers?
        if CommandRisk.of(entry) == .quiet {
            // A quiet read runs with the repo's code-running settings off, whatever its .git/config says. First, git
            // is asked (no shell, the same settings off, never looking above the project) where the repo is and what
            // its config names: a repo that is not the project, or whose own config names a driver, an include or
            // another work tree, is refused here, never run as quiet. The person's own drivers are turned off by name.
            environment.merge(CommandRisk.quietGitEnvironment) { $1 }
            environment["GIT_CEILING_DIRECTORIES"] = (directory as NSString).deletingLastPathComponent
            let env = environment, dir = directory, spawnLimits = CommandSpawn.Limits(seconds: 10, outputBytes: 1024 * 1024)
            let ask = { (words: [String]) async -> CommandSpawn.Output? in
                let argv = [pinned] + CommandRisk.quietGitOptions + words
                return await Task.detached(priority: .utility) {
                    CommandSpawn.run(executable: executable, argv: argv, directory: dir, environment: env, input: nil, limits: spawnLimits)
                }.value
            }
            guard let place = await ask(["rev-parse", "--show-toplevel", "--absolute-git-dir"]), place.end == .exited(0),
                  CommandRisk.repoIsProject(place.stdout, root: directory) else {
                return .failure(BrokerRefusal("the project's folder is not a git repo of its own, so the read is not run", counts: false))
            }
            guard let listed = await ask(["config", "--list", "--null", "--show-scope", "--includes"]), listed.end == .exited(0),
                  let config = CommandRisk.config(listed.stdout) else {
                return .failure(BrokerRefusal("the repo's git settings could not be read, so the read is not run", counts: false))
            }
            switch config {
            case .repoOwn(let key):
                return .failure(BrokerRefusal("this repo's own git config sets \(PartFinding.plain(key, limit: 60)), so its reads are not quiet and don't run as quiet", counts: false))
            case .drivers(let drivers):
                quietDrivers = drivers
            }
        }
        // Paths last, right before the spawn: made real, held to the project, handed over with no link left in them.
        var values = request.values
        for slot in entry.argv.slots where slot.kind == .pathInProject {
            guard let value = values[slot.name], let inside = Self.resolve(value, in: directory) else {
                return .failure(BrokerRefusal("\(slot.name) is not a path inside the project"))
            }
            values[slot.name] = inside
        }
        guard case .success(let filled) = entry.filled(with: values) else {
            return .failure(BrokerRefusal("a path did not hold once its links were followed"))
        }
        var argv = [pinned] + filled.argv.dropFirst()
        if let quietDrivers { argv = CommandRisk.hardened(argv, drivers: quietDrivers) }
        return .success(Prepared(entry: entry, index: index, executable: executable, argv: argv,
                                 stdin: filled.stdin, project: root, directory: directory, environment: environment,
                                 summary: Self.summary(entry, values: values)))
    }

    /// `value` as a path inside `root` (a real path): with every link followed it must still be inside. What is
    /// handed to the program is the path from the project's folder with no link left in it, so the program never
    /// follows one itself. A file that doesn't exist yet is allowed when its folder does (and is inside). Absolute
    /// paths are refused: a slot is a path in the project.
    nonisolated static func resolve(_ value: String, in root: String) -> String? {
        guard !value.isEmpty, !value.hasPrefix("/"), !value.utf8.contains(0) else { return nil }
        let joined = root + "/" + value
        let real: String
        if let found = RealPath.of(joined) {
            real = found
        } else {
            // Missing: its folder must be real and inside, and the name itself must be nothing at all (not a
            // dangling link, which the program would follow).
            var info = stat()
            guard lstat(joined, &info) != 0, errno == ENOENT else { return nil }
            let name = (joined as NSString).lastPathComponent
            guard !name.isEmpty, name != ".", name != "..",
                  let folder = RealPath.of((joined as NSString).deletingLastPathComponent) else { return nil }
            real = (folder == "/" ? "" : folder) + "/" + name
        }
        guard RealPath.isInside(real, root) else { return nil }
        if real == root { return "." }
        let relative = String(real.dropFirst(root.count + 1))
        // A file named "-x" (reached through a link, say) must not read as an option.
        return relative.hasPrefix("-") ? "./" + relative : relative
    }

    /// What a command gets (§7.3): a minimal environment plus the person's PATH, never Coral's own variables or a
    /// secret. Folders inside a project are left out of PATH, so a program that starts another by name can't be
    /// handed the project's own. Git reads pathspecs literally and runs no fsmonitor a repo names.
    nonisolated static func environment(program: String, searchPath: [String], projects: [String], home: String) -> [String: String] {
        var seen = Set<String>()
        let path = searchPath.filter { folder in
            guard folder.hasPrefix("/"), !folder.contains(":"), seen.insert(folder).inserted else { return false }
            let real = RealPath.of(folder) ?? folder
            return !projects.contains { RealPath.isInside(real, $0) || RealPath.isInside(folder, $0) }
        }
        var environment: [String: String] = [
            "HOME": home,
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "PATH": path.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : path.joined(separator: ":"),
            "LANG": "en_US.UTF-8",
            "TERM": "dumb",
            "NO_COLOR": "1",
            "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1",
            "NO_UPDATE_NOTIFIER": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "TMPDIR": NSTemporaryDirectory(),
        ]
        if program == "git" {
            environment["GIT_LITERAL_PATHSPECS"] = "1"
            environment["GIT_CONFIG_COUNT"] = "1"
            environment["GIT_CONFIG_KEY_0"] = "core.fsmonitor"
            environment["GIT_CONFIG_VALUE_0"] = "false"
        }
        return environment
    }

    // MARK: Jobs

    private final class JobHandle: @unchecked Sendable {
        let lock = NSLock()
        /// Set, under `lock`, once the leader has exited and before it is reaped: no signal goes to its group after.
        var ended = false
        var stopping = false
        var tail = Data()
    }

    private func startJob(_ prepared: Prepared, manifest: PartManifest) -> Result<CommandReply, BrokerRefusal> {
        let mod = manifest.id
        let id = "\(mod)#\(Self.entryKey(prepared.entry))@\(prepared.project)"
        // One copy per entry.
        guard jobHandles[id] == nil else {
            return refuse(mod, power: "runs.job", summary: prepared.summary, BrokerRefusal("that job runs already", counts: false))
        }
        guard let child = CommandSpawn.spawn(executable: prepared.executable, argv: prepared.argv, directory: prepared.project,
                                             environment: prepared.environment, stdin: false, mergeErrors: true) else {
            log(mod, "runs.job", prepared.summary, .failed, reason: "it could not be started")
            return .failure(BrokerRefusal("it could not be started"))
        }
        let handle = JobHandle()
        jobHandles[id] = handle
        jobs.append(ModJob(id: id, mod: mod, entry: Self.entryKey(prepared.entry), modName: PartRequest.plainName(manifest.name, id: mod), project: prepared.project,
                           summary: prepared.summary, pid: child.pid, started: now()))
        log(mod, "runs.job", prepared.summary, .started)
        let tailBytes = limits.jobTailBytes
        let summary = prepared.summary
        Thread.detachNewThread { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            var open = true
            while true {
                if open {
                    var poller = pollfd(fd: child.output, events: Int16(POLLIN), revents: 0)
                    if poll(&poller, 1, 250) > 0 {
                        let count = read(child.output, &chunk, chunk.count)
                        if count > 0 {
                            handle.lock.withLock {
                                handle.tail.append(contentsOf: chunk[0..<count])
                                if handle.tail.count > tailBytes { handle.tail.removeFirst(handle.tail.count - tailBytes) }
                            }
                        } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                            open = false
                        }
                    }
                } else {
                    usleep(100_000)
                }
                guard CommandSpawn.exited(child.pid, within: 0) else { continue }
                let stopped = handle.lock.withLock { () -> Bool in
                    handle.ended = true
                    // The rest of its group goes with it, while the leader still holds the group's id.
                    killpg(child.pid, SIGKILL)
                    return handle.stopping
                }
                close(child.output)
                let end = CommandSpawn.reap(child.pid)
                Task { @MainActor in self?.jobEnded(id, mod: mod, summary: summary, stopped: stopped, end: end) }
                return
            }
        }
        return .success(.job(id))
    }

    private func jobEnded(_ id: String, mod: String, summary: String, stopped: Bool, end: CommandSpawn.Output.End) {
        jobHandles[id] = nil
        jobs.removeAll { $0.id == id }
        let code: Int? = if case .exited(let c) = end { Int(c) } else { nil }
        log(mod, "runs.job", summary, .stopped, reason: stopped ? "stopped" : "it ended on its own", exitCode: code)
    }

    /// Stop (Running servers): SIGTERM to the job's whole group, SIGKILL after `stopGrace`.
    func stop(_ jobID: String) {
        guard let handle = jobHandles[jobID], let job = jobs.first(where: { $0.id == jobID }) else { return }
        let pid = job.pid
        let family = handle.lock.withLock { () -> [CommandSpawn.Descendant]? in
            guard !handle.ended else { return nil }
            handle.stopping = true
            // Found by parent while the leader lives, so one that left the group (`setsid`) goes too.
            let family = CommandSpawn.descendants(of: pid)
            killpg(pid, SIGTERM)
            CommandSpawn.signal(family, SIGTERM)
            return family
        }
        guard let family else { return }
        let grace = limits.stopGrace
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            handle.lock.withLock { if !handle.ended { killpg(pid, SIGKILL) } }
            // Each only while it is still the process found (same start time), the leader's end or not.
            CommandSpawn.signal(family, SIGKILL)
        }
    }

    /// A command entry by what it is, not where it sits in the list: a short hash of its whole entry.
    nonisolated static func entryKey(_ entry: PartPowers.Run) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = (try? encoder.encode(entry)) ?? Data()
        return SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// A new version of the mod was loaded: a job whose entry is gone, or whose project's yes no longer holds for the
    /// new powers, ends. The others keep running.
    func reloaded(_ manifest: PartManifest) {
        let keys = Set(manifest.powers.runs.filter { $0.mode == .job }.map(Self.entryKey))
        for job in jobs where job.mod == manifest.id {
            if !keys.contains(job.entry) || validGrant(manifest, project: job.project) == nil { stop(job.id) }
        }
    }

    /// Why a command can't run where its entry says, if it can't: the project's folder, or a tab's (`cwd: "tab"`,
    /// docs/39 section 2.4: only a run that ends, in the background, which the manifest check holds too).
    nonisolated static func cwdRefusal(_ entry: PartPowers.Run) -> String? {
        switch entry.cwd {
        case "project": nil
        case "tab" where entry.mode == .once && entry.place == .background: nil
        case "tab": "a command in each tab's folder runs only once, in the background"
        default: "a command runs in the project's folder only"
        }
    }

    /// The folder a `cwd: "tab"` run of `tab` runs in, or why not (docs/39 section 2.4, a control rule): the tab must be
    /// one Coral holds, of this project (`root`, real), and its folder must be the project's own or a worktree Coral
    /// made (inside `worktreesRoot`) that the project's repo lists as one of its worktrees (`listedWorktree`). The
    /// answer is the real path, with no link left in it.
    func tabFolder(_ tab: String, root: String) async -> Result<String, BrokerRefusal> {
        guard let found = tabFolders(tab) else { return .failure(BrokerRefusal("that tab is not open", counts: false, retryable: true)) }
        guard RealPath.of(found.project) == root else { return .failure(BrokerRefusal("that tab is in another project")) }
        guard let folder = RealPath.of(found.folder), folder != "/" else {
            return .failure(BrokerRefusal("the tab's folder is gone", counts: false, retryable: true))
        }
        if folder == root { return .success(root) }
        guard let base = worktreesRoot.flatMap(RealPath.of), RealPath.isInside(folder, base), folder != base else {
            return .failure(BrokerRefusal("the tab's folder is neither the project nor a worktree Coral made of it"))
        }
        guard await listedWorktree(folder, of: root) else {
            return .failure(BrokerRefusal("the tab's folder is not a worktree of this project's repo"))
        }
        return .success(folder)
    }

    /// Whether `folder` (a real path) is one of the linked worktrees `git worktree list --porcelain -z` names in the
    /// project's root: git lists them from the repo's own records, so a folder that only says it belongs (a `.git` file
    /// of its own pointing in) is not one unless the repo points back. Its `.git` is a file, never a repo of its own.
    /// Asked with no shell, the quiet options and environment, never above the root. Asked again right before a spawn.
    func listedWorktree(_ folder: String, of root: String) async -> Bool {
        var info = stat()
        guard lstat(folder + "/.git", &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        let git = gitPath
        var environment = CommandRisk.quietGitEnvironment
        environment["PATH"] = "/usr/bin:/bin"
        environment["HOME"] = home
        environment["GIT_CEILING_DIRECTORIES"] = (root as NSString).deletingLastPathComponent
        let argv = [git] + CommandRisk.quietGitOptions + ["worktree", "list", "--porcelain", "-z"]
        let frozen = environment
        let output = await Task.detached(priority: .utility) {
            CommandSpawn.run(executable: git, argv: argv, directory: root, environment: frozen, input: nil,
                             limits: CommandSpawn.Limits(seconds: 10, outputBytes: 1024 * 1024))
        }.value
        guard let output, output.end == .exited(0) else { return false }
        // Records end with an empty field; each starts with `worktree <path>`. A record git marks `prunable` (its folder
        // is gone or moved) doesn't count.
        var listed: [String] = []
        var current: String?
        var prunable = false
        for field in output.stdout.split(separator: 0, omittingEmptySubsequences: false).map({ String(decoding: $0, as: UTF8.self) }) {
            if field.isEmpty {
                if let path = current, !prunable { listed.append(path) }
                current = nil
                prunable = false
            } else if field.hasPrefix("worktree ") {
                current = String(field.dropFirst("worktree ".count))
            } else if field.hasPrefix("prunable") {
                prunable = true
            }
        }
        // The first record is the main work tree (the root itself), never a tab's worktree.
        return listed.dropFirst().contains { RealPath.of($0) == folder }
    }

    /// The mod's folder is gone: its jobs end, and every yes, consent and record of a take-back goes, so another mod
    /// given the same folder name later starts from the card.
    func forget(_ mod: String) {
        endJobs(of: mod)
        flushScheduled(mod: mod)
        lastScheduled = lastScheduled.filter { !$0.key.hasPrefix(mod + "\u{0}") }
        grantsVersion += 1
        store.revoke(mod: mod, project: nil)
        // What it kept (`localStorage`) and the folders the person picked for it go with it (docs/39 sections 4.3, 6.1).
        store.forgetKept(mod: mod)
        paused.remove(mod)
        refusedAt[mod] = nil
        lastRefusal[mod] = nil
    }

    /// Every job of the mod ends: it was turned off, removed, or its yes taken back.
    func endJobs(of mod: String) {
        for job in jobs where job.mod == mod { stop(job.id) }
    }

    /// Coral quits: every job's group gets SIGTERM, and SIGKILL a moment later, before the app is gone (a job is in
    /// its own process group, so it would outlive Coral otherwise).
    func endAllNow() {
        let groups = jobs.compactMap { job in jobHandles[job.id].map { (job.pid, $0) } }
        var families: [[CommandSpawn.Descendant]] = []
        for (pid, handle) in groups {
            families.append(handle.lock.withLock { () -> [CommandSpawn.Descendant] in
                guard !handle.ended else { return [] }
                handle.stopping = true
                let family = CommandSpawn.descendants(of: pid)
                killpg(pid, SIGTERM)
                CommandSpawn.signal(family, SIGTERM)
                return family
            })
        }
        guard !groups.isEmpty else { return }
        usleep(300_000)
        for (pid, handle) in groups { handle.lock.withLock { if !handle.ended { killpg(pid, SIGKILL) } } }
        for family in families { CommandSpawn.signal(family, SIGKILL) }
    }

    /// The last output of a job, for the Log tail block.
    func tail(of jobID: String) -> String? {
        jobHandles[jobID].map { handle in handle.lock.withLock { String(decoding: handle.tail, as: UTF8.self) } }
    }

    // MARK: Command tabs

    private func openTab(_ prepared: Prepared, manifest: PartManifest) -> Result<CommandReply, BrokerRefusal> {
        let mod = manifest.id
        let time = now()
        tabsOpened = tabsOpened.filter { $0.mod != mod || time.timeIntervalSince($0.at) < 60 }
        guard tabsOpened.filter({ $0.mod == mod }).count < limits.tabsPerMinute else {
            return refuse(mod, power: "runs.tab", summary: prepared.summary,
                          BrokerRefusal("it opened \(limits.tabsPerMinute) tabs in the last minute", counts: false))
        }
        // The same minimal environment as any run, less what stops a person answering in their own tab (a login
        // flow asks): no NO_COLOR, no GH_PROMPT_DISABLED, no GIT_TERMINAL_PROMPT. The host adds TERM and the locale.
        var environment = prepared.environment
        for key in ["NO_COLOR", "GH_PROMPT_DISABLED", "GIT_TERMINAL_PROMPT", "TERM"] { environment[key] = nil }
        let command = OpenRequest.Create.Command(argv: [prepared.executable] + prepared.argv.dropFirst(), env: environment)
        if let malformed = command.malformed {
            return refuse(mod, power: "runs.tab", summary: prepared.summary, BrokerRefusal(malformed))
        }
        let title = PartFinding.plain(prepared.entry.argv.fixedStart.joined(separator: " "), limit: 40)
        let tab = ModTabCommand(mod: mod, modName: PartRequest.plainName(manifest.name, id: mod), project: prepared.project,
                                command: command, title: title)
        guard let opensTab, opensTab(tab) else {
            log(mod, "runs.tab", prepared.summary, .failed, reason: "no window to open it in")
            return .failure(BrokerRefusal("no window to open it in"))
        }
        tabsOpened.append((mod, time))
        log(mod, "runs.tab", prepared.summary, .started)
        return .success(.tab)
    }

    // MARK: Opening files

    /// `file.open` (docs/36 §6): opens a file of the project in the app for its kind, when the mod has `opens:
    /// ["files"]` and a yes here, and the file is a picture, a PDF, Markdown, plain text or a video by its bytes and
    /// its name, with links followed and still inside the project.
    @discardableResult
    func open(_ path: String, for manifest: PartManifest, project: String) -> Result<String, BrokerRefusal> {
        let mod = manifest.id
        let summary = "open " + PartFinding.plain(path, limit: 120)
        guard !paused.contains(mod) else { return refuse(mod, power: "opens.files", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard manifest.powers.opens.contains("files") else {
            return refuse(mod, power: "opens.files", summary: summary, BrokerRefusal("opens.files is not under powers in mod.json"))
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "opens.files", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
        }
        switch FileOpenCheck.check(path, in: root, roots: [root]) {
        case .failure(let refusal):
            return refuse(mod, power: "opens.files", summary: summary, refusal)
        case .success(let found):
            guard opener(URL(fileURLWithPath: found.path), found.kind) else {
                log(mod, "opens.files", summary, .failed, reason: "no app opened it")
                return .failure(BrokerRefusal("no app opened it"))
            }
            log(mod, "opens.files", summary, .opened)
            return .success(found.path)
        }
    }

    // MARK: Projects a view added

    /// The key the "added by a view" mark is kept under in the store's taken-back list: never a mod's id (those are
    /// `PartFiles.isID`), so taking a mod's yes back everywhere or removing a mod never clears it.
    nonisolated static let addedByAView = "*added-by-a-view"

    /// Marks (or unmarks) the project at its real folder as added by a mod's view.
    func markAddedByView(_ real: String, _ marked: Bool = true) { store.setRevoked(marked, mod: Self.addedByAView, project: real) }
    func isAddedByView(_ real: String) -> Bool { store.isRevoked(mod: Self.addedByAView, project: real) }

    // MARK: Opening links

    /// `url.open` (docs/39 section 3.4): a link opens in the browser (or a `mailto:` in the mail app) when the mod has
    /// `opens: ["links"]` and the person's yes here, and the link is `http`, `https` or `mailto`, at most 2,000
    /// characters, with no name or password in it and nothing that isn't printable. Only what was asked for opens:
    /// the URL is parsed once and that is what is handed on. The log keeps its scheme and host, never its path.
    @discardableResult
    func openLink(_ text: String, for manifest: PartManifest, project: String) -> Result<URL, BrokerRefusal> {
        let mod = manifest.id
        let parsed = URL(string: text)
        let summary = "open " + PartFinding.plain([parsed?.scheme, parsed?.host].compactMap { $0 }.joined(separator: "://"), limit: 120)
        guard !paused.contains(mod) else { return refuse(mod, power: "opens.links", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard manifest.powers.opens.contains("links") else {
            return refuse(mod, power: "opens.links", summary: summary, BrokerRefusal("opens: [\"links\"] is not under powers in mod.json"))
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "opens.links", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
        }
        if let problem = Self.linkProblem(text) { return refuse(mod, power: "opens.links", summary: summary, BrokerRefusal(problem)) }
        guard let url = parsed, linkOpener(url) else {
            log(mod, "opens.links", summary, .failed, reason: "nothing opened it")
            return .failure(BrokerRefusal("nothing opened it", counts: false))
        }
        log(mod, "opens.links", summary, .opened)
        return .success(url)
    }

    /// Why `text` is not a link a mod may open; nil when it is.
    nonisolated static func linkProblem(_ text: String) -> String? {
        guard !text.isEmpty, text.count <= 2_000 else { return "a link is 1 to 2,000 characters" }
        guard text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            return "a link has no spaces, no control characters and nothing outside plain ASCII (write it percent-encoded)"
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            return "only http, https and mailto links open"
        }
        // A name or a password before the host can make a link read as another site's.
        guard url.user == nil, url.password == nil else { return "a link with a name or password in it does not open" }
        if scheme == "mailto" {
            // A mail link may say its subject, nothing else: no body, cc or bcc a mod fills in.
            let items = URLComponents(string: text)?.queryItems ?? []
            guard items.allSatisfy({ $0.name.lowercased() == "subject" }) else { return "a mailto link may name only a subject" }
            return nil
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return "the link has no host" }
        if isLocal(host) { return "a link to this Mac or its local network does not open" }
        return nil
    }

    /// This Mac and the link-local network: `localhost`, 127.0.0.0/8, 0.0.0.0, ::1, 169.254.0.0/16 and fe80::/10, in the
    /// ways a URL can spell them.
    nonisolated static let privateSuffixes = ["local", "lan", "home", "home.arpa", "internal", "intranet", "corp", "private",
                                              "localdomain"]

    nonisolated static func isLocal(_ host: String) -> Bool {
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        let name = (bare.hasSuffix(".") ? String(bare.dropLast()) : bare).lowercased()
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        // Names only a local network answers: a printer at `printer.local`, a NAS at `nas.lan`.
        if privateSuffixes.contains(where: { name == $0 || name.hasSuffix("." + $0) }) { return true }
        // Any address off the open internet, judged as `net` judges one (O1.6e): a router at 192.168.1.1, a dev server
        // at 10.0.0.5, as well as this Mac.
        var v4 = in_addr()
        if inet_aton(name, &v4) != 0 {
            return !NetClient.isPublicV4(withUnsafeBytes(of: v4.s_addr) { Array($0) })
        }
        if let v6 = IPv6Address(name) { return !NetClient.isPublic(.v6(v6)) }
        return false
    }

    /// Opens the file in the app this Mac uses for its kind (by its extension's type), handed over as a document,
    /// never launched: even a file swapped for an app after the check is given to a viewer.
    static func openInViewer(_ file: URL, _ kind: FileOpenCheck.Kind) -> Bool {
        guard let type = UTType(filenameExtension: file.pathExtension),
              let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration)
        return true
    }

    // MARK: Sending to agents (I3, D4)

    /// `agents.send`: whether a mod may offer, or have Coral deliver, a send in this project now. The same checks as a
    /// command: it declares `agents: ["send"]`, it has the person's yes here for exactly these powers (the hash), it
    /// isn't paused. A refusal is logged (`agents.send`, with `summary`) and counts toward the pause only when the
    /// mod's powers don't allow it. Nothing here grants anything: each send still waits for the person's yes on the ask.
    @discardableResult
    func checkSend(_ manifest: PartManifest, project: String, summary: String) -> Result<Void, BrokerRefusal> {
        let mod = manifest.id
        guard !paused.contains(mod) else { return refuse(mod, power: "agents.send", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard manifest.powers.agents.contains("send") else {
            return refuse(mod, power: "agents.send", summary: summary, BrokerRefusal("agents: [\"send\"] is not under powers in mod.json"))
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "agents.send", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
        }
        return .success(())
    }

    /// One step of a send in the power log: offered, asked, said no to, went in or didn't. `summary` names the step and
    /// the agent, and `bytes` is the text's length: never the text.
    func noteSend(_ mod: String, _ outcome: PowerUse.Outcome, summary: String, reason: String? = nil, bytes: Int = 0) {
        log(mod, "agents.send", summary, outcome, reason: reason, bytes: bytes)
    }

    /// A mod's own text refused for what it asked (its shape, a count, a tab) (K10+, docs/39 section 16): logged as
    /// `agents.send`, counted toward the pause when `counts`, never when it was the person's timing.
    @discardableResult
    func refuseSend(_ mod: String, summary: String, reason: String, counts: Bool = true) -> BrokerRefusal {
        let result: Result<Void, BrokerRefusal> = refuse(mod, power: "agents.send", summary: summary, BrokerRefusal(reason, counts: counts))
        if case .failure(let refusal) = result { return refusal }
        return BrokerRefusal(reason, counts: counts)
    }

    // MARK: Starting agents (K10, docs/39 section 12)

    /// `agents.start`: whether a mod may start an agent, or fill Coral's composer for one, in this project now. The
    /// twin of `checkSend`: it declares `agents: ["start"]`, it has the person's yes here for exactly these powers (the
    /// hash), it isn't paused. A refusal is logged (`agents.start`, with `summary`) and counts toward the pause only when
    /// the mod's powers don't allow it. Nothing here starts anything.
    @discardableResult
    func checkStart(_ manifest: PartManifest, project: String, summary: String) -> Result<Void, BrokerRefusal> {
        let mod = manifest.id
        guard !paused.contains(mod) else { return refuse(mod, power: "agents.start", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard manifest.powers.agents.contains("start") else {
            return refuse(mod, power: "agents.start", summary: summary, BrokerRefusal("agents: [\"start\"] is not under powers in mod.json"))
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "agents.start", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
        }
        return .success(())
    }

    /// A start refused for what the mod asked (its shape, a count, a place): logged as `agents.start`, counted toward the
    /// pause when `counts` (a start loop is the hostile case), never when it was the person's timing.
    @discardableResult
    func refuseStart(_ mod: String, summary: String, reason: String, counts: Bool = true) -> BrokerRefusal {
        let result: Result<Void, BrokerRefusal> = refuse(mod, power: "agents.start", summary: summary, BrokerRefusal(reason, counts: counts))
        if case .failure(let refusal) = result { return refusal }
        return BrokerRefusal(reason, counts: counts)
    }

    /// One step of a start in the power log: offered (Coral's composer shown), declined (closed), started, failed.
    /// `summary` names the kind and the place with lengths only ("Claude Code · new worktree · task 412 bytes · branch
    /// 18 bytes"), and `bytes` is the task's length: never the task or the branch.
    func noteStart(_ mod: String, _ outcome: PowerUse.Outcome, summary: String, reason: String? = nil, bytes: Int = 0) {
        log(mod, "agents.start", summary, outcome, reason: reason, bytes: bytes)
    }

    /// What the first-use yes for a mod's starts in a project is kept under (`ModStartStore`): the grant it was given
    /// under (its powers' hash and when it was made), so a yes taken back and given again, or new powers, ask once more.
    /// Nil with no valid grant there.
    func startGrantKey(_ manifest: PartManifest, project: String) -> String? {
        guard let root = RealPath.of(project), let grant = validGrant(manifest, project: root) else { return nil }
        return "\(grant.powersHash):\(Int(grant.grantedAt.timeIntervalSince1970 * 1000))"
    }

    // MARK: Asking the person's own agent (K14, docs/39 section 18)

    /// `agents.ask`: whether a mod may ask the person's agent in this project now. The twin of `checkSend`: it declares
    /// `agents: ["ask"]`, it has the person's yes here for exactly these powers (the hash), it isn't paused. A refusal is
    /// logged (`agents.ask`, with `summary`) and counts toward the pause only when the mod's powers don't allow it.
    @discardableResult
    func checkAsk(_ manifest: PartManifest, project: String, summary: String) -> Result<Void, BrokerRefusal> {
        let mod = manifest.id
        guard !paused.contains(mod) else { return refuse(mod, power: "agents.ask", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard manifest.powers.agents.contains("ask") else {
            return refuse(mod, power: "agents.ask", summary: summary, BrokerRefusal("agents: [\"ask\"] is not under powers in mod.json"))
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "agents.ask", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
        }
        return .success(())
    }

    /// One ask in the power log: the agent, the model and the sizes in `summary`, how long it took in `reason`, the
    /// answer's length in `bytes`; never the prompt or the answer.
    func noteAsk(_ mod: String, _ outcome: PowerUse.Outcome, summary: String, reason: String? = nil, bytes: Int = 0) {
        log(mod, "agents.ask", summary, outcome, reason: reason, bytes: bytes)
    }

    /// SW (docs/36 §6.2 7): a refill of a mod's working words, a line in the power log as `agents.spinner`: how many
    /// words it gave and how large, and when; never the words, which go only in the mod's own `.log`.
    func noteSpinner(_ mod: String, _ outcome: PowerUse.Outcome, summary: String, reason: String? = nil, bytes: Int = 0) {
        log(mod, "agents.spinner", summary, outcome, reason: reason, bytes: bytes)
    }

    /// An ask refused for what the mod asked or a limit: logged as `agents.ask`, counted toward the pause when `counts`.
    @discardableResult
    func refuseAsk(_ mod: String, summary: String, _ refusal: BrokerRefusal) -> BrokerRefusal {
        let result: Result<Void, BrokerRefusal> = refuse(mod, power: "agents.ask", summary: summary, refusal)
        if case .failure(let said) = result { return said }
        return refusal
    }

    // MARK: Files (docs/39 section 6, Lane E)

    /// A project file a mod read, wrote, listed or offered to drag out (`ModFiles`), in the power log with its path and
    /// size, never what it held. A refusal goes through `refuse`, so one the mod's powers don't allow counts toward
    /// the pause as any other power's does.
    /// `scheduled`: a view's data entry read it, on its own: logged, never counted toward the pause.
    func noteFiles(_ mod: String, power: String, summary: String, _ result: Result<Int, BrokerRefusal>, scheduled: Bool = false) {
        switch result {
        case .success(let bytes):
            log(mod, power, summary, .ran, bytes: bytes)
        case .failure(let refusal):
            let _: Result<Void, BrokerRefusal> = refuse(mod, power: power, summary: summary, refusal, scheduled: scheduled)
        }
    }

    // MARK: The network (K11, docs/39 section 13)

    /// `net`: whether a mod may reach its declared domains from this project now. The same checks as a send: it
    /// declares a domain, it has the person's yes here for exactly these powers (the hash), it isn't paused. Which
    /// address, and whether it is one of the domains, is `NetRules`'s; nothing here reaches anything.
    /// `scheduled`: a view's data entry or a picture asked, on its own: a refusal is logged and never counts.
    @discardableResult
    func checkNet(_ manifest: PartManifest, project: String, summary: String, scheduled: Bool = false) -> Result<Void, BrokerRefusal> {
        let mod = manifest.id
        guard !paused.contains(mod) else {
            return refuse(mod, power: "net", summary: summary, BrokerRefusal("the mod is paused after refusals", counts: false), scheduled: scheduled)
        }
        guard !manifest.powers.net.isEmpty else {
            return refuse(mod, power: "net", summary: summary, BrokerRefusal("no domain is under powers.net in mod.json"), scheduled: scheduled)
        }
        guard let root = RealPath.of(project), validGrant(manifest, project: root) != nil else {
            return refuse(mod, power: "net", summary: summary, BrokerRefusal("the mod has no yes for these powers in this project", counts: false),
                          scheduled: scheduled)
        }
        return .success(())
    }

    /// One request in the power log: the method and the host, the bytes that went out and came back; never the path,
    /// the headers or what was sent (they can hold what the mod read). `scheduled` (a data entry, a picture): lines that
    /// end as the last one did are held and counted, as a scheduled command's are.
    func noteNet(_ mod: String, project: String, summary: String, _ outcome: PowerUse.Outcome, reason: String? = nil, sent: Int = 0,
                 received: Int = 0, scheduled: Bool = false) {
        if scheduled, quietly(mod, project, summary, outcome, power: "net") { return }
        log(mod, "net", summary, outcome, reason: reason ?? "sent \(sent) bytes", bytes: received)
    }

    /// A request refused for what the mod asked (an address off its domains, a header that is Coral's): logged as `net`,
    /// counted toward the pause when `counts` and not `scheduled`.
    @discardableResult
    func refuseNet(_ mod: String, summary: String, _ refusal: BrokerRefusal, scheduled: Bool = false) -> BrokerRefusal {
        let result: Result<Void, BrokerRefusal> = refuse(mod, power: "net", summary: summary, refusal, scheduled: scheduled)
        if case .failure(let said) = result { return said }
        return refusal
    }

    // MARK: Agents' conversations and usage (K8, docs/39 section 14)

    /// A read of the project's conversations refused for what the mod asked (another project's session, a power it
    /// doesn't declare): logged under `power` and counted toward the pause when `counts`.
    @discardableResult
    func refuseRead(_ mod: String, power: String, summary: String, _ refusal: BrokerRefusal) -> BrokerRefusal {
        let result: Result<Void, BrokerRefusal> = refuse(mod, power: power, summary: summary, refusal)
        if case .failure(let said) = result { return said }
        return refusal
    }

    // MARK: The log and refusals

    /// Whether a scheduled run's line can wait: it ended as the last one of this command in this project did, within
    /// `scheduledQuiet`. A changed outcome writes how many came before it, and so do `flushScheduled` and `forget`.
    private func quietly(_ mod: String, _ project: String, _ summary: String, _ outcome: PowerUse.Outcome, power: String = "runs") -> Bool {
        let key = [mod, project, power, summary].joined(separator: "\u{0}"), time = now()
        if let last = lastScheduled[key], last.outcome == outcome, time.timeIntervalSince(last.at) < scheduledQuiet {
            lastScheduled[key]?.repeats += 1
            return true
        }
        flushScheduled(key)
        lastScheduled[key] = (outcome, time, 0)
        return false
    }

    private func flushScheduled(_ key: String) {
        guard let last = lastScheduled[key], last.repeats > 0 else { return }
        // The summary last, whole, whatever it holds.
        let parts = key.split(separator: "\u{0}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return }
        log(parts[0], parts[2], parts[3], last.outcome, reason: "on its schedule in \((parts[1] as NSString).lastPathComponent), \(last.repeats) more like it")
        lastScheduled[key]?.repeats = 0
    }

    /// Writes the count of every scheduled run held back (of one mod, or all): before the mod goes, when the views
    /// stop, and when Coral quits, so no run goes uncounted.
    func flushScheduled(mod: String? = nil) {
        for key in lastScheduled.keys.sorted() where mod == nil || key.hasPrefix(mod! + "\u{0}") { flushScheduled(key) }
    }

    private func refuse<T>(_ mod: String, power: String, summary: String, _ refusal: BrokerRefusal, scheduled: Bool = false) -> Result<T, BrokerRefusal> {
        let time = now()
        // While paused, the pause's own line says it: what follows is dropped. The same refusal again within a
        // minute is counted, and written once, with its count, when something else is logged.
        if !paused.contains(mod) {
            let key = power + "\u{0}" + summary + "\u{0}" + refusal.reason
            if let last = lastRefusal[mod], last.key == key, time.timeIntervalSince(last.at) < limits.refusalWindow {
                lastRefusal[mod]?.repeats += 1
            } else {
                flushRepeats(mod)
                log(mod, power, summary, .refused, reason: refusal.reason)
                lastRefusal[mod] = (key, time, power, summary, refusal.reason, 0)
            }
        }
        // A scheduled run's refusal is said and kept (`counts` tells the view's data whether to try again), but it
        // repeats on a clock, so it is not the mod trying something new: no pause from it.
        guard refusal.counts, !scheduled else { return .failure(refusal) }
        var recent = (refusedAt[mod] ?? []).filter { time.timeIntervalSince($0) < limits.refusalWindow }
        recent.append(time)
        refusedAt[mod] = recent
        if recent.count >= limits.refusals, !paused.contains(mod) {
            flushRepeats(mod)
            log(mod, "pause", summary, .refused, reason: "paused after \(limits.refusals) refusals in a minute; nothing more is logged until it is resumed")
            paused.insert(mod)
            endJobs(of: mod)
            onPause?(mod)
        }
        return .failure(refusal)
    }

    /// Writes the count of a refusal that came again, if it did.
    private func flushRepeats(_ mod: String) {
        guard let last = lastRefusal[mod], last.repeats > 0 else { return }
        lastRefusal[mod] = nil
        log(mod, last.power, last.summary, .refused, reason: "\(last.reason) (\(last.repeats) more like it)")
    }

    private func log(_ mod: String, _ power: String, _ summary: String, _ outcome: PowerUse.Outcome, reason: String? = nil,
                     bytes: Int = 0, exitCode: Int? = nil) {
        store.log(PowerUse(mod: mod, power: power, summary: PartFinding.plain(summary, limit: 300),
                           outcome: outcome, reason: reason.map { PartFinding.plain($0, limit: 300) }, bytes: bytes,
                           exitCode: exitCode, time: now()))
    }

    /// The command as the log shows it: fixed words as they are, each slot's value, a text slot only as its length
    /// (its words are the person's, and the log is not where they go).
    nonisolated static func summary(_ entry: PartPowers.Run, values: [String: String]) -> String {
        var words: [String] = []
        for element in entry.argv.elements {
            switch element {
            case .fixed(let word): words.append(word)
            case .slot(let slot):
                if case .text = slot.kind {
                    words.append("<text \(values[slot.name]?.unicodeScalars.count ?? 0)>")
                } else {
                    words.append(values[slot.name] ?? "?")
                }
            }
        }
        if let stdin = entry.stdin { words.append("< <text \(values[stdin.name]?.unicodeScalars.count ?? 0)>") }
        return words.joined(separator: " ")
    }

    /// Whether `folder` is a project Coral has, and its real path.
    func project(at folder: String) -> String? {
        RealPath.of(folder).flatMap { realProjects().contains($0) ? $0 : nil }
    }

    /// A herdr mod's command refused before it could be any of its `runs` (P8.9 S5b): logged as `exec` alone (its
    /// words are the mod's, and may hold what it read). It never counts toward the pause: a herdr mod asks for what its card said is off
    /// whenever its code gets there, and nothing runs.
    func refuseExec(_ mod: String) -> BrokerRefusal {
        let refusal = BrokerRefusal("not a command it may run now", counts: false)
        let _: Result<Void, BrokerRefusal> = refuse(mod, power: "runs", summary: "exec", refusal)
        return refusal
    }

    private func realProjects() -> [String] {
        projectFolders().compactMap(RealPath.of)
    }
}
