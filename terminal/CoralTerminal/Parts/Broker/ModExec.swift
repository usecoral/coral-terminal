import CoralKit
import CoralParts
import Foundation

/// A herdr mod's `exec` (P8.9 S5b, docs/36 §17.8): the whole command as its code asked for it, held to what the person
/// said yes to. It runs only when it is one of the mod's `powers.runs`, every word of it (`HerdrPowers.match`), and then
/// as any mod's command does, through the broker and every check it has: the yes, the pinned program, the slots, the
/// project's folder, the environment, the limits. Nothing the mod sent besides those words and a project's folder is
/// used: no environment, no input, no other machine, no other folder.
///
/// **From a press.** A command runs from the person's activation, or from the code that waited for one it started
/// (`await exec(…)`, then another): that code spends the same activation's budget, for `chainSeconds` after the press.
///
/// **On its own (S4).** With no press (a timer, a task, herdr's `init`, what waited for one of those) only a command
/// whose entry repeats (`every`, which the card shows: "up to every 10 s") runs, as a view's data does: while the mod
/// shows with its gate open (`PartsManager.runsOnItsOwn`), through the broker's scheduled path, and each entry at
/// most once in its `every` in a project. One asked for sooner, or while the mod is hidden, waits (up to its `every`
/// and a minute) rather than failing: herdr's own loops ask every 250 ms and would feed themselves on refusals, and
/// Coral draws a mod once at load, before it shows, so `init`'s commands come before the mod is on screen.
@MainActor
final class ModExec {
    static let waitingMax = 16
    /// Of those, the most that wait with no press: a timer's loop never takes the room a press needs (code review).
    static let waitingOnItsOwnMax = 8
    static let atOnce = 2
    static let chainSeconds = 60.0
    /// How long an answer's own event may take to come round: past it, what waited for it has no press.
    static let answerSeconds = 5.0
    static let wordsMax = 70
    static let bytesMax = 64 * 1024
    /// What of herdr's options is read; any other is refused, never left out in silence.
    static let options: Set<String> = ["cwd", "on", "timeout"]

    /// Refusals answered a minute, a mod: past it they go unanswered, so a mod that asks again on each refusal stops.
    static let refusalsPerMinute = 30

    private struct Job {
        let request: CommandRequest
        let manifest: PartManifest
        let project: String
        let ends: Date
        let holds: @MainActor () -> Bool
        /// With no press: the copy that must still show, the entry's place in its pace and how often it may run.
        var onItsOwn: (copy: String, pace: String, every: TimeInterval)?
        let finish: @MainActor (Result<CommandReply, BrokerRefusal>) -> Void
    }

    private struct Chain {
        let grant: ModActivationGrant
        let ends: Date
        let holds: @MainActor () -> Bool
        /// When its answer was handed back; nil for the press itself.
        var answered: Date?
        /// Set once the answer it goes with was seen: it is over when that event's acts were decided on.
        var used = false
    }

    private weak var manager: PartsManager?
    private var waiting: [String: [Job]] = [:]
    private var running: [String: Int] = [:]
    /// Where a press's budget goes on, by copy and the event its command's answer comes back as.
    private var chains: [String: Chain] = [:]
    private var refusedAt: [String: [Date]] = [:]
    /// When each entry last started with no press, by mod, entry and project (`Job.onItsOwn`).
    private var ranOnItsOwn: [String: Date] = [:]
    /// The pump waiting for the first job whose turn comes, by mod.
    private var later: [String: Task<Void, Never>] = [:]
    var now: () -> Date = { Date() }
    /// Whether the mod is a herdr one: only those have an `exec` at all. Tests say so of theirs.
    var isHerdr: (String) -> Bool = { _ in false }
    /// Whether a copy may run a command with no press now (`PartsManager.runsOnItsOwn`). Tests say so of theirs.
    var runsOnItsOwn: (String) -> Bool = { _ in false }

    init(_ manager: PartsManager?) { self.manager = manager }

    private static let instances = NSMapTable<PartsManager, ModExec>.weakToStrongObjects()
    static func of(_ manager: PartsManager) -> ModExec? { instances.object(forKey: manager) }

    static func register(_ manager: PartsManager) {
        let exec = ModExec(manager)
        exec.isHerdr = { [weak manager] in manager?.isHerdrMod($0) == true }
        exec.runsOnItsOwn = { [weak manager] in manager?.runsOnItsOwn($0) == true }
        // A copy shown again: what it asked for on its own while hidden may start.
        manager.observeCopies { [weak exec] change in if change == .synced { exec?.pumpAll() } }
        instances.setObject(exec, forKey: manager)
        manager.handle("herdr.exec") { [weak exec] effect, context in exec?.take(effect, context) ?? .refused("Coral is closing") }
        manager.whenUnloaded { [weak exec] in exec?.forget($0) }
    }

    func forget(_ mod: String) {
        waiting[mod] = nil
        refusedAt[mod] = nil
        later.removeValue(forKey: mod)?.cancel()
        chains = chains.filter { $0.key.split(separator: "\u{0}").first.map(String.init) != mod }
        ranOnItsOwn = ranOnItsOwn.filter { $0.key.split(separator: "\u{0}").first.map(String.init) != mod }
    }

    /// `.done` for a refusal that was answered (its promise fails) too: the next command in the event is decided on its
    /// own. Past `refusalsPerMinute` it is refused with no answer, and the dispatcher's own log says so, spaced.
    func take(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        guard let onResult = effect.args["onResult"]?.string else { return .refused("onResult is missing") }
        let mod = context.mod
        guard let manager, let broker = manager.broker else { return .refused("Coral is closing") }
        var program = "a command"
        guard isHerdr(mod) else { return .refused("only a herdr mod has exec") }
        func refuse(_ reason: String, say: Bool = true) -> ModEffectOutcome {
            let time = now()
            var recent = refusedAt[mod, default: []].filter { time.timeIntervalSince($0) < 60 }
            guard recent.count < Self.refusalsPerMinute else { return .refused("too many commands were refused; it can ask again in a minute") }
            recent.append(time)
            refusedAt[mod] = recent
            // The reason may hold the mod's words (an option's name): those go to its own log alone.
            _ = broker.refuseExec(mod)
            PartFiles.log("exec was refused: \(program): \(PartFinding.plain(reason, limit: 200))\n", for: mod, in: manager.folder)
            // Said in its place too, within the same cap: past it a mod's asking is silent.
            if say { manager.sayRefused(mod, program: HerdrPowers.isKnown(program) ? program : nil) }
            _ = context.answer(onResult, PartsManager.resultPayload(.failure(BrokerRefusal(reason))))
            return .done
        }
        guard case .array(let list)? = effect.args["argv"], (1...Self.wordsMax).contains(list.count) else { return refuse("it is not a command's words") }
        let argv = list.compactMap(\.string)
        guard argv.count == list.count, argv.reduce(0, { $0 + $1.utf8.count }) <= Self.bytesMax else { return refuse("a command's words are text, \(Self.bytesMax / 1024) KB at most") }
        program = PartFinding.plain(argv[0], limit: 40)
        guard case .object(let options)? = effect.args["options"] else { return refuse("its options are not an object") }
        if let extra = options.keys.sorted().first(where: { !Self.options.contains($0) }) {
            return refuse("\(PartFinding.plain(extra, limit: 32)) is not an option Coral runs a command with")
        }
        if let other = ModMachine.refusal(options["on"], key: "on") { return refuse(other) }
        if let timeout = options["timeout"], timeout != .null {
            guard case .number(let ms) = timeout, ms.isFinite, ms > 0, ms <= 30_000 else { return refuse("a command runs 30 seconds at most") }
        }
        // First what it is and that a person asked: nothing of the Mac is looked at for a command that can't run.
        guard let match = HerdrPowers.match(argv, in: context.manifest.powers.runs) else { return refuse("not in what you allowed") }
        let grant = activation(context)
        let every = context.manifest.powers.runs[match.index].every
        // A press Coral didn't take (held by a card, stale, a kind that starts nothing) is refused, never run as a timer's.
        if grant == nil, context.activation != nil { return refuse("a command runs from a press", say: false) }
        if grant == nil {
            guard let every else { return refuse("a command runs from a press", say: false) }
            guard every > 0 else { return refuse("a command runs from a press", say: false) }
        }
        // Where: the project it shows in, or another project of the person's it names; whether the yes covers that one
        // is the broker's, by its own grant and the command's own scope.
        guard let shown = context.project, let folder = manager.projectFolder?(shown), let here = RealPath.of(folder) else {
            return refuse("it runs only where it shows in a project")
        }
        var project = here
        switch options["cwd"] {
        case nil, .null?: break
        case .string(let cwd)?:
            if cwd.isEmpty { break }
            guard let named = RealPath.of(cwd) == here ? here : broker.project(at: cwd) else { return refuse("it runs only in a project's own folder") }
            project = named
        default: return refuse("cwd is a folder")
        }
        guard waiting[mod, default: []].count < Self.waitingMax else { return refuse("\(Self.waitingMax) commands wait already", say: false) }
        if grant == nil, waiting[mod, default: []].filter({ $0.onItsOwn != nil }).count >= Self.waitingOnItsOwnMax {
            return refuse("\(Self.waitingOnItsOwnMax) commands wait already for their turn", say: false)
        }
        if let over = grant?.grant.take(["run"]) { return refuse("one press runs at most \(ModActivationRules.caps[over] ?? 0) commands", say: false) }

        var request = CommandRequest(run: context.manifest.powers.runs[match.index].argv.fixedStart.joined(separator: " "), values: match.values)
        request.entry = match.index
        request.everyProject = project != here
        let key = Self.key(context, onResult), answer = context.answer, masks = ["git", "gh", "glab"].contains(argv[0])
        let logFolder = manager.folder, shownProgram = program
        // On its own: its turn may be an `every` away, and it then has as long again as a press's chain would.
        let ends = grant?.ends ?? now().addingTimeInterval(TimeInterval(every ?? 0) + Self.chainSeconds)
        var job = Job(request: request, manifest: context.manifest, project: project, ends: ends, holds: context.holds) { [weak self] result in
            if case .failure(let refusal) = result {
                PartFiles.log("exec was refused: \(shownProgram): \(PartFinding.plain(refusal.reason, limit: 200))\n", for: mod, in: logFolder)
            }
            // What waited for it goes on with the press's budget; set before the answer, which may be taken at once.
            if let grant { self?.chains[key] = Chain(grant: grant.grant, ends: grant.ends, holds: grant.holds, answered: self?.now()) }
            if !answer(onResult, masks ? Self.masked(PartsManager.resultPayload(result)) : PartsManager.resultPayload(result)), grant != nil { self?.chains[key] = nil }
        }
        if grant == nil, let every {
            job.onItsOwn = (context.copy, [mod, String(match.index), project].joined(separator: "\u{0}"), TimeInterval(every))
        }
        waiting[mod, default: []].append(job)
        pump(mod)
        return .done
    }

    /// The press this command comes from: the event's own, or the one a command it waited for came from. A chain is for
    /// the one answer it was made with, of the same version in the same project.
    private func activation(_ context: ModEffectContext) -> Chain? {
        let time = now()
        chains = chains.filter { chain in
            chain.value.ends > time && chain.value.holds() && chain.value.answered.map { time.timeIntervalSince($0) < Self.answerSeconds } ?? true
        }
        if let grant = context.activation {
            // As a button's own command: never a key, a field's Return or a notice.
            guard !context.stale, ModActivationRules.starting.contains(grant.kind) else { return nil }
            // A key command's are held by a card, a sheet or secure input, as every act of one is (`admit`).
            if grant.kind == .command, manager?.commandHeld?(context) != nil { return nil }
            return Chain(grant: grant, ends: time.addingTimeInterval(Self.chainSeconds), holds: context.holds)
        }
        let key = Self.key(context, context.event)
        guard let chain = chains[key] else { return nil }
        if chain.grant.kind == .command, manager?.commandHeld?(context) != nil { return nil }
        if !chain.used {
            chains[key]?.used = true
            // The event's acts are decided on in one go: after it, the chain is over.
            let grant = chain.grant
            Task { [weak self] in if let self, let held = self.chains[key], held.grant === grant, held.used { self.chains[key] = nil } }
        }
        return chain
    }

    private static func key(_ context: ModEffectContext, _ event: String) -> String {
        [context.mod, context.copy, context.project ?? "", event].joined(separator: "\u{0}")
    }

    /// When a job on its own may start: now, or its entry's `every` after it last did in that project.
    private func turn(_ job: Job) -> Date? {
        guard let own = job.onItsOwn, let last = ranOnItsOwn[own.pace] else { return nil }
        let next = last.addingTimeInterval(own.every)
        return next > now() ? next : nil
    }

    /// Whether a job's copy may run it now: a press's may; one on its own only while its copy shows.
    private func shows(_ job: Job) -> Bool { job.onItsOwn.map { runsOnItsOwn($0.copy) } ?? true }

    /// What shows changed (`PartsManager`'s sync): a job that waited for its copy to show may start.
    func pumpAll() {
        for mod in Array(waiting.keys) { pump(mod) }
    }

    private func pump(_ mod: String) {
        later.removeValue(forKey: mod)?.cancel()
        guard let broker = manager?.broker else { return }
        while running[mod, default: 0] < Self.atOnce, var jobs = waiting[mod], !jobs.isEmpty {
            // Asked for by a press that is over, waited past its end, or a version or a project that went: never started.
            let time = now()
            if let index = jobs.firstIndex(where: { $0.ends <= time || !$0.holds() }) {
                let job = jobs.remove(at: index)
                waiting[mod] = jobs.isEmpty ? nil : jobs
                job.finish(.failure(BrokerRefusal("it waited too long, or the view changed", counts: false)))
                continue
            }
            // The first that may start: a press's always may; one on its own once its turn came and while its copy
            // shows (hidden, its timers stop and its commands wait for it to show again, until they end).
            guard let index = jobs.firstIndex(where: { turn($0) == nil && shows($0) }) else {
                // None yet: the pump comes back for the soonest turn, or the soonest end.
                let soonest = (jobs.filter(shows).compactMap(turn) + jobs.map(\.ends)).min() ?? time
                let wait = max(0.01, soonest.timeIntervalSince(time))
                later[mod] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    self?.later[mod] = nil
                    self?.pump(mod)
                }
                return
            }
            let job = jobs.remove(at: index)
            waiting[mod] = jobs.isEmpty ? nil : jobs
            if let own = job.onItsOwn { ranOnItsOwn[own.pace] = time }
            running[mod, default: 0] += 1
            let scheduled = job.onItsOwn != nil
            Task { [weak self] in
                let result = await broker.run(job.request, for: job.manifest, project: job.project, scheduled: scheduled)
                guard let self else { return }
                self.running[mod, default: 1] -= 1
                job.finish(result)
                self.pump(mod)
            }
        }
    }

    /// A login written in an address (`https://name:token@host`) never reaches a mod: `git remote -v` prints them. Of
    /// what is handed back, so an address cut at its end is cut here too. One pass over the bytes.
    nonisolated static func masked(_ payload: JSONValue) -> JSONValue {
        guard case .object(var fields) = payload else { return payload }
        for name in ["stdout", "stderr"] {
            guard let text = fields[name]?.string, text.utf8.count > 0 else { continue }
            let cap = name == "stdout" ? PartsManager.resultBytes : PartsManager.resultErrorBytes
            fields[name] = .string(masked(text, cut: text.utf8.count >= cap - 4 || (name == "stdout" && fields["truncated"] == .bool(true))))
        }
        return .object(fields)
    }

    nonisolated static func masked(_ text: String, cut: Bool) -> String {
        let bytes = Array(text.utf8)
        let slash = UInt8(ascii: "/"), back = UInt8(ascii: "\\"), colon = UInt8(ascii: ":"), at = UInt8(ascii: "@")
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            // "://", or "://" as JSON may write it.
            var start: Int?
            if bytes[i] == colon {
                if i + 2 < bytes.count, bytes[i + 1] == slash, bytes[i + 2] == slash { start = i + 3 }
                else if i + 4 < bytes.count, bytes[i + 1] == back, bytes[i + 2] == slash, bytes[i + 3] == back, bytes[i + 4] == slash { start = i + 5 }
            }
            guard let start else { out.append(bytes[i]); i += 1; continue }
            out += bytes[i..<start]
            // To the end of who and where: a slash, a space, a quote.
            var end = start, last: Int?
            while end < bytes.count, bytes[end] > 0x20, ![slash, back, UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "<"), UInt8(ascii: ">")].contains(bytes[end]) {
                if bytes[end] == at { last = end }
                end += 1
            }
            // Cut before its end: what it is can't be told, so none of it goes.
            if cut, end == bytes.count { return String(decoding: out, as: UTF8.self) }
            i = last.map { $0 + 1 } ?? start
        }
        return String(decoding: out, as: UTF8.self)
    }
}
