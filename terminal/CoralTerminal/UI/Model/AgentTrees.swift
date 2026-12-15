import CoralKit
import Foundation
import TerminalKit

// Agents start agents (docs/41 §2.3, §2.5): who started whom, how deep, what a lead may act on, the limits, and the
// words the face answers with. Pure, so every rule is tested without a window.

enum AgentTrees {
    /// A child may start agents; a grandchild may not.
    static let maxDepth = 2
    /// Started tabs working or needing you at once, per lead tree.
    static let workingLimit = 4
    /// Starts per project in a rolling hour.
    static let startsPerHour = 20
    static let hour: TimeInterval = 3600
    /// Messages per target in a rolling minute.
    static let sendsPerMinute = 6
    /// A task or a message.
    static let textBytes = 32 * 1024
    /// `read`'s default and its cap (the host's line cap is 64 KB, the frame takes the rest).
    static let replyBytes = 32 * 1024
    static let replyCap = 60 * 1024
    static let titleLimit = 80
    static let groupNameLimit = 40
    /// How far up a `startedBy` chain is followed: past `maxDepth`, with room for a chain restored from an older run.
    private static let chainLimit = 8

    // MARK: The tree

    /// The open tabs above `id`, nearest first: its starter, that one's starter, … `broken` when the chain reaches a
    /// starter that is closed, or loops, or runs past `chainLimit`: how deep `id` is is then unknown.
    static func lineage(of id: String, in tabs: [TabItem]) -> (chain: [String], broken: Bool) {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [String] = []
        var next = byID[id]?.startedBy
        while let starter = next {
            guard byID[starter] != nil, starter != id, !out.contains(starter), out.count < chainLimit else {
                return (out, true)
            }
            out.append(starter)
            next = byID[starter]?.startedBy
        }
        return (out, false)
    }

    /// The open tabs above `id` through an unbroken chain, nearest first (`lineage`).
    static func chain(of id: String, in tabs: [TabItem]) -> [String] { lineage(of: id, in: tabs).chain }

    /// 0 for a lead the person started, 1 for its child, 2 for a grandchild. A broken chain (a starter closed) is
    /// unknown, so it counts as `maxDepth`: closing a tab never lets the tabs below it start more.
    static func depth(of id: String, in tabs: [TabItem]) -> Int {
        let found = lineage(of: id, in: tabs)
        return found.broken ? max(maxDepth, found.chain.count) : found.chain.count
    }

    /// The top of `id`'s tree that is still open, through an unbroken chain (itself when no starter of it is open).
    static func root(of id: String, in tabs: [TabItem]) -> String { chain(of: id, in: tabs).last ?? id }

    /// Every tab `lead` started, and the ones those started, in `tabs`' order (sidebar order in, sidebar order out).
    /// Only through open tabs: a tab whose chain breaks before `lead` is not in its tree.
    static func tree(of lead: String, in tabs: [TabItem]) -> [TabItem] { Lineage(tabs).tree(of: lead) }

    /// Who started whom among a window's tabs, built once (per render, per act) so each row's question is a walk down
    /// its own tree, not a pass over every tab. The one lineage rule for the sidebar, the stop sheet and the acts.
    struct Lineage {
        private let children: [String: [TabItem]]

        init(_ tabs: [TabItem]) {
            var children: [String: [TabItem]] = [:]
            for tab in tabs { if let lead = tab.startedBy { children[lead, default: []].append(tab) } }
            self.children = children
        }

        /// The tabs `lead` started and the ones those started, depth first, each level in the order of `tabs`. Only
        /// through open tabs: a tab whose starter is closed is in no one's tree. A loop stops at the first tab seen
        /// again.
        func tree(of lead: String) -> [TabItem] {
            var out: [TabItem] = []
            var seen: Set<String> = [lead]
            var stack = Array((children[lead] ?? []).reversed())
            while let tab = stack.popLast() {
                guard seen.insert(tab.id).inserted else { continue }
                out.append(tab)
                stack.append(contentsOf: (children[tab.id] ?? []).reversed())
            }
            return out
        }
    }

    /// Whether `target` is in `caller`'s tree: a tab it started, or one its children started. Never itself.
    static func isInTree(_ target: String, of caller: String, in tabs: [TabItem]) -> Bool {
        target != caller && chain(of: target, in: tabs).contains(caller)
    }

    /// The tabs that count toward `workingLimit`: working or needing you.
    /// `booting`: a tab started moments ago that shows at rest while its agent loads (`AgentActs`): busy too.
    static func working(in tabs: [TabItem], booting: (TabItem) -> Bool = { _ in false }) -> [TabItem] {
        tabs.filter { $0.status == .working || $0.status == .needsYou || booting($0) }
    }

    /// How long a started tab counts as busy while it shows at rest before its first turn ended.
    static let bootGrace: TimeInterval = 60

    /// Whether a tab started at `started` is still loading its agent: within `bootGrace`, and no turn of it ended yet
    /// (a turn's end shows as done).
    static func isBooting(_ tab: TabItem, started: Date?, now: Date) -> Bool {
        guard let started, tab.status != .done else { return false }
        return now.timeIntervalSince(started) < bootGrace
    }

    /// Whether an answer to a start's card, or the start itself, comes too late: the face stopped waiting then.
    static func pastDeadline(arrived: Date, now: Date, deadline: TimeInterval) -> Bool {
        now.timeIntervalSince(arrived) >= deadline
    }

    // MARK: What a start may do

    enum Refusal: Error, Equatable {
        case usage(String)
        case limit(String)
        case no(String)

        var code: FaceExit {
            switch self {
            case .usage: .usage
            case .limit: .limit
            case .no: .no
            }
        }

        var words: String {
            switch self {
            case .usage(let w), .limit(let w), .no(let w): w
            }
        }
    }

    static let tooDeep = "Too deep: an agent started by an agent started by an agent can't start more"
    static func tooManyWorking(_ n: Int = workingLimit) -> String { "\(n) started agents are already working; wait for one" }
    static func tooManyStarts(_ project: String) -> String { "\(startsPerHour) starts this hour in \(project); try later" }

    /// Depth and the working limit for a start by `caller`, among the window's `tabs`. `inFlight`: starts in the same
    /// root tree admitted and not yet ended (`AgentActLimits.inFlight(root:)`): each will be working.
    static func checkStart(caller: String, tabs: [TabItem], inFlight: Int = 0,
                           booting: (TabItem) -> Bool = { _ in false }) -> Refusal? {
        if depth(of: caller, in: tabs) >= maxDepth { return .limit(tooDeep) }
        let top = root(of: caller, in: tabs)
        if working(in: tree(of: top, in: tabs), booting: booting).count + inFlight >= workingLimit { return .limit(tooManyWorking()) }
        return nil
    }

    /// The working limit for a message to `target`: one at rest starts working when it reads it, so it must fit as a
    /// start would. One already working or needing you adds nothing.
    static func checkSend(to target: TabItem, caller: String, tabs: [TabItem], inFlight: Int = 0,
                          booting: (TabItem) -> Bool = { _ in false }) -> Refusal? {
        if target.status == .working || target.status == .needsYou || booting(target) { return nil }
        let top = root(of: caller, in: tabs)
        if working(in: tree(of: top, in: tabs), booting: booting).count + inFlight >= workingLimit { return .limit(tooManyWorking()) }
        return nil
    }

    // MARK: Which reply `read --last` follows

    enum ReadAnchor: Equatable {
        /// The reply after the prompt framed with this nonce.
        case after(String)
        /// The newest reply: no message of the lead's went in.
        case latest
        /// The lead's newest message is still waiting to be typed.
        case notTyped
        /// The lead's newest message was held when Coral closed, and never went in: the read follows the newest one
        /// that did (or the newest reply, nil), and says first that this one wasn't sent.
        case notSent(after: String?)
    }

    static let notTypedYet = "Your message to that tab hasn't been typed yet"
    static let notSent = "Your last message to that tab wasn't sent: Coral closed before it went in. Send it again"

    /// `messages`: the tab's, newest first by when each was made (as the face_message store lists them). The newest one
    /// still held means its answer isn't there yet, and one dropped when Coral closed (`dropHeldFaceMessages`) that it
    /// never will be; else the newest one that went in (typed, or maybe in) anchors the
    /// read; one that failed, expired or was cancelled never does.
    static func readAnchor(_ messages: [FaceMessage]) -> ReadAnchor {
        if messages.first?.state == "held" { return .notTyped }
        let typed = messages.first(where: { $0.state == "typed" || $0.state == "unconfirmed" })?.id
        if messages.first?.state == "dropped" { return .notSent(after: typed) }
        return typed.map { .after($0) } ?? .latest
    }

    // MARK: The run a tab was started with

    static let notStartedHere = "That tab wasn't started by this tab"

    /// Why `caller` may not act on `target`; nil when it may: the target is in its tree and still on the run it was
    /// started with (`runKey`: the target's launch key now).
    static func scope(_ target: TabItem, caller: String, tabs: [TabItem], runKey: String?) -> Refusal? {
        guard isInTree(target.id, of: caller, in: tabs) else { return .usage(notStartedHere) }
        guard runHolds(target, runKey: runKey) else { return .no(runChanged) }
        return nil
    }

    /// `list --mine`: the caller's tree in `tabs`' order, only the tabs still on the run they were started with.
    static func listed(caller: String, tabs: [TabItem], runKey: (String) -> String?) -> [TabItem] {
        tree(of: caller, in: tabs).filter { runHolds($0, runKey: runKey($0.id)) }
    }

    static let runChanged = "Another agent or conversation is in that tab now"

    /// Whether `tab` still runs the agent run it was started with (`TabItem.startedRun`, `TabLaunch.resumeKey`). A tab
    /// with no key (started before keys were kept, or its start never got one) holds nothing: refused, never assumed.
    static func runHolds(_ tab: TabItem, runKey: String?) -> Bool {
        guard let started = tab.startedRun, let runKey else { return false }
        return started == runKey
    }

    /// Whether a started tab keeps its lineage across a launch change in it. It loses it when the run it was started
    /// with gives way to another: the person typed an agent there, or a start again. A first launch set after a
    /// relaunch (`old` nil) changes nothing here; the acts still refuse until the key matches (`runHolds`).
    static func keepsLineage(startedRun: String?, old: TabLaunch?, new: TabLaunch?) -> Bool {
        guard let startedRun, let old, old.resumeKey == startedRun else { return true }
        guard let new else { return false }
        return new.resumeKey == startedRun && new.kind == old.kind && new.typed == old.typed
    }

    /// The kind `start KIND` names. `default`: the person's default agent. Nil for a word that names none.
    static func kind(_ word: String, defaultKind: AgentKind?) -> AgentKind? {
        switch word {
        case "claude": .claudeCode
        case "codex": .codex
        case "copilot": .copilot
        case "opencode": .openCode
        case "antigravity": .antigravity
        case "pi": .pi
        case "default": defaultKind.flatMap { $0 == .shell ? nil : $0 }
        default: nil
        }
    }

    /// The project `--project NAME` names among the window's: its name, any case. Two of that name, or none, refuse.
    static func project(named name: String, in projects: [Project], isHome: (String) -> Bool) -> Result<Project, Refusal> {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        let found = projects.filter { !isHome($0.id) && $0.name.lowercased() == wanted }
        let shown = AgentSendText.name(name, limit: 40)
        switch found.count {
        case 1: return .success(found[0])
        case 0: return .failure(.usage("No project \(shown) in this window"))
        default: return .failure(.usage("\(found.count) projects are called \(shown); rename one, then ask again"))
        }
    }

    /// A task or a message as it goes in: cleaned (`AgentSendText.clean`: no controls, ESC and the paste-end sequence's
    /// escape among them, nothing hidden), composed, at most `textBytes`. Empty stays empty.
    static func cleanText(_ raw: String) -> Result<String, Refusal> {
        guard !raw.unicodeScalars.contains("\u{0}") else { return .failure(.usage("The text holds a NUL")) }
        let text = AgentSendText.clean(raw).text.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= textBytes else { return .failure(.usage("The text is at most 32 KB")) }
        return .success(text)
    }

    /// A start's task: cleaned as any text, and never one an agent would run as its own command (a slash command, a
    /// shell line, a file read in, a memory written), the rule a mod's task keeps (`ModStartRequest.commandStarts`).
    static func cleanTask(_ raw: String) -> Result<String, Refusal> {
        cleanText(raw).flatMap { task in
            guard let first = task.first, ModStartRequest.commandStarts.contains(first) else { return .success(task) }
            return .failure(.usage("A task can't start with \(first): the agent would run it as a command"))
        }
    }

    /// `--name TITLE` as a tab's title: one cleaned line, at most `titleLimit` characters. Nil for none.
    static func title(_ raw: String?) -> String? { line(raw, limit: titleLimit) }

    /// A group name an agent gives: one cleaned line, at most `groupNameLimit` characters. Nil for an empty one.
    static func groupName(_ raw: String?) -> String? { line(raw, limit: groupNameLimit) }

    /// One cleaned line (`AgentSendText.name`); nil when nothing visible is left.
    private static func line(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            !AgentSendText.isControl($0) && !AgentSendText.isHidden($0) && !$0.properties.isWhitespace
        }))
        guard !visible.isEmpty else { return nil }
        // Line breaks become spaces: `name` drops them, which would run two words together.
        let oneLine = raw.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\t", with: " ")
        return AgentSendText.name(oneLine, limit: limit)
    }

    // MARK: The face's words

    /// The face's agent word (`FaceAgent`).
    static func agentWord(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "cc"
        case .codex: "cx"
        case .openCode: "oc"
        case .copilot: "cp"
        case .antigravity: "ag"
        case .pi: "pi"
        case .shell: "sh"
        }
    }

    /// The face's state word (`FaceState`).
    static func stateWord(_ status: AgentStatus) -> String {
        switch status {
        case .working: "run"
        case .needsYou: "ask"
        case .done: "done"
        case .idle: "idle"
        }
    }

    /// One `list --mine` line: `{sN} AGENT STATE`, then ` pr:<n>` when one is known. `ended`: the agent left its tab
    /// (the host said gone), which the tab's status shows as idle; the line says `ended`.
    static func listLine(index: Int, tab: TabItem, pr: Int? = nil, ended: Bool = false) -> String {
        "{s\(index)} \(agentWord(tab.kind)) \(ended ? "ended" : stateWord(tab.status))" + (pr.map { " pr:\($0)" } ?? "")
    }

    /// `stop`'s lines, one per target in order (MS0.2): `stopped` once its agent left the tab, else `interrupted` (it
    /// took the Ctrl-C and is still open: a turn ended, or Claude Code at rest waits for a second one).
    static func stopLines(ended: [Bool]) -> [String] {
        ended.enumerated().map { "\($0.element ? "stopped" : "interrupted") {s\($0.offset)}" }
    }

    // MARK: Replies

    /// One turn of a transcript: the prompt that began it (nil before the first) and every reply in it, joined.
    struct Turn: Equatable {
        var prompt: String?
        var reply: String
    }

    /// The transcript's turns, oldest first: a prompt starts one; its replies are joined by a blank line.
    static func turns(_ entries: [ConversationEntry]) -> [Turn] {
        var out: [Turn] = []
        for entry in entries {
            switch entry.kind {
            case .prompt:
                out.append(Turn(prompt: entry.text, reply: ""))
            case .reply:
                let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if out.isEmpty { out.append(Turn(prompt: nil, reply: "")) }
                out[out.count - 1].reply += (out[out.count - 1].reply.isEmpty ? "" : "\n\n") + text
            default:
                continue
            }
        }
        return out
    }

    enum ReadMode: Equatable {
        case last
        /// 1 is the newest turn with a reply.
        case turn(Int)
    }

    /// The reply `read` hands back. `last`: the newest reply after the prompt framed with `nonce` (the newest message
    /// Coral typed to the tab), or the newest reply when that prompt isn't in `entries`; nil when nothing answered it yet.
    /// `turn(n)`: the nth newest turn with a reply.
    static func reply(in entries: [ConversationEntry], mode: ReadMode, after nonce: String?) -> String? {
        let all = turns(entries)
        switch mode {
        case .turn(let n):
            let answered = all.filter { !$0.reply.isEmpty }
            guard n >= 1, n <= answered.count else { return nil }
            return answered[answered.count - n].reply
        case .last:
            if let nonce, let mine = all.lastIndex(where: { $0.prompt.flatMap(AgentSendText.frameNonce) == nonce }) {
                return all[mine...].last { !$0.reply.isEmpty }?.reply
            }
            return all.last { !$0.reply.isEmpty }?.reply
        }
    }

    /// Whether the transcript's newest turn has no reply in it yet. Right after an agent's turn ends (its Stop hook,
    /// which ends a `wait`), the agent may not have written the reply to its transcript: seen live on 2026-12-11, about
    /// 5 s for Claude Code. `read` waits a moment for it instead of answering "No reply yet" or an older turn's reply.
    static func replyPending(in entries: [ConversationEntry]) -> Bool {
        guard let newest = turns(entries).last else { return true }
        return newest.reply.isEmpty
    }

    /// `--max`: the default when absent, at most `replyCap`.
    static func replyMax(_ word: String?) -> Int {
        guard let word, let n = Int(word), n > 0 else { return replyBytes }
        return min(n, replyCap)
    }
}

/// Starts in a project in the last hour, messages to a tab in the last minute (docs/41 §2.5), and the starts admitted
/// and not yet ended, so starts running at once can't pass a limit together. In memory: a relaunch starts over.
struct AgentActLimits {
    private(set) var starts: [String: [Date]] = [:]
    private(set) var sends: [String: [Date]] = [:]
    /// Starts in flight by root lead, by project, and those making a worktree by project.
    private(set) var inFlightRoots: [String: Int] = [:]
    private(set) var inFlightProjects: [String: Int] = [:]
    private(set) var inFlightWorktrees: [String: Int] = [:]

    func startsThisHour(project: String, now: Date) -> Int {
        (starts[project] ?? []).filter { now.timeIntervalSince($0) < AgentTrees.hour }.count
    }

    /// The starts of this hour and those in flight leave room for one more.
    func mayStart(project: String, now: Date) -> Bool {
        startsThisHour(project: project, now: now) + (inFlightProjects[project] ?? 0) < AgentTrees.startsPerHour
    }

    func inFlight(root: String) -> Int { inFlightRoots[root] ?? 0 }
    func worktreesInFlight(project: String) -> Int { inFlightWorktrees[project] ?? 0 }

    /// A start admitted: it counts toward its tree's working limit and its project's hour until `release`.
    mutating func reserve(root: String, project: String, worktree: Bool) {
        inFlightRoots[root, default: 0] += 1
        inFlightProjects[project, default: 0] += 1
        if worktree { inFlightWorktrees[project, default: 0] += 1 }
    }

    /// The start ended. One that opened a tab (`startedAt`) stays in the hour's count.
    mutating func release(root: String, project: String, worktree: Bool, startedAt: Date?) {
        inFlightRoots[root] = max(0, (inFlightRoots[root] ?? 0) - 1)
        inFlightProjects[project] = max(0, (inFlightProjects[project] ?? 0) - 1)
        if worktree { inFlightWorktrees[project] = max(0, (inFlightWorktrees[project] ?? 0) - 1) }
        if let startedAt { started(project: project, at: startedAt) }
    }

    mutating func started(project: String, at now: Date) {
        starts[project] = (starts[project] ?? []).filter { now.timeIntervalSince($0) < AgentTrees.hour } + [now]
    }

    func maySend(to tab: String, now: Date) -> Bool {
        (sends[tab] ?? []).filter { now.timeIntervalSince($0) < 60 }.count < AgentTrees.sendsPerMinute
    }

    mutating func sent(to tab: String, at now: Date) {
        sends[tab] = (sends[tab] ?? []).filter { now.timeIntervalSince($0) < 60 } + [now]
    }
}
