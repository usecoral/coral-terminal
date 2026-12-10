import AppKit
import CoralKit
import CoralParts
import Foundation

/// SW · Claude's working words (docs/36 §6.2), the app's side: which words each Claude start Coral makes gets, the
/// stock of fresh ones, when Coral asks for more, and the probe that gates every file with words.
///
/// - **A start never waits** (§6.2 4). `prepareStart(project:executable:)` runs before Coral writes the start's
///   settings: for each mod that is on, not paused and has its yes in that project, up to 12 unseen words from its
///   stock, then its file's `words`; all mods together, 20 at most, `replace` if any says so (§6.2 5). Only from what
///   is in memory. With no spinner mod loaded it returns at once (E). Drawn words are held back from other starts
///   until the start's own file holds them (`used`) or the start went without (`release`).
/// - **The probe** (review rounds 1 and 2). Only Claude Code itself (`SpinnerProbe.binary`: the native build or the npm
///   `cli.js`, never a shim) gets words, and only a mix of words (the union of the sets of every mod that counts, with
///   the combined mode) that was tried on that exact binary (path, inode, change time, size, time). A refusal is logged
///   once and never tried again for that mix and binary; no clear answer is tried again after 1, 10, then 60 minutes.
/// - **Asked ahead** (§6.2 3, 4). After a start, for each such mod with `ask` and fewer than 12 unseen: when Coral hasn't
///   asked in the last hour (after refills that kept no word: 1 h, then 4 h, then 24 h), it asks through K14's own
///   machinery (`ModAsks`), counted against that mod's caps. Only while the mod is on and allowed and a Claude start
///   happened in the last day. An ask refused before it ran waits 5 minutes when it clears by itself, else an hour.
/// - **Typed `claude`** (§6.2 6). Its own words file beside the hooks file, for the one binary it was tried on
///   (`AgentHooks.writeTypedWords`): every mod that is on, has a yes somewhere and no Don't allow anywhere. Written
///   again when a yes, a Don't allow or an Ask again changes (`grantsChanged`).
/// - **Kept** in Coral's own folder: when Coral last asked and how many refills kept nothing are written at once; what
///   was seen is written behind, and at quit within a second (`flushNow`).
/// - **Logged** (§6.2 7): each refill a line in the power log (count, size and time); the words only in the mod's `.log`.
/// - Claude Code only.
@MainActor
final class ModSpinner {
    /// Every side effect, so tests run on temp folders, a clock, a fake ask and a fake probe, never a real `claude`.
    struct Seams {
        /// The person's mods that are loaded (on), with their manifests.
        var mods: @MainActor () -> [PartManifest]
        /// Whether the mod may change the words in this project (a real folder): not paused, not Don't allow, its yes
        /// there holds for these powers.
        var allowed: @MainActor (_ manifest: PartManifest, _ realFolder: String) -> Bool
        /// For a typed `claude`: a yes in some project, no Don't allow in any, not paused.
        var allowedAnywhere: @MainActor (_ manifest: PartManifest) -> Bool
        /// SW2: a yes given for All projects on the card asked when the mod was added reaches this project (its real
        /// folder) with no card (`PartBroker.extend`: never past a Don't allow, a yes taken back here, or Some). True
        /// when it did. A start never raises a card (the user, 2026-12-03).
        var carry: @MainActor (_ manifest: PartManifest, _ realFolder: String) -> Bool
        /// SW2: the card asked when a mod is added (`ModConsent.added`), for a mod that isn't settled yet.
        var askWhenAdded: @MainActor (_ manifest: PartManifest) -> Void = { _ in }
        /// Coral's ask (`ModAsks.askForWords`): the answer's text, or why there is none. `started` is called once the
        /// ask really runs (past every check and cap).
        var ask: @MainActor (_ manifest: PartManifest, _ realFolder: String, _ prompt: String,
                             _ started: @escaping @MainActor () -> Void) async -> Result<String, WordsAskFailure>
        /// Tries a mix of words on a Claude binary (`SpinnerProbe.run`).
        var probe: @Sendable (_ candidate: SpinnerProbe.Candidate, _ binary: SpinnerProbe.Binary) async -> SpinnerProbe.Outcome
        /// The binary at a path when it is Claude Code itself, as the probe names it; nil for anything else.
        var binary: @Sendable (_ url: URL) -> SpinnerProbe.Binary? = SpinnerProbe.binary
        /// Every Claude Code binary a typed `claude` could run (each `claude` on the person's PATH that is Claude Code
        /// itself, by identity, at most 4): the launcher picks the one it really runs.
        var typedBinaries: @MainActor () async -> [SpinnerProbe.Binary]
        /// Writes the typed `claude`'s words files, one per binary the mix was accepted on (none: removes them).
        var writeTyped: @MainActor (_ setting: SpinnerSetting?, _ binaries: [SpinnerProbe.Binary]) -> Void
        /// A line in the power log (never the words).
        var logPower: @MainActor (_ mod: String, _ outcome: PowerUse.Outcome, _ summary: String, _ reason: String?, _ bytes: Int) -> Void
        /// A line in the mod's own `.log` (the words go here only).
        var logMod: @MainActor (_ mod: String, _ text: String) -> Void
        var stock: SpinnerStock
        var now: () -> Date = { Date() }
    }

    /// What one start drew: its setting, and the words of it that came from each mod's stock (held back from other
    /// starts until `used` or `release`).
    struct Draw: Equatable, Sendable {
        var setting: SpinnerSetting
        var fromStock: [String: [String]]
    }

    /// Posted when a yes, a Don't allow or an Ask again changes (review round 2, H5 and J).
    static let grantsChanged = Notification.Name("CoralTerminalSpinnerGrantsChanged")

    /// Ask again for a mod at most this often (§6.2 4).
    static let askEvery: TimeInterval = 3600
    /// After refills in a row that kept no word (F5): the 1st, 2nd and 3rd or more.
    static let backoff: [TimeInterval] = [3600, 4 * 3600, 24 * 3600]
    /// An ask refused before it ran: again after this when it clears by itself, else after an hour (J).
    static let retrySoon: TimeInterval = 300
    static let retryLater: TimeInterval = 3600
    /// A probe with no clear answer is tried again after these (review round 2, B).
    static let probeRetry: [TimeInterval] = [60, 600, 3600]
    /// Only while Claude was started in this long (§6.2 4).
    static let startedWithin: TimeInterval = 24 * 3600

    private enum ProbeState {
        case running(count: Int)
        case accepted
        case refused
        case inconclusive(at: Date, count: Int)
    }

    private struct ProbeKey: Hashable {
        let binary: SpinnerProbe.Binary
        let digest: String
    }

    var seams: Seams
    /// When Coral last started Claude.
    private(set) var lastStart: Date?
    /// The mods whose ask runs now.
    private(set) var asking: Set<String> = []
    /// Probes on their way (tests wait for none).
    private(set) var probesRunning = 0
    /// Each mod's stock as Coral holds it; written to disk behind it.
    private var kept: [String: SpinnerStock.Kept] = [:]
    private let writer: StockWriter
    private var loading: Set<String> = []
    /// Mods removed while something of theirs was on its way (F): nothing of them is kept after.
    private var removedIDs: Set<String> = []
    /// Stock words a start drew and hasn't written or let go of yet (G).
    private var reserved: [String: [String: Int]] = [:]
    private var retryAfter: [String: Date] = [:]
    private var askedAt: [String: Date] = [:]
    private var startedNow: Set<String> = []
    /// A start found the mod allowed before its stock was read: its refill check waits for the read.
    private var refillAfterLoad: [String: (manifest: PartManifest, folder: String)] = [:]
    private var probes: [ProbeKey: ProbeState] = [:]
    private var validity: [String: Bool] = [:]
    private var typedKey: [String]?
    private var typedRun = 0
    /// Whether a typed words file was asked for in this run.
    private var typedWritten = false
    /// Each mod's generation: removing it starts a new one, so nothing of an ask begun before reaches a mod installed
    /// again under the same id (round 3).
    private var generations: [String: Int] = [:]
    private var observers: [NSObjectProtocol] = []
    /// SW2.3: mods whose words the last probe of them refused, and whether the last Claude Coral started was Claude Code
    /// itself (nil: none started yet).
    /// Per mod, each binary's last answer (true: took them): refused only when every binary tried said no (code
    /// review, 6).
    private var probeAnswers: [String: (digest: String, byBinary: [String: Bool])] = [:]

    /// Notes a binary's answer for these mods' current mix; answers for an older mix are dropped (re-review, 2).
    private func noteAnswer(_ took: Bool, mods: [String], digest: String, binary: String) {
        for mod in mods {
            if probeAnswers[mod]?.digest != digest { probeAnswers[mod] = (digest, [:]) }
            probeAnswers[mod]?.byBinary[binary] = took
        }
    }
    private(set) var startedClaudeCode: Bool?

    init(_ seams: Seams) {
        self.seams = seams
        writer = StockWriter(stock: seams.stock)
    }

    // MARK: A start

    /// The words for the Claude start Coral is about to make in `project` (its folder) with the Claude at `executable`.
    /// Nil: no key. Never waits on an ask or a probe; what isn't known yet gives no words this time.
    func prepareStart(project folder: String, executable: URL) async -> Draw? {
        // No spinner mod: nothing at all happens (E).
        guard !spinnerMods().isEmpty else { return nil }
        lastStart = seams.now()
        let binaryOf = seams.binary
        let (real, binary) = await Task.detached(priority: .userInitiated) { (RealPath.of(folder), binaryOf(executable)) }.value
        startedClaudeCode = binary != nil
        guard let real else { return nil }
        var counting: [(manifest: PartManifest, stock: SpinnerStock.Kept)] = []
        var due: [PartManifest] = []
        for manifest in spinnerMods() {
            // No yes here yet: one given for All projects carries; otherwise the start goes without this mod's words.
            guard seams.allowed(manifest, real) || (seams.carry(manifest, real) && seams.allowed(manifest, real)) else { continue }
            guard manifest.spinner != nil else { continue }
            guard let stock = held(manifest.id) else {
                // Its stock is read in the background: the refill check runs once it is in (the first start after a
                // yes used to skip it, found on the user's Mac, 2026-12-03).
                refillAfterLoad[manifest.id] = (manifest, real)
                continue
            }
            due.append(manifest)
            counting.append((manifest, stock))
        }
        defer { for manifest in due { refillIfDue(manifest, folder: real) } }
        guard let binary, let mix = mix(counting), accepted(mix, on: binary, mods: counting.map(\.manifest.id)) else { return nil }
        var parts: [(mode: SpinnerMode, words: [String])] = []
        var fromStock: [String: [String]] = [:]
        for (manifest, stock) in counting {
            guard let spinner = manifest.spinner else { continue }
            let held = reserved[manifest.id] ?? [:]
            let fresh = Array(stock.unseen.filter { held[$0] == nil }.prefix(SpinnerWords.takePerStart))
            var words = fresh
            if words.count < SpinnerWords.takePerStart {
                let taken = Set(words.map { $0.lowercased() })
                let own = SpinnerWords.clean(spinner.words, limit: SpinnerWords.fileMax).filter { !taken.contains($0.lowercased()) }
                words += own.shuffled().prefix(SpinnerWords.takePerStart - words.count)
            }
            parts.append((spinner.mode, words))
            fromStock[manifest.id] = fresh
        }
        // The mode written is the one probed with the mix (round 3), never another.
        guard var setting = SpinnerSetting.combined(parts) else { return nil }
        setting.mode = mix.mode
        let shown = Set(setting.verbs)
        let draw = Draw(setting: setting, fromStock: fromStock.mapValues { $0.filter(shown.contains) }.filter { !$0.value.isEmpty })
        // Held back from other starts until this one wrote them or let them go (G).
        for (mod, words) in draw.fromStock { for word in words { reserved[mod, default: [:]][word, default: 0] += 1 } }
        return draw
    }

    /// The start's own file holds `draw`'s words: those from a stock are seen now.
    func used(_ draw: Draw) {
        release(draw)
        for (mod, words) in draw.fromStock where kept[mod] != nil && !removedIDs.contains(mod) {
            kept[mod]?.markSeen(words)
            writer.put(mod, kept[mod])
        }
    }

    /// The start went without its own file (or didn't happen): its words are free for the next.
    func release(_ draw: Draw) {
        for (mod, words) in draw.fromStock {
            for word in words {
                guard let count = reserved[mod]?[word] else { continue }
                reserved[mod]?[word] = count > 1 ? count - 1 : nil
            }
        }
    }

    // MARK: The stock in memory

    /// The mod's stock when it has been read; else nil, and it is read in the background.
    private func held(_ mod: String) -> SpinnerStock.Kept? {
        removedIDs.remove(mod)
        if let found = kept[mod] { return found }
        load(mod)
        return nil
    }

    private func load(_ mod: String) {
        guard loading.insert(mod).inserted else { return }
        let writer = writer
        Task {
            let read = await Task.detached(priority: .utility) { writer.read(mod) }.value
            loading.remove(mod)
            if kept[mod] == nil, !removedIDs.contains(mod) { kept[mod] = read }
            if let waiting = refillAfterLoad.removeValue(forKey: mod) { refillIfDue(waiting.manifest, folder: waiting.folder) }
            refreshTyped(force: true)
        }
    }

    /// Reads every spinner mod's stock that isn't held yet, and waits for it (tests, and the first sync).
    func warm() async {
        for manifest in spinnerMods() where kept[manifest.id] == nil {
            let writer = writer, mod = manifest.id
            kept[mod] = await Task.detached { writer.read(mod) }.value
        }
    }

    /// Waits for every write so far (tests).
    func flush() async {
        let writer = writer
        await Task.detached { _ = writer.drain(before: .distantFuture) }.value
    }

    /// Writes what is still waiting, within `seconds` (D: at quit). False when it couldn't in time.
    @discardableResult
    func flushNow(within seconds: TimeInterval = 1) -> Bool {
        writer.drain(before: Date().addingTimeInterval(seconds))
    }

    /// Writes what is held for `mod` at once, off the main actor (round 3); at quit `flushNow` waits for it, a second
    /// at most.
    private func writeNow(_ mod: String) {
        writer.put(mod, kept[mod])
    }

    /// A mod's whole set as it may be shown: its stock and its file's words, cleaned, with its mode.
    private func candidate(_ manifest: PartManifest, _ stock: SpinnerStock.Kept) -> SpinnerProbe.Candidate? {
        guard let spinner = manifest.spinner else { return nil }
        let words = SpinnerWords.clean(stock.words + spinner.words, limit: SpinnerProbe.candidateMax)
        return words.isEmpty ? nil : SpinnerProbe.Candidate(mode: spinner.mode, words: words)
    }

    /// What is tried (P1): the union of every counting mod's set, with the mode they would show together. One mod: its
    /// own set, as before.
    private func mix(_ counting: [(manifest: PartManifest, stock: SpinnerStock.Kept)]) -> SpinnerProbe.Candidate? {
        let sets = counting.compactMap { candidate($0.manifest, $0.stock) }
        guard !sets.isEmpty else { return nil }
        if sets.count == 1 { return sets[0] }
        let words = SpinnerWords.clean(sets.flatMap(\.words), limit: SpinnerProbe.candidateMax * sets.count)
        let mode: SpinnerMode = sets.contains { $0.mode == .replace } ? .replace : .append
        return SpinnerProbe.Candidate(mode: mode, words: words)
    }

    // MARK: The probe

    /// Whether this mix was accepted on this binary; when it wasn't tried yet (or its last try had no clear answer and
    /// its wait is over), it is tried in the background.
    private func accepted(_ candidate: SpinnerProbe.Candidate, on binary: SpinnerProbe.Binary, mods: [String]) -> Bool {
        let key = ProbeKey(binary: binary, digest: candidate.digest)
        var tries = 0
        switch probes[key] {
        case .accepted?: return true
        case .running?, .refused?: return false
        case .inconclusive(let at, let count)?:
            let wait = Self.probeRetry[min(count, Self.probeRetry.count) - 1]
            guard abs(seams.now().timeIntervalSince(at)) >= wait else { return false }
            tries = count
        case nil: break
        }
        probes[key] = .running(count: tries)
        probesRunning += 1
        let probe = seams.probe
        Task {
            let outcome = await probe(candidate, binary)
            probesRunning -= 1
            switch outcome {
            case .accepted:
                probes[key] = .accepted
                noteAnswer(true, mods: mods, digest: candidate.digest, binary: binary.path)
            case .refused:
                probes[key] = .refused
                noteAnswer(false, mods: mods, digest: candidate.digest, binary: binary.path)
                for mod in mods {
                    seams.logPower(mod, .failed, "working words · probe · \(candidate.words.count) words", "Claude Code didn't take them", 0)
                    seams.logMod(mod, "working words: Claude Code at \(binary.path) didn't take these words; none are shown until they or Claude change\n")
                }
            case .inconclusive:
                probes[key] = .inconclusive(at: seams.now(), count: tries + 1)
            }
            refreshTyped(force: true)
        }
        return false
    }

    // MARK: Refills

    /// Why a refill for this mod doesn't start now, or nil when it may (the policy of §6.2 4, in one place).
    func refillRefusal(_ manifest: PartManifest, folder real: String) -> String? {
        let time = seams.now()
        guard let spinner = manifest.spinner, let prompt = spinner.ask, !prompt.isEmpty else { return "it has no ask" }
        guard manifest.powers.agents.contains("ask"), manifest.powers.agents.contains("spinner") else { return "it lacks the power" }
        guard spinnerMods().contains(where: { $0.id == manifest.id && $0 == manifest }) else { return "it is off" }
        guard seams.allowed(manifest, real) else { return "it has no yes here" }
        guard let lastStart, time.timeIntervalSince(lastStart) < Self.startedWithin else { return "Claude wasn't started in the last day" }
        guard !asking.contains(manifest.id) else { return "an ask is going" }
        guard let stock = kept[manifest.id] else { return "its stock isn't read yet" }
        guard stock.unseen.count < SpinnerWords.takePerStart else { return "the stock has enough" }
        let failures = stock.failures ?? 0
        let wait = failures > 0 ? Self.backoff[min(failures, Self.backoff.count) - 1] : Self.askEvery
        // Within the wait either way: a time ahead of the clock (a clock set back) waits too.
        for asked in [stock.askedAt, askedAt[manifest.id]].compactMap({ $0 }) where abs(time.timeIntervalSince(asked)) < wait {
            return failures > 0 ? "waiting after \(failures) refills that kept no word" : "asked in the last hour"
        }
        if let after = retryAfter[manifest.id], time < after { return "refused a moment ago" }
        return nil
    }

    /// Starts a refill for the mod when one is due, in the background. True when it started.
    @discardableResult
    func refillIfDue(_ manifest: PartManifest, folder real: String) -> Bool {
        guard refillRefusal(manifest, folder: real) == nil, let prompt = manifest.spinner?.ask else { return false }
        let mod = manifest.id
        asking.insert(mod)
        retryAfter[mod] = seams.now().addingTimeInterval(Self.retrySoon)
        let generation = generations[mod, default: 0]
        Task {
            let result = await seams.ask(manifest, real, prompt) { [weak self] in
                guard self?.generations[mod, default: 0] == generation else { return }
                self?.started(mod)
            }
            asking.remove(mod)
            // Removed (and maybe installed again) while it was asked: none of it is kept.
            guard generations[mod, default: 0] == generation else {
                startedNow.remove(mod)
                return
            }
            finished(manifest, result)
        }
        return true
    }

    /// The ask really runs: the hour counts from now (#7b), written at once (D).
    private func started(_ mod: String) {
        guard !removedIDs.contains(mod) else { return }
        let time = seams.now()
        startedNow.insert(mod)
        askedAt[mod] = time
        retryAfter[mod] = nil
        kept[mod, default: SpinnerStock.Kept()].askedAt = time
        writeNow(mod)
    }

    private func finished(_ manifest: PartManifest, _ result: Result<String, WordsAskFailure>) {
        let mod = manifest.id
        let ran = startedNow.remove(mod) != nil
        // Removed while it was asked: nothing of it is kept (F).
        guard !removedIDs.contains(mod) else { return }
        var stock = kept[mod] ?? SpinnerStock.Kept()
        let before = stock.failures
        switch result {
        case .success(let text):
            let words = SpinnerWords.answer(text)
            let added = stock.add(words)
            let bytes = words.reduce(0) { $0 + $1.utf8.count }
            if added == 0 {
                // An answer that keeps no word is a failure (F5): the next ask waits longer.
                stock.failures = (stock.failures ?? 0) + 1
                seams.logPower(mod, .failed, "refill · 0 new words of \(words.count)", "the answer kept no word", bytes)
                seams.logMod(mod, "working words: the answer kept no word\(words.isEmpty ? " (no JSON array of words)" : "")\n")
            } else {
                stock.failures = nil
                seams.logPower(mod, .ran, "refill · \(added) new words of \(words.count)", nil, bytes)
                seams.logMod(mod, "working words: \(added) new:\n" + words.joined(separator: "\n") + "\n")
            }
        case .failure(let failure):
            if ran {
                stock.failures = (stock.failures ?? 0) + 1
            } else {
                retryAfter[mod] = seams.now().addingTimeInterval(failure.soon ? Self.retrySoon : Self.retryLater)
            }
            seams.logPower(mod, .failed, "refill", failure.reason, 0)
            seams.logMod(mod, "working words: no refill: \(failure.reason)\n")
        }
        kept[mod] = stock
        if stock.failures != before { writeNow(mod) } else { writer.put(mod, stock) }
        refreshTyped(force: true)
    }

    // MARK: A typed `claude`

    /// Writes the typed `claude`'s words file again: every mod that counts for it (`allowedAnywhere`), unseen words
    /// left unseen, only for a mix accepted on the binary it would run. Only when the mods that count changed, or
    /// `force`. Which mods count is worked out before anything is read; the rest runs after.
    func refreshTyped(force: Bool = false) {
        // No spinner mod and nothing written in this run: nothing to read, nothing to write (round 3).
        let loaded = spinnerMods()
        if loaded.isEmpty, !typedWritten {
            typedKey = []
            return
        }
        let mods = loaded.filter { seams.allowedAnywhere($0) }
        let key = mods.map { $0.id + "@" + $0.version.description }
        guard force || key != typedKey else { return }
        typedKey = key
        typedRun += 1
        let run = typedRun
        Task {
            let binaries = mods.isEmpty ? [] : await seams.typedBinaries()
            // A newer refresh started meanwhile: it writes.
            guard run == typedRun else { return }
            var setting: SpinnerSetting?
            var taking: [SpinnerProbe.Binary] = []
            let counting = mods.compactMap { manifest in held(manifest.id).map { (manifest: manifest, stock: $0) } }
            if let mix = mix(counting) {
                // Every binary is asked about (its probe starts when it wasn't tried); only those that took the mix get
                // a file.
                taking = binaries.filter { accepted(mix, on: $0, mods: counting.map(\.manifest.id)) }
            }
            if let mix = mix(counting), !taking.isEmpty {
                var parts: [(mode: SpinnerMode, words: [String])] = []
                for (manifest, stock) in counting {
                    guard let spinner = manifest.spinner else { continue }
                    var words = Array(stock.unseen.prefix(SpinnerWords.takePerStart))
                    if words.count < SpinnerWords.takePerStart {
                        let taken = Set(words.map { $0.lowercased() })
                        words += SpinnerWords.clean(spinner.words, limit: SpinnerWords.fileMax).filter { !taken.contains($0.lowercased()) }
                            .prefix(SpinnerWords.takePerStart - words.count)
                    }
                    parts.append((spinner.mode, words))
                }
                setting = SpinnerSetting.combined(parts)
                setting?.mode = mix.mode
            }
            if setting != nil { typedWritten = true }
            seams.writeTyped(setting, setting == nil ? [] : taking)
        }
    }

    // MARK: Settings › Mods (SW2.3)

    /// What the mod's row says of its words, from what Coral holds now (nothing is read or asked for it).
    struct Status: Equatable {
        enum State: Equatable {
            /// Unseen words from Coral's ask are waiting.
            case fresh
            /// None waiting; it asks the person's Claude (when Coral last asked; nil: not yet).
            case asks(Date?)
            /// Only its file's words, this many.
            case file(Int)
            /// Claude Code didn't take its words (the probe).
            case refused
            /// The Claude Coral starts isn't Claude Code itself (a version manager's shim): no words, by design.
            case notClaudeCode
        }
        var state: State
        /// A word to show: a fresh one, else one of its file's; cleaned. Nil when it has none yet.
        var word: String?
    }

    func status(_ manifest: PartManifest) -> Status? {
        guard let spinner = manifest.spinner else { return nil }
        // Not read yet: read in the background; the row shows the file's words meanwhile.
        if kept[manifest.id] == nil, !removedIDs.contains(manifest.id) { load(manifest.id) }
        let stock = kept[manifest.id]
        let own = SpinnerWords.clean(spinner.words, limit: SpinnerWords.fileMax)
        let unseen = SpinnerWords.clean(stock?.unseen ?? [], limit: SpinnerWords.stockMax)
        let word = unseen.first ?? own.first ?? SpinnerWords.clean(stock?.words ?? [], limit: SpinnerWords.stockMax).first
        if let answers = probeAnswers[manifest.id]?.byBinary, !answers.isEmpty, !answers.values.contains(true) {
            return Status(state: .refused, word: word)
        }
        if startedClaudeCode == false { return Status(state: .notClaudeCode, word: word) }
        if !unseen.isEmpty { return Status(state: .fresh, word: word) }
        let asks = manifest.powers.agents.contains("ask") && !(spinner.ask ?? "").isEmpty
        if asks { return Status(state: .asks(stock?.askedAt ?? askedAt[manifest.id]), word: word) }
        return Status(state: .file(own.count), word: word)
    }

    /// SW2: after each sync, every mod that changes the words and isn't answered yet gets its card (once; the card
    /// itself drops a mod answered meanwhile).
    func askWhereDue() {
        for manifest in spinnerMods() { seams.askWhenAdded(manifest) }
    }

    /// Forgets a removed mod's stock; anything of it still on its way keeps nothing (F).
    func removed(_ mod: String) {
        generations[mod, default: 0] += 1
        removedIDs.insert(mod)
        kept[mod] = nil
        reserved[mod] = nil
        refillAfterLoad[mod] = nil
        probeAnswers[mod] = nil
        writer.put(mod, nil)
        refreshTyped()
    }

    /// Writes the typed file again whenever a yes, a Don't allow or an Ask again changes (H5, J). `forget` drops what
    /// was read of the grants.
    func observeGrantChanges(forget: @escaping @MainActor () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: Self.grantsChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                forget()
                self?.refreshTyped(force: true)
            }
        })
    }

    /// Writes what is still waiting at quit, within a second (D).
    func flushAtQuit() {
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.flushNow(within: 1) }
        })
    }

    /// The loaded mods that change the words, by id. Whether a manifest is valid is worked out once per version.
    private func spinnerMods() -> [PartManifest] {
        seams.mods().filter { manifest in
            guard manifest.spinner != nil, manifest.powers.agents.contains("spinner"), manifest.kind == .part else { return false }
            let key = manifest.id + "@" + manifest.version.description + "@" + (ModGrant.spinnerHash(of: manifest) ?? "")
            if let known = validity[key] { return known }
            let valid = manifest.isValid
            validity[key] = valid
            return valid
        }.sorted { $0.id < $1.id }
    }
}

/// Each mod's stock written behind the main actor, the newest of each always last: what waits is taken and written
/// under one lock, so no older write can land after a newer one; `drain(before:)` gives up when that lock isn't free in
/// time (D: at most a second at quit).
nonisolated final class StockWriter: @unchecked Sendable {
    let stock: SpinnerStock
    private let pendingLock = NSLock()
    private let writeLock = NSLock()
    /// What waits, by mod: the stock to write, or nil to remove it.
    private var pending: [String: SpinnerStock.Kept?] = [:]
    private let queue = DispatchQueue(label: "app.usecoral.Terminal.spinner-stock", qos: .utility)

    init(stock: SpinnerStock) {
        self.stock = stock
    }

    func put(_ mod: String, _ kept: SpinnerStock.Kept?) {
        pendingLock.withLock { pending[mod] = .some(kept) }
        queue.async { [self] in _ = drain(before: .distantFuture) }
    }

    /// Writes everything waiting. False when the write lock wasn't free before `deadline`.
    @discardableResult
    func drain(before deadline: Date) -> Bool {
        guard writeLock.lock(before: deadline) else { return false }
        defer { writeLock.unlock() }
        let work = pendingLock.withLock { () -> [String: SpinnerStock.Kept?] in
            let taken = pending
            pending = [:]
            return taken
        }
        for (mod, kept) in work {
            if let kept { try? stock.write(mod, kept) } else { stock.remove(mod) }
        }
        return true
    }

    /// The stock on disk, after every write waiting for it.
    func read(_ mod: String) -> SpinnerStock.Kept {
        _ = drain(before: .distantFuture)
        return stock.read(mod)
    }
}

extension ModSpinner {
    /// Every Claude Code binary a typed `claude` could run, in the order a shell would find them: each `claude` in
    /// `path` (absolute folders only), then the common install places (`~/.local/bin`, `~/.claude/local`, Homebrew,
    /// `/usr/local/bin`), then `extra` (the catalog's). Kept only when it resolves to Claude Code itself
    /// (`SpinnerProbe.binary`: never a shim), once per identity, at most `limit`. Coral's own launcher on PATH resolves to
    /// a script, so it is left out like any other.
    /// Each is held to `ProgramPin.runnable` first (security review, M2): a regular file owned by the person or root, in a
    /// folder neither group nor others may write, never a shim and never inside a project (`projects`, real folders),
    /// so a repo's planted `node_modules/.bin/claude` on PATH is never run by the probe.
    nonisolated static func claudeBinaries(path: [String], extra: [String] = [], home: String, projects: [String] = [],
                                           limit: Int = 4) -> [SpinnerProbe.Binary] {
        // A project that is the home folder itself holds every install of the person's own (`~/.local/bin`,
        // `~/.local/share/claude/versions`): it would rule each of them out, and no typed `claude` got words (found on
        // the user's second Mac, 2026-12-05). A project inside home is still a project: a repo's `claude` stays out.
        let realHome = RealPath.of(home) ?? home
        let projects = projects.filter { $0 != home && $0 != realHome }
        var candidates = path.filter { $0.hasPrefix("/") }.map { ($0 as NSString).appendingPathComponent("claude") }
        candidates += [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        candidates += extra
        var found: [SpinnerProbe.Binary] = [], seen = Set<String>(), stamps = Set<SpinnerProbe.Binary>()
        for candidate in candidates where seen.insert(candidate).inserted {
            guard found.count < limit, FileManager.default.isExecutableFile(atPath: candidate),
                  ProgramPin.runnable(candidate, outside: projects) != nil,
                  let binary = SpinnerProbe.binary(URL(fileURLWithPath: candidate)),
                  // An npm `cli.js` is plain JavaScript Coral can't tell from a planted one: only the catalog's own
                  // (security re-review, L-a); a native build is Mach-O, checked by `SpinnerProbe.binary`.
                  !binary.path.hasSuffix("/cli.js") || extra.contains(candidate),
                  stamps.insert(binary).inserted else { continue }
            found.append(binary)
        }
        return found
    }
}

/// Why Coral's ask for a mod's working words gave no answer, in plain words.
struct WordsAskFailure: Error, Equatable, Sendable {
    let reason: String
    /// Whether it clears by itself in a moment (another ask going, Coral still looking): tried again after 5 minutes,
    /// not an hour (J).
    var soon = false
    init(_ reason: String, soon: Bool = false) {
        self.reason = reason
        self.soon = soon
    }
}

// MARK: The app's wiring

extension ModSpinner {
    private static let instances = NSMapTable<PartsManager, ModSpinner>.weakToStrongObjects()

    static func of(_ manager: PartsManager) -> ModSpinner? { instances.object(forKey: manager) }

    /// The app's: `PartsManager.shared`'s, once `registerShared` ran at launch. Never a test manager's: this one writes
    /// the typed words file in the person's own Application Support folder.
    static var shared: ModSpinner? { of(.shared) }

    static func registerShared() {
        guard of(.shared) == nil else { return }
        register(.shared)
    }

    /// Typed words files written one after another, off the main actor.
    private final class Chain {
        var last: Task<Void, Never>?
    }

    static func register(_ manager: PartsManager, stock: SpinnerStock = .default) {
        let chain = Chain()
        let inherited = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let seams = Seams(
            mods: { [weak manager] in manager?.loadedManifests ?? [] },
            allowed: { [weak manager] manifest, real in manager?.spinnerAllowed(manifest, realProject: real) ?? false },
            allowedAnywhere: { [weak manager] manifest in manager?.spinnerTyped(manifest) ?? false },
            carry: { [weak manager] manifest, real in
                // Never Home, the disk or a system folder (security review, L1): the card never lists those either.
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                // Only a mod asked about when added (code review, 3): a mod with a view is asked where it shows, and
                // one Coral asked about with no carry-over stays so.
                guard ModConsent.asksWhenAdded(manifest), let broker = manager?.broker,
                      ModFileRules.rootRefusal(real, home: RealPath.of(home) ?? home) == nil else { return false }
                guard case .success = broker.extend(manifest, to: real, programs: [:]) else { return false }
                manager?.forgetSpinnerGrants()
                return true
            },
            askWhenAdded: { [weak manager] manifest in manager?.consent?.added(manifest) },
            ask: { [weak manager] manifest, real, prompt, started in
                guard let manager, let asks = ModAsks.of(manager) else { return .failure(WordsAskFailure("Coral is closing")) }
                return await asks.askForWords(manifest, folder: real, prompt: prompt, started: started)
            },
            probe: { candidate, binary in
                let search = await InstalledAgents.loginPATH() ?? ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
                let path = [(binary.path as NSString).deletingLastPathComponent] + search
                return await Task.detached(priority: .utility) {
                    SpinnerProbe.run(candidate, on: binary, home: home, path: path, inherited: inherited, tempBase: NSTemporaryDirectory())
                }.value
            },
            typedBinaries: {
                let catalog = AgentCatalog.shared
                if !catalog.hasLoaded { await catalog.refreshNow() }
                let search = await InstalledAgents.loginPATH() ?? []
                let known = catalog.installed(.claudeCode)?.executable
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                let projects = PartBroker.shared.projectFolders()
                return await Task.detached(priority: .utility) {
                    ModSpinner.claudeBinaries(path: search, extra: [known?.path].compactMap { $0 }, home: home,
                                              projects: projects.compactMap(RealPath.of))
                }.value
            },
            writeTyped: { setting, binaries in
                let previous = chain.last
                chain.last = Task.detached(priority: .utility) {
                    await previous?.value
                    // Small files, checked, 0600, atomic; the hooks file itself never holds words.
                    try? AgentHooks.default.writeTypedWords(setting, binaries: binaries)
                }
            },
            logPower: { [weak manager] mod, outcome, summary, reason, bytes in
                manager?.broker?.noteSpinner(mod, outcome, summary: summary, reason: reason, bytes: bytes)
            },
            logMod: { [weak manager] mod, text in
                guard let manager else { return }
                PartFiles.log(text, for: mod, in: manager.folder)
            },
            stock: stock)
        let spinner = ModSpinner(seams)
        instances.setObject(spinner, forKey: manager)
        manager.whenSynced { [weak spinner] in
            spinner?.refreshTyped()
            spinner?.askWhereDue()
        }
        manager.whenRemoved { [weak spinner] in spinner?.removed($0) }
        spinner.observeGrantChanges { [weak manager] in manager?.forgetSpinnerGrants() }
        spinner.flushAtQuit()
    }
}

extension PartsManager {
    /// SW: whether this mod may change Claude's words in the project at `real` (its real folder): loaded (so on), not
    /// paused, the person didn't say Don't allow there, and its yes there holds for these powers (the grant is read
    /// once per mod, version, project and change of grants).
    func spinnerAllowed(_ manifest: PartManifest, realProject real: String) -> Bool {
        guard manifest.spinner != nil, manifest.powers.agents.contains("spinner"), self.manifest(of: manifest.id) == manifest,
              let broker, !broker.paused.contains(manifest.id) else { return false }
        if let consent, consent.gate(mod: manifest.id, realProject: real) == .off { return false }
        let key = [manifest.id, ModGrant.hash(of: manifest, programs: [:]), real, String(broker.grantsVersion)].joined(separator: "\u{0}")
        if let known = SpinnerGrants.shared.allowed[key] { return known }
        let valid = broker.validGrant(manifest, project: real) != nil
        SpinnerGrants.shared.allowed[key] = valid
        return valid
    }

    /// SW: whether a typed `claude` gets this mod's words: loaded, not paused, a yes that holds in some project, and no
    /// Don't allow in any (review round 1: stricter than a start's rule, since the file serves every project).
    func spinnerTyped(_ manifest: PartManifest) -> Bool {
        guard manifest.spinner != nil, manifest.powers.agents.contains("spinner"), self.manifest(of: manifest.id) == manifest,
              let broker, !broker.paused.contains(manifest.id) else { return false }
        if let consent, consent.gates.contains(where: { $0.key.mod == manifest.id && $0.value == .off }) { return false }
        // Read each time (not on any start's way): a Don't allow is stored with no new grants version. The file serves
        // every project, so a yes for Some, or one taken back anywhere, gives a typed `claude` none (security review, M1).
        guard !broker.asksInEachProject(manifest.id), broker.store.revokedProjects(mod: manifest.id).isEmpty else { return false }
        return !broker.store.isDeniedAnywhere(mod: manifest.id)
            && broker.store.grantedProjects(mod: manifest.id).contains { broker.validGrant(manifest, project: $0) != nil }
    }

    /// Forgets what `spinnerAllowed` and `spinnerTyped` read (a Don't allow is stored without a new grants version).
    func forgetSpinnerGrants() { SpinnerGrants.shared.allowed = [:] }
}

/// What the grants said, by mod, powers, project and grants version: so a start reads no database on the main actor
/// twice for the same answer.
@MainActor
final class SpinnerGrants {
    static let shared = SpinnerGrants()
    var allowed: [String: Bool] = [:] {
        didSet { if allowed.count > 512 { allowed = [:] } }
    }
}
