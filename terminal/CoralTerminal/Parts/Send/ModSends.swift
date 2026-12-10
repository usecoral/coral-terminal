import CoralKit
import CoralParts
import CryptoKit
import Foundation
import GRDB
import Observation

/// What the person answered about mods' sends (I3), kept across launches: a key asked once is never asked again, a
/// project where they said "Never for this repo" gets no more asks from that mod, and an agent a mod has written to
/// before needs no first-use confirm. The app's is `terminal.sqlite` (migration `mod_sends`); tests use memory.
protocol ModSendStore: AnyObject, Sendable {
    /// "yes" or "no" for this mod's key; nil when never answered.
    func answer(mod: String, key: String) -> String?
    func setAnswer(_ answer: String, mod: String, key: String)
    /// "Never for this repo": the project's real folder.
    func sendsOff(mod: String, project: String) -> Bool
    func setSendsOff(_ off: Bool, mod: String, project: String)
    /// A tab's agent the mod has sent to with the person's yes, so the first-use confirm is behind it.
    func knowsAgent(mod: String, agent: String) -> Bool
    func addAgent(mod: String, agent: String)
    /// Everything kept for the mod: only when the mod itself is gone.
    func forget(mod: String)
}

final class MemorySendStore: ModSendStore, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: String] = [:]
    private var off: Set<String> = []
    private var agents: Set<String> = []

    func answer(mod: String, key: String) -> String? { lock.withLock { answers[mod + "\u{0}" + key] } }
    func setAnswer(_ answer: String, mod: String, key: String) { lock.withLock { answers[mod + "\u{0}" + key] = answer } }
    func sendsOff(mod: String, project: String) -> Bool { lock.withLock { off.contains(mod + "\u{0}" + project) } }
    func setSendsOff(_ value: Bool, mod: String, project: String) {
        lock.withLock { if value { off.insert(mod + "\u{0}" + project) } else { off.remove(mod + "\u{0}" + project) } }
    }
    func knowsAgent(mod: String, agent: String) -> Bool { lock.withLock { agents.contains(mod + "\u{0}" + agent) } }
    func addAgent(mod: String, agent: String) { _ = lock.withLock { agents.insert(mod + "\u{0}" + agent) } }
    func forget(mod: String) {
        lock.withLock {
            answers = answers.filter { !$0.key.hasPrefix(mod + "\u{0}") }
            off = off.filter { !$0.hasPrefix(mod + "\u{0}") }
            agents = agents.filter { !$0.hasPrefix(mod + "\u{0}") }
        }
    }
}

extension TerminalDatabase: ModSendStore {
    /// What `mod_send_key` keeps of a key: its SHA-256, never the key (it names a check and a commit).
    static func sendKeyDigest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func answer(mod: String, key: String) -> String? {
        (try? writer.read { db in
            try String.fetchOne(db, sql: "SELECT answer FROM mod_send_key WHERE mod = ? AND key = ?", arguments: [mod, Self.sendKeyDigest(key)])
        }) ?? nil
    }

    func setAnswer(_ answer: String, mod: String, key: String) {
        try? writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO mod_send_key (mod, key, answer, time) VALUES (?, ?, ?, ?)",
                           arguments: [mod, Self.sendKeyDigest(key), answer, Date().timeIntervalSince1970])
            // Kept to the newest per mod: a mod offering on every commit for years stays small.
            try db.execute(sql: """
                DELETE FROM mod_send_key WHERE mod = ? AND rowid NOT IN
                (SELECT rowid FROM mod_send_key WHERE mod = ? ORDER BY time DESC LIMIT ?)
                """, arguments: [mod, mod, Self.sendKeysPerMod])
        }
    }

    static let sendKeysPerMod = 5_000

    func sendsOff(mod: String, project: String) -> Bool {
        ((try? writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM mod_send_off WHERE mod = ? AND project = ?", arguments: [mod, project])
        }) ?? nil) ?? false
    }

    func setSendsOff(_ off: Bool, mod: String, project: String) {
        try? writer.write { db in
            if off {
                try db.execute(sql: "INSERT OR IGNORE INTO mod_send_off (mod, project) VALUES (?, ?)", arguments: [mod, project])
            } else {
                try db.execute(sql: "DELETE FROM mod_send_off WHERE mod = ? AND project = ?", arguments: [mod, project])
            }
        }
    }

    func knowsAgent(mod: String, agent: String) -> Bool {
        ((try? writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM mod_send_agent WHERE mod = ? AND agent = ?", arguments: [mod, agent])
        }) ?? nil) ?? false
    }

    func addAgent(mod: String, agent: String) {
        try? writer.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO mod_send_agent (mod, agent) VALUES (?, ?)", arguments: [mod, agent])
        }
    }

    func forget(mod: String) {
        try? writer.write { db in
            for table in ["mod_send_key", "mod_send_off", "mod_send_agent"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE mod = ?", arguments: [mod])
            }
        }
    }

    /// I3: the tables of `ModSendStore`. Registered by `TerminalDatabase.migrator` as `mod_sends`.
    static func createModSends(_ db: Database) throws {
        try db.create(table: "mod_send_key") { t in
            t.column("mod", .text).notNull()
            t.column("key", .text).notNull()
            t.column("answer", .text).notNull()
            t.column("time", .double).notNull()
            t.primaryKey(["mod", "key"])
        }
        try db.create(table: "mod_send_off") { t in
            t.column("mod", .text).notNull()
            t.column("project", .text).notNull()
            t.primaryKey(["mod", "project"])
        }
        try db.create(table: "mod_send_agent") { t in
            t.column("mod", .text).notNull()
            t.column("agent", .text).notNull()
            t.primaryKey(["mod", "agent"])
        }
    }
}

/// Coral's own ask for a mod's offer (I3.2, D4.1): "CI failed. Tell Claude 1?" in the tab it is for. Nothing a mod
/// offers is sent until the person says yes here; the yes hands the send to the window's `AgentSendQueue`, which types
/// it at the agent's next stop. Rules, all here:
/// - an offer lands only on an agent tab of the project it was worked out for, where the mod has its yes and the
///   broker lets it send (`PartBroker.checkSend`); anything else is dropped with a line;
/// - one ask a tab; the same key is asked once, ever (`ModSendStore`): Not now, a yes, or Never for this repo keeps it
///   from coming back, across launches;
/// - an offer with no log names an Actions job: the mod's `$job` data entry fetches it first, and the ask comes once
///   the offer carries the log;
/// - at most `asksPerWindow` new asks a mod in `askWindow` seconds;
/// - a community mod's first send to an agent asks with the trust card's words (D4.1); Coral's own (bundled) mod has
///   that confirm folded into the ask.
/// Every offer, ask, answer and how the send ended is a `power_use` row with the text's length, never the text.
@MainActor
@Observable
final class ModSends {
    static let shared = ModSends(store: ModSends.appStore(), broker: .shared)

    struct Ask: Identifiable, Equatable {
        let id: UUID
        let mod: String
        /// The project's id and its folder: where the mod's yes is.
        let project: String
        let folder: String
        let tab: String
        /// Coral's frame around the mod's fields, exactly as it would be typed (`AgentSendText.make`).
        let send: AgentSend
        let ci: ModMarks.CIFailure
        /// The mod's own key, as its answer is kept (the send's key is masked).
        let offerKey: String
        /// The trust card's words, before the first send of a community mod to this agent.
        let trust: Bool
        /// The confirm folded into the ask, before the first send of Coral's own mod to this agent.
        let firstUse: Bool
        let at: Date
        /// Secret-looking runs Coral masked in the log before anything else saw it (`SecretScrub`).
        var secrets = 0
        /// A Debug sample (`-SampleGitHub`): drawn only; an answer puts it away and stores nothing.
        var sample = false
    }

    /// By tab: what is asked there now.
    private(set) var asks: [String: Ask] = [:]

    @ObservationIgnored let store: ModSendStore
    @ObservationIgnored let broker: PartBroker
    /// The windows' send queues: the one that holds a tab takes its send.
    @ObservationIgnored private var queues: [WeakQueue] = []
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var asksPerWindow = 4
    @ObservationIgnored var askWindow: TimeInterval = 600
    @ObservationIgnored private var asked: [String: [Date]] = [:]

    private struct WeakQueue {
        weak var queue: AgentSendQueue?
    }

    init(store: ModSendStore, broker: PartBroker) {
        self.store = store
        self.broker = broker
    }

    private static func appStore() -> ModSendStore {
        TerminalSettings.shared.database ?? MemorySendStore()
    }

    /// A window's queue: its sends go there, and how each ends is logged here.
    func attach(_ queue: AgentSendQueue) {
        queues = queues.filter { $0.queue != nil && $0.queue !== queue } + [WeakQueue(queue: queue)]
        queue.onOutcome = { [weak self] send, outcome in self?.ended(send, outcome) }
    }

    /// The window's queue that holds `tab` (K10+ hands its sends here too).
    func queue(holding tab: String) -> AgentSendQueue? {
        queues.lazy.compactMap(\.queue).first { $0.seams.status(tab) != nil && $0.seams.route(tab) != nil }
    }

    func ask(for tab: String) -> Ask? { asks[tab] }

    // MARK: Offers

    struct Result {
        /// The tabs whose log the mod's `$job` entry fetches before the ask, by tab id.
        var jobs: [String: String] = [:]
        var problems: [String] = []
    }

    /// What `sends(data)` gave for one project, worked out again: asks come, stay or go. `tabs` are that project's.
    /// `heads`: each tab's local HEAD and upstream tip as Coral read them (`TabHeads`): an offer is only for a commit
    /// the tab's branch is at, so a PR from a fork that shares the branch's name never asks. `logs`: what the mod's
    /// `$job` entry fetched for each tab, for the job it fetched (`ModDataFeed.jobLogs`): the only log that goes, never
    /// the offer's own `log`. An offer with no job has no log.
    func offers(_ byTab: [String: ModMarks.Offer?], mod: String, manifest: PartManifest, bundled: Bool, project: String,
                folder: String?, tabs: Set<String>, heads: [String: [String]], logs: [String: (job: String, text: String)]) -> Result {
        var result = Result()
        guard let folder, let real = RealPath.of(folder) else { return result }
        // Withdrawn (the check passed, the tab closed): its ask goes, unanswered. Never asked: nothing kept.
        for (tab, ask) in asks where ask.mod == mod && ask.project == project && !ask.sample
            && ((byTab[tab] ?? nil) == nil || !tabs.contains(tab)) {
            asks[tab] = nil
        }
        if store.sendsOff(mod: mod, project: real) {
            for (tab, ask) in asks where ask.mod == mod && ask.project == project { asks[tab] = nil }
            return result
        }
        for (tab, offer) in byTab.sorted(by: { $0.key < $1.key }) {
            guard let offer else { continue }
            guard tabs.contains(tab) else {
                result.problems.append("sends: a tab not in this project was dropped")
                continue
            }
            guard let queue = queue(holding: tab) else { continue }
            let ci = offer.ciFailure
            // Not this tab's commit: someone else's PR with the same branch name, or one the branch moved past.
            guard TabHeads.matches(ci.commit, in: heads[tab] ?? []) else {
                note(mod, key: offer.key, "the offer's commit is not this tab's HEAD or upstream")
                continue
            }
            if store.answer(mod: mod, key: offer.key) != nil { continue }
            // Its job's log is fetched, and kept, while the offer stands.
            if let job = ci.job { result.jobs[tab] = job }
            if let held = asks[tab] {
                // One ask a tab: the same one stays; another mod's waits its turn; the mod's own new key replaces it.
                if held.mod != mod || held.offerKey == offer.key { continue }
            }
            let rawLog: String
            if let job = ci.job {
                guard let fetched = logs[tab], fetched.job == job else { continue }
                rawLog = fetched.text
            } else {
                rawLog = ""
            }
            let summary = "ask in a \(queue.seams.route(tab) == .type ? "typed" : "pasted") agent tab"
            guard case .success = broker.checkSend(manifest, project: real, summary: summary) else { continue }
            let at = now()
            var recent = (asked[mod] ?? []).filter { at.timeIntervalSince($0) < askWindow }
            guard recent.count < asksPerWindow else {
                note(mod, key: offer.key, "more than \(asksPerWindow) asks in \(Int(askWindow / 60)) minutes", summary: summary)
                continue
            }
            let sender = bundled && mod == ModSender.github.id
                ? ModSender.github : ModSender(id: mod, name: manifest.name, author: manifest.author?.name)
            // Coral's excerpt of the log and its failing step, then every field masked before it is framed: a token a
            // test printed, or one in a check's name, never reaches the ask, the agent or its maker.
            let excerpt = CILog.excerpt(rawLog)
            let (log, inLog) = Self.masked(ModMarks.log(excerpt.log))
            let (check, inCheck) = Self.masked(ci.check)
            let (step, inStep) = (excerpt.step ?? ci.step).map(Self.masked) ?? (nil, 0)
            let (key, inKey) = Self.masked(offer.key)
            let body = AgentSendBody.ciFailure(.init(pr: ci.pr, check: check, step: step, commit: ci.commit, job: ci.job, log: log))
            let send: AgentSend
            switch AgentSendText.make(sender: sender, tab: tab, body: body, key: key, label: "CI failure on PR #\(ci.pr)") {
            case .success(let made): send = made
            case .failure(let refusal):
                result.problems.append("sends: the offer for a tab was refused (\(refusal))")
                note(mod, key: offer.key, "\(refusal)", summary: summary)
                continue
            }
            recent.append(at)
            asked[mod] = recent
            let known = store.knowsAgent(mod: mod, agent: tab)
            var shown = ci
            shown.check = check
            shown.step = step
            let ask = Ask(id: UUID(), mod: mod, project: project, folder: real, tab: tab, send: send, ci: shown, offerKey: offer.key,
                          trust: !bundled && !known, firstUse: bundled && !known, at: at, secrets: inLog + inCheck + inStep + inKey)
            asks[tab] = ask
            broker.noteSend(mod, .offered, summary: "offer for an agent tab", bytes: send.bytes)
            broker.noteSend(mod, .asked, summary: summary, bytes: send.bytes)
        }
        return result
    }

    /// Keys whose holding back was logged in this run, by mod: a refusal that repeats on every poll is one line.
    @ObservationIgnored private var noted: Set<String> = []

    private func note(_ mod: String, key: String, _ reason: String, summary: String = "offer for an agent tab") {
        guard noted.insert(mod + "\u{0}" + key + "\u{0}" + reason).inserted else { return }
        if noted.count > 4_096 { noted = [mod + "\u{0}" + key + "\u{0}" + reason] }
        broker.noteSend(mod, .refused, summary: summary, reason: reason)
    }

    /// The text with every secret-looking run masked, and how many were.
    static func masked(_ text: String) -> (String, Int) {
        let out = SecretScrub.scrub(text)
        let count = { (text: String) in text.components(separatedBy: SecretScrub.mask).count - 1 }
        return (out, max(0, count(out) - count(text)))
    }

    // MARK: Answers

    /// The person's yes: the send goes to the agent at its next stop. Its key is never asked again.
    func tell(_ id: UUID) {
        guard let (tab, ask) = asks.first(where: { $0.value.id == id }) else { return }
        asks[tab] = nil
        guard !ask.sample else { return }
        store.setAnswer("yes", mod: ask.mod, key: ask.offerKey)
        // Asked again: the yes may have been taken back while the ask was up.
        guard let manifest = manifests(ask.mod),
              case .success = broker.checkSend(manifest, project: ask.folder, summary: "yes on the ask") else { return }
        store.addAgent(mod: ask.mod, agent: tab)
        broker.noteSend(ask.mod, .ran, summary: "yes on the ask", bytes: ask.send.bytes)
        guard let queue = queue(holding: tab) else {
            broker.noteSend(ask.mod, .failed, summary: "yes on the ask", reason: "the tab is gone")
            return
        }
        switch queue.add(ask.send) {
        case .held: break
        case .alreadyHeld, .answered: broker.noteSend(ask.mod, .refused, summary: "yes on the ask", reason: "already sent or put away")
        case .noTab: broker.noteSend(ask.mod, .failed, summary: "yes on the ask", reason: "the tab takes no text")
        }
    }

    /// The manifest of the version of a mod that runs now (the manager's); nil sends nothing.
    @ObservationIgnored var manifests: @MainActor (String) -> PartManifest? = { _ in nil }

    /// Not now (and the trust card's Don't allow): never asked again for this key.
    func notNow(_ id: UUID) {
        guard let (tab, ask) = asks.first(where: { $0.value.id == id }) else { return }
        asks[tab] = nil
        guard !ask.sample else { return }
        store.setAnswer("no", mod: ask.mod, key: ask.offerKey)
        broker.noteSend(ask.mod, .declined, summary: "Not now", bytes: ask.send.bytes)
    }

    /// Never for this repo: no more asks from this mod in this project (Settings › Mods turns it back on).
    func never(_ id: UUID) {
        guard let (tab, ask) = asks.first(where: { $0.value.id == id }) else { return }
        guard !ask.sample else {
            asks[tab] = nil
            return
        }
        store.setAnswer("no", mod: ask.mod, key: ask.offerKey)
        store.setSendsOff(true, mod: ask.mod, project: ask.folder)
        for (tab, other) in asks where other.mod == ask.mod && other.project == ask.project { asks[tab] = nil }
        broker.noteSend(ask.mod, .declined, summary: "Never for this repo", bytes: ask.send.bytes)
    }

    /// How a send the person said yes to ended (the window's queue).
    private func ended(_ send: AgentSend, _ outcome: AgentSendQueue.Outcome) {
        let (logged, reason): (PowerUse.Outcome, String?) = switch outcome {
        case .sent: (.sent, nil)
        case .pasted: (.sent, "pasted for the person to send")
        case .unconfirmed: (.failed, "written, never answered")
        case .failed: (.failed, "the agent didn't take it")
        case .cancelled: (.declined, "cancelled on the strip")
        case .replaced: (.declined, "replaced by a newer send")
        case .tabClosed: (.failed, "the tab closed")
        case .agentGone: (.failed, "the agent quit")
        case .agentChanged: (.failed, "another agent or conversation in the tab")
        case .expired: (.failed, "the agent was busy for 10 minutes")
        }
        broker.noteSend(send.sender.id, logged, summary: "send to an agent", reason: reason, bytes: send.bytes)
    }

    // MARK: What holds

    /// The mod is off, its yes went, or it was paused: what it holds for the agents (in `tabs`, or everywhere for nil)
    /// goes from every window's queue, put away as cancelled and never sent.
    func cancelHeld(mod: String, tabs: Set<String>?) {
        for queue in queues.compactMap(\.queue) { queue.cancelAll(mod: mod, tabs: tabs) }
    }

    /// Asks whose mod no longer runs in their project go.
    func keepOnly(_ runs: (_ mod: String, _ project: String) -> Bool) {
        for (tab, ask) in asks where !ask.sample && !runs(ask.mod, ask.project) { asks[tab] = nil }
    }

    /// The mod is off or gone: its asks go. What was answered is kept for Coral's own mods (turned off, not gone) and
    /// forgotten for anyone else's, so another mod given the same folder name later starts fresh.
    /// Put away: its asks go.
    func unloaded(_ mod: String) {
        for (tab, ask) in asks where ask.mod == mod { asks[tab] = nil }
    }

    /// Removed for good: what the person said about its sends goes too.
    func removed(_ mod: String) {
        unloaded(mod)
        if !PartFiles.coralsIDs.contains(mod) { store.forget(mod: mod) }
    }

    #if DEBUG
    /// `-SampleGitHub failing`: an ask drawn from sample data (renders only). Its answers put it away and store nothing.
    func showSample(_ ask: Ask) { asks[ask.tab] = ask }
    #endif
}
