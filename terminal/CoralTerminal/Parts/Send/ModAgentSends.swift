import CoralKit
import CoralParts
import Foundation

/// `run("agent.send", { tab, text })` read strictly (docs/39 section 16): an agent tab's id and the mod's own text.
/// Coral presses Return itself, at the agent's next stop, after the person's Send: a key that would press or type for
/// the person is refused with words, never dropped.
struct ModSendRequest: Equatable {
    var tab: String
    /// Cleaned (`AgentSendText.clean`, then composed as NFC): no controls but line breaks and tabs, nothing hidden.
    var text: String
    /// Characters cleaning took out.
    var removed: Int

    static let keys = ["tab", "text"]

    static func read(_ args: [String: JSONValue]) -> Result<ModSendRequest, ModData.Failure> {
        func fail(_ why: String) -> Result<ModSendRequest, ModData.Failure> { .failure(ModData.Failure(why)) }
        for key in args.keys.sorted() where !keys.contains(key) {
            switch key {
            case "enter", "submit", "keys", "newline", "paste", "return":
                return fail("Coral presses Return itself at the agent's next stop, after the person's Send; \(PartFinding.plain(key, limit: 32)) isn't taken")
            case "terminal", "pane", "agent", "session":
                return fail("agent.send names the agent by its tab: { tab, text }")
            default:
                return fail("agent.send takes tab and text, not \(PartFinding.plain(key, limit: 32))")
            }
        }
        guard case .string(let tab)? = args["tab"], !tab.isEmpty, tab.utf8.count <= 128 else {
            return fail("tab is an agent tab's id from data.workspace.tabs")
        }
        guard case .string(let raw)? = args["text"] else { return fail("text is the words to send") }
        guard !raw.unicodeScalars.contains("\u{0}") else { return fail("text holds a NUL") }
        let (cleaned, removed) = AgentSendText.clean(raw)
        let text = cleaned.precomposedStringWithCanonicalMapping
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fail("text is empty once cleaned") }
        guard text.utf8.count <= ModAgentSends.textBytes else { return fail("text is at most \(ModAgentSends.textBytes / 1024) KB") }
        return .success(ModSendRequest(tab: tab, text: text, removed: removed))
    }

    /// What the power log says: the text's length, never the text.
    var summary: String { "text \(text.utf8.count) bytes" }
}

/// K10+ · a mod's own text into an agent (docs/39 section 16). The user's rule (2026-11-15): **Coral's own ask, every
/// time.** Nothing a mod writes reaches an agent until the person presses Send on Coral's card, which names the mod and
/// the agent and shows the whole text. Then it goes in Coral's untrusted frame (`AgentSendText.make`), through the
/// window's `AgentSendQueue`, typed at the agent's next stop, never mid-turn, never as the person's own words.
///
/// Checked in this order; each refusal answers `onResult`, is logged (`power_use` `agents.send`, lengths only) and goes
/// to the mod's `.log`:
///
/// 1. A press, a menu item, a mod command or a field's Return (`ModActivationRules.sending`); never a tick, a data
///    change, an `onResult` or a pointer.
/// 2. The copy's window, on screen, with no agent's question up there.
/// 3. The shape (`ModSendRequest`): a tab and text, 32 KB at most, no keys that press.
/// 4. The broker (`checkSend`): `agents: ["send"]`, the yes for these powers in the copy's project, not paused; never a
///    project a view added, never Home.
/// 5. The tab: one of that project's in the copy's window, an agent Coral types into (Claude Code, Codex), never a
///    Terminal; nothing of this mod's still waiting for it.
/// 6. One card a window (`ModActionAsks`), none for 30 s after the person's Cancel; 4 asks a minute, 20 an hour.
///
/// Refusals of 3 to 6 that are the mod's doing count toward the pause; the person's timing (1, 2, a tab just closed, a
/// card up, the quiet) and Coral's limits (an agent it can't type into, a busy queue) never do. On Send, the mod (the
/// same version, on, not paused), rule 2, the broker, the project a view added and rule 5 are checked again, and the
/// tab's agent and conversation must be the ones the card was raised for; a refusal then is also a toast.
@MainActor
enum ModAgentSends {
    nonisolated static let textBytes = 32 * 1024
    static let perMinute = 4
    static let perHour = 20

    static var windows: @MainActor () -> [any ModActionWindow] = { ModWindowActions.windows() }
    static var broker: @MainActor () -> PartBroker = { .shared }
    static var sends: @MainActor () -> ModSends = { .shared }
    static var asks: @MainActor () -> ModActionAsks = { .shared }
    static var stillMay: @MainActor (ModEffectContext) -> String? = { ModWindowActions.liveStillMay($0) }
    /// The project the copy shows now (`PartsManager.project(ofCopy:)`).
    static var copyProject: @MainActor (ModEffectContext) -> String? = { PartsManager.shared.project(ofCopy: $0.copy) }
    /// How long a send the person approved may wait for the agent's stop before it goes, untyped.
    static var heldLimit: Duration = .seconds(600)
    static var now: () -> Date = { Date() }
    static var log: @MainActor (_ mod: String, _ line: String) -> Void = { _, _ in }

    private static var stamps: [String: [Date]] = [:]

    static func register(_ manager: PartsManager) {
        let folder = manager.folder
        log = { mod, line in PartFiles.log(line + "\n", for: mod, in: folder) }
    }

    /// Tests start clean.
    static func reset() {
        stamps = [:]
    }

    /// What a send's tab must still be on Send: the same agent tab of the same project, its agent run and conversation.
    private struct Target {
        let tab: String
        let project: String
        let kind: AgentKind
        let identity: AgentSendQueue.AgentIdentity
    }

    /// One `agent.send`, from `run(…)` or a press's `action`. The ask goes up now; the person's answer comes later, to
    /// `onResult` and the logs.
    static func run(_ args: [String: JSONValue], context: ModEffectContext, onResult: String?) -> ModEffectOutcome {
        let mod = context.mod
        let answer: @MainActor (JSONValue) -> Void = { payload in if let onResult { _ = context.answer(onResult, payload) } }
        func refused(_ why: String, counts: Bool, summary: String = "ask", logged: Bool = false) -> ModEffectOutcome {
            if !logged { broker().refuseSend(mod, summary: summary, reason: why, counts: counts) }
            log(mod, "agent.send was not done: \(PartFinding.plain(why, limit: 300))")
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
            return .refused(why)
        }
        // 1. The person's press, menu item, command or a field's Return.
        guard let grant = context.activation, ModActivationRules.sending.contains(grant.kind), !context.stale else {
            return refused("only a press, a menu item, a mod command or a field's Return sends to an agent", counts: false)
        }
        // 2. The copy's window, shown, no agent's question up there.
        if let why = windowProblem(context) { return refused(why, counts: false) }
        guard let key = context.window, let window = windows().first(where: { $0.modWindowID == key }) else {
            return refused("the view is in no window now", counts: false)
        }
        // 3. The shape.
        let request: ModSendRequest
        switch ModSendRequest.read(args) {
        case .success(let read): request = read
        case .failure(let failure): return refused(failure.reason, counts: true)
        }
        let summary = request.summary
        // 4. The project and the broker.
        let model = window.actions.workspace
        guard let projectID = context.project, let project = model.projects.first(where: { $0.id == projectID }) else {
            return refused("the view shows no project", counts: false, summary: summary)
        }
        if model.isHome(projectID) { return refused("a mod sends nothing to Home's tabs", counts: true, summary: summary) }
        guard let folder = project.folder, let real = RealPath.of(folder) else {
            return refused("a sample project takes no sends", counts: false, summary: summary)
        }
        if broker().isAddedByView(real) {
            return refused("a project a view added gets no sends from mods", counts: true, summary: summary)
        }
        if case .failure(let refusal) = broker().checkSend(context.manifest, project: folder, summary: summary) {
            return refused(refusal.reason, counts: refusal.counts, summary: summary, logged: true)
        }
        // 5. The tab.
        let tab: TabItem
        switch tabProblem(request.tab, project: projectID, model: model) {
        case .failure(let problem): return refused(problem.why, counts: problem.counts, summary: summary)
        case .success(let found): tab = found
        }
        guard let queue = sends().queue(holding: tab.id) else {
            return refused("\(agentName(tab)) takes no text now", counts: false, summary: summary)
        }
        if queue.held[tab.id]?.contains(where: { $0.send.sender.id == mod && $0.phase == .held }) == true {
            return refused("this mod's last message still waits for \(agentName(tab))", counts: false, summary: summary)
        }
        // 6. One card at a time, the quiet after a Cancel, the rate.
        if let why = asks().refusal(mod: mod, window: key) { return refused(why, counts: false, summary: summary) }
        let time = now()
        let recent = (stamps[mod] ?? []).filter { time.timeIntervalSince($0) < 3600 }
        stamps[mod] = recent
        if recent.filter({ time.timeIntervalSince($0) < 60 }).count >= perMinute {
            return refused("more than \(perMinute) sends a minute", counts: true, summary: summary)
        }
        if recent.count >= perHour { return refused("more than \(perHour) sends an hour", counts: true, summary: summary) }
        // The send, made now so the card shows exactly what is typed: Coral's frame, the mod's words masked and cleaned.
        let sender = ModSender(id: mod, name: context.manifest.name, author: context.manifest.author?.name)
        let (masked, secrets) = ModSends.masked(request.text)
        // What is typed, line for line: blank runs folded and the ends trimmed before the card counts or shows a line.
        let body = prepared(masked)
        let send: AgentSend
        switch AgentSendText.make(sender: sender, tab: tab.id, body: .text(body), key: "text:" + UUID().uuidString, label: "a mod's message") {
        case .success(let made): send = made
        case .failure(let refusal): return refused("the text can't be sent (\(refusal))", counts: true, summary: summary)
        }
        let target = Target(tab: tab.id, project: projectID, kind: tab.kind, identity: queue.seams.identity(tab.id))
        let agent = agentName(tab)
        let name = shownName(sender.name)
        let facts = factsLine(text: body, secrets: secrets, removed: request.removed,
                              place: ModAgentStarts.placeWords(model, projectID: projectID, tab: nil))
        let ask = ModActionAsks.Ask(mod: mod, modName: name, wants: "wants to send \(agent) a message",
                                    line: "From mod “\(name)” · " + facts, verb: "Send", window: key,
                                    message: .init(agent: agent, text: send.text, facts: facts))
        let raised = asks().ask(ask, confirm: {
            confirmed(send, target: target, context: context, folder: folder, answer: answer)
        }, cancel: {
            // The person's Cancel or Esc, or the card taken down for them (its window closed, the mod went).
            let byPerson = asks().endedByPerson
            let why = byPerson ? "not sent: the person said Cancel" : "not sent: the ask was closed"
            broker().noteSend(mod, .declined, summary: byPerson ? "Cancel on the ask" : "the ask was closed", bytes: send.bytes)
            log(mod, "agent.send: \(why)")
            answer(.object(["ok": .bool(false), "error": .string(why)]))
        })
        guard raised else { return refused("another card is up in this window", counts: false, summary: summary) }
        stamps[mod, default: []].append(time)
        broker().noteSend(mod, .asked, summary: "ask in an agent tab · \(summary)", bytes: send.bytes)
        log(mod, "agent.send: Coral's ask shows it; nothing goes before the person's Send")
        return .done
    }

    /// "From mod “Kanban” · 12 lines", then what Coral changed and where, when it did: the words aren't the person's.
    static func sourceLine(_ name: String, text: String, secrets: Int, removed: Int, place: String?) -> String {
        "From mod “\(shownName(name))” · " + factsLine(text: text, secrets: secrets, removed: removed, place: place)
    }

    /// "12 lines · 1 secret hidden · in web-app": the lines of `text` as typed, then what Coral changed and where.
    static func factsLine(text: String, secrets: Int, removed: Int, place: String?) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        var words = [lines == 1 ? "1 line" : "\(lines) lines"]
        if secrets > 0 { words.append(secrets == 1 ? "1 secret hidden" : "\(secrets) secrets hidden") }
        if removed > 0 { words.append(removed == 1 ? "1 character taken out" : "\(removed) characters taken out") }
        if let place { words.append(place) }
        return words.joined(separator: " · ")
    }

    /// A mod's name as the card shows it inside Coral's quotes: no quote marks of its own (`ModConsentText.name`), so it
    /// can't close Coral's quote and go on in Coral's voice.
    static func shownName(_ name: String) -> String {
        let bare = ModConsentText.name(name).trimmingCharacters(in: .whitespaces)
        return bare.isEmpty ? AgentSendText.unnamed : bare
    }

    /// The mod's cleaned text as it is typed: lines of only spaces made empty, three or more empty lines in a row
    /// folded to one, empty lines at either end dropped. The card counts and shows exactly this.
    static func prepared(_ text: String) -> String {
        var out: [Substring] = []
        var blanks = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) {
                blanks += 1
                continue
            }
            if !out.isEmpty, blanks > 0 { out += Array(repeating: "", count: blanks >= 3 ? 1 : blanks) }
            blanks = 0
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private static func agentName(_ tab: TabItem) -> String { AgentSendText.name(tab.agentName, limit: 40) }

    /// Why the copy's window can't take an ask now: gone, hidden, or an agent's question up there (rule 2).
    private static func windowProblem(_ context: ModEffectContext) -> String? {
        guard let key = context.window, let window = windows().first(where: { $0.modWindowID == key }) else {
            return "the view is in no window now"
        }
        guard window.isShownForMods else { return "the window isn't on screen, or Coral is hidden" }
        if window.askIsUp { return "answer the agent's question first" }
        return nil
    }

    /// Rule 5: a tab of the project, an agent Coral types into. The reason and whether it counts toward the pause.
    private static func tabProblem(_ id: String, project: String, model: any WorkspaceReading)
        -> Result<TabItem, ModTabProblem> {
        guard let tab = model.tabs.first(where: { $0.id == id }), tab.projectID == project else {
            // Not counted: the person may have closed it just before the press.
            return .failure(.init(why: "there is no tab \(PartFinding.plain(id, limit: 40)) in this project", counts: false))
        }
        guard tab.isAgent, tab.kind != .shell else {
            return .failure(.init(why: "a Terminal tab takes no text from a mod: its shell would run it", counts: true))
        }
        guard PartAsks.route(for: tab.kind) == .type else {
            return .failure(.init(why: "Coral can't type into \(tab.kind.displayName) yet; it types into Claude Code and Codex", counts: false))
        }
        return .success(tab)
    }

    /// The person's Send: every check again (the mod may have changed, gone or been paused; the window may be hidden or
    /// hold an agent's question; the tab may have closed or hold another agent), then the window's queue holds it for
    /// the agent's next stop.
    private static func confirmed(_ send: AgentSend, target: Target, context: ModEffectContext, folder: String,
                                  answer: @MainActor (JSONValue) -> Void) {
        let mod = context.mod
        let summary = "Send on the ask"
        func refused(_ why: String, logged: Bool = false) {
            if !logged { broker().refuseSend(mod, summary: summary, reason: why, counts: false) }
            log(mod, "agent.send was not done: \(PartFinding.plain(why, limit: 300))")
            answer(.object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))]))
            // The person pressed Send: they hear that it didn't go, in Coral's words.
            if let key = context.window, let window = windows().first(where: { $0.modWindowID == key }) {
                window.showModToast(Toast(text: "Not sent: \(PartFinding.plain(why, limit: 120))."), action: nil)
            }
        }
        if let why = stillMay(context) { return refused(why) }
        if let why = windowProblem(context) { return refused(why) }
        // The copy still shows the project the card was raised for: its answer has somewhere to go.
        guard copyProject(context) == target.project else { return refused("the view shows another project now") }
        guard let real = RealPath.of(folder), !broker().isAddedByView(real) else {
            return refused("a project a view added gets no sends from mods")
        }
        if case .failure(let refusal) = broker().checkSend(context.manifest, project: folder, summary: summary) {
            return refused(refusal.reason, logged: true)
        }
        guard let key = context.window, let window = windows().first(where: { $0.modWindowID == key }),
              case .success(let tab) = tabProblem(target.tab, project: target.project, model: window.actions.workspace),
              tab.kind == target.kind else { return refused("the tab closed or changed while the ask was up") }
        guard let queue = sends().queue(holding: tab.id) else { return refused("\(agentName(tab)) takes no text now") }
        // The same agent run, and a conversation it has started: the one on the card, or the first one since.
        let now = queue.seams.identity(tab.id)
        guard now.launch == target.identity.launch,
              target.identity.session == nil || now.session == target.identity.session else {
            return refused("another agent or conversation is in the tab now")
        }
        guard now.session != nil else { return refused("the agent hasn't started a conversation yet") }
        // Held to one again: the queue would put a waiting send of this mod (an I3 offer the person said yes to) away.
        if queue.held[tab.id]?.contains(where: { $0.send.sender.id == mod && $0.phase == .held }) == true {
            return refused("this mod's last message still waits for \(agentName(tab))")
        }
        switch queue.add(send, seen: true) {
        case .held:
            broker().noteSend(mod, .ran, summary: summary, bytes: send.bytes)
            log(mod, "agent.send: the person said Send; Coral types it at \(agentName(tab))'s next stop")
            answer(.object(["ok": .bool(true), "tab": .string(tab.id)]))
            expire(send, tab: tab.id, agent: agentName(tab), window: key, queue: queue)
        case .alreadyHeld, .answered: refused("already sent or put away")
        case .noTab: refused("\(agentName(tab)) takes no text now")
        }
    }
}

extension ModAgentSends {
    /// A send the person approved that the agent never stopped for within `heldLimit` goes, untyped: its queue logs
    /// `failed` ("the agent was busy for 10 minutes"), the person gets a toast, the mod's `.log` a line. The mod's
    /// `onResult` already said `ok: true` and is not called again (its copy may be gone by then).
    fileprivate static func expire(_ send: AgentSend, tab: String, agent: String, window key: AnyHashable, queue: AgentSendQueue) {
        let limit = heldLimit
        Task { @MainActor [weak queue] in
            try? await Task.sleep(for: limit)
            guard let queue, queue.expire(nonce: send.nonce, tab: tab) else { return }
            log(send.sender.id, "agent.send: not typed; \(agent) was busy for 10 minutes")
            windows().first { $0.modWindowID == key }?.showModToast(Toast(text: "Not sent: \(agent) was busy for 10 minutes."), action: nil)
        }
    }
}

/// Why a tab can't take a mod's send, and whether that counts toward the mod's pause.
struct ModTabProblem: Error {
    let why: String
    let counts: Bool
}
