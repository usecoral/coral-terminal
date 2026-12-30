import Foundation
// The tests compile this file in next to TerminalKit's sources, which they then have without an import.
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// Pure: what the agent in each host session is doing, from its hooks (T3.1). One entry per host session (one tab),
/// set by the events of the agent's main thread; a subagent changes it by asking you, or by working on after the main
/// thread's turn ended (background work). Hooks run as separate
/// processes, so one can reach the host after a later one: `mono` (CLOCK_MONOTONIC_RAW when coral-hook started, in ns)
/// keeps an older event from undoing a newer one. An event without it always applies.
///
/// T3.3: the agent's own OSC 7501 reports (`ProgramStatus`) are a second source. With hooks they only end a turn no
/// Stop ended (Esc); with none they set the state. A hooked agent that never reports settles from Working to Idle once
/// it is quiet (`settle`).
struct AgentStates {
    struct Entry: Equatable {
        var state: AgentHookState
        var agent: HookAgent
        /// The newest `mono` seen for this session, nil when no event carried one.
        var mono: UInt64?
        /// A hook reached this session: hooks set its state, and reports only end a turn.
        var hooked = true
        /// The agent reported its state with OSC 7501 at least once, so its reports say when a turn ends.
        var reports = false
        /// The agent's last report, so an idle tells Esc (after working or blocked) from a new prompt (after done).
        var lastReport: ProgramStatus.State?
        /// Working from a Stop that left background work running: quiet then is the agent at rest, not a lost Stop.
        var background = false
        /// While `background`: what still runs (v13), and when the turn that left it ended (ms since 1970). Once done,
        /// the servers and artifacts it left open (BG-D).
        var tasks: [AgentBackgroundEvent.Task] = []
        var turnEnded: UInt64?
        /// `tasks` came from a Stop's list, which names its subagents by Claude Code's task id, not their hook id.
        var listedByStop = false
        /// The agent's own records (an OSC 7501 report's `id`) that wait on you, such as Codex's hooks review before
        /// its first prompt (`startup/hooks`, MS0.1). While one does, the tab needs you. A hook's new state drops them:
        /// the agent is past that screen.
        var blockedRecords: Set<String> = []
        /// What the tab was when a blocked record made it need you, given back when the last one clears. Nil when it
        /// already needed you.
        var beforeBlocked: AgentHookState?

        /// `settle` may end this turn: Working from hooks, never reported, not background work, and an agent whose
        /// spinner was measured never to pause 3 s while it works (`spikes/osc-status`).
        var canSettle: Bool {
            state == .working && hooked && !reports && !background && AgentStates.settles.contains(agent)
        }
    }

    /// The agents whose output was measured to flow the whole time they work.
    static let settles: Set<HookAgent> = [.claudeCode, .codex]

    private(set) var entries: [UUID: Entry] = [:]

    /// The events that mean the agent is at work (Claude Code's `hook_event_name`; Codex uses the same names).
    static let workingEvents: Set<String> = [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PreCompact", "SubagentStart", "SubagentStop",
        // Antigravity's model calls after the first (`AntigravityHooks.stepEvent`, its payload normalized on arrival).
        "AntigravityStep",
    ]

    /// The agent named in coral-hook's envelope (`agent`, absent for Claude Code). OpenCode's plugin says "openCode".
    static func agent(_ name: String?) -> HookAgent {
        switch name?.lowercased() {
        case nil: .claudeCode
        case "codex": .codex
        case "opencode": .openCode
        case "copilot": .copilot
        case "antigravity": .antigravity
        case "pi": .pi
        default: .other
        }
    }

    /// How far past the host's own clock an event's `mono` may claim to be: a hook started before it reached the host,
    /// so a later one is a clock skew at most. Anything further is cut to it, so no event can claim to be newer than
    /// every hook still to come.
    static let monoSlack: UInt64 = 100_000_000

    /// `mono` as the host takes it: at most its own clock `now` plus `monoSlack`.
    static func clamped(_ mono: UInt64?, now: UInt64) -> UInt64? {
        mono.map { min($0, now &+ monoSlack) }
    }

    /// The new entry when the session's state changed, else nil. `blocking`: an ask that waits on you (held, or
    /// handed back to the agent's own prompt).
    mutating func apply(session: UUID, agent: HookAgent, event: String?, payload: [String: Any], mono: UInt64?,
                        blocking: Bool, at now: Date = Date()) -> Entry? {
        // pi's hooks are only its session report and Coral's asks: its own reports (OSC 7501) carry its state, needs
        // you included (the ask's dialog), so a hook changes nothing here and never makes the tab hooked.
        if agent == .pi { return nil }
        // A subagent's routine events: the tab shows the main agent only. Its ask still waits on you.
        let agentID = payload["agent_id"] as? String ?? ""
        let subagent = !agentID.isEmpty && !blocking
        var entry = entries[session]
        if subagent {
            // It touches the entry only when it is background work: otherwise its `mono` could pass over a main-thread
            // hook still on its way, which would then count as late and be lost.
            if let newest = entry?.mono, let mono, mono <= newest { return nil }
            guard var kept = entry else { return nil }
            if event == "SubagentStop", kept.background { return subagentEnded(agentID, session: session, &kept, mono: mono) }
            guard Self.backgroundWork(event: event, current: kept.state, background: kept.background) != nil else { return nil }
        }
        // MS0.1: an agent started with a task reports Working while it loads (Codex starts its MCP servers first), and
        // only then runs its SessionStart hooks, right before the task's UserPromptSubmit. That first hook is the same
        // turn starting, not one ending: a `wait` must not hear it as done.
        let startsTheTurn = event == "SessionStart" && !subagent && !blocking
            && entry.map { !$0.hooked && $0.state == .working } == true
        entry?.hooked = true
        if let mono {
            // Late or repeated: a newer event already set this session.
            if let newest = entry?.mono, mono <= newest {
                if let entry { entries[session] = entry }
                return nil
            }
            entry?.mono = mono
        }
        // What a Stop leaves. Only servers and artifacts: the agent won't go on by itself, so the turn is done (BG-D).
        let listed = event == "Stop" && !subagent && !blocking ? Self.tasks(payload, keeping: entry?.tasks ?? [], now: now) : []
        let onlyOpen = !listed.isEmpty && listed.allSatisfy(\.isOpen) && listed.count == Self.inFlight(payload).count
        let next: AgentHookState? = if subagent {
            .working
        } else if onlyOpen {
            .done
        } else if startsTheTurn {
            nil
        } else {
            blocking ? .needsYou : Self.state(event: event, payload: payload, current: entry?.state,
                                              background: entry?.background ?? false)
        }
        guard let state = next else {
            if let entry { entries[session] = entry }
            return nil
        }
        let background = state == .working && (subagent || event == "Stop")
        // A background subagent's ask keeps the list: once answered, the tab is background work again (`answered`).
        let keepsList = background || (state == .needsYou && !(entry?.tasks.isEmpty ?? true))
        var tasks = keepsList ? entry?.tasks ?? [] : []
        var turnEnded = keepsList ? entry?.turnEnded : nil
        var listedByStop = keepsList && (entry?.listedByStop ?? false)
        if background, subagent {
            // A Stop's list already names the subagents running then, by Claude Code's own task id: only one started
            // after the turn ended (the tab was done) is added, by its hook id.
            if !listedByStop, tasks.count < AgentBackgroundEvent.maxTasks, !tasks.contains(where: { $0.id == agentID }) {
                let type = payload["agent_type"] as? String ?? ""
                tasks.append(.init(id: agentID, kind: "subagent", label: Self.label(type.isEmpty ? "Agent" : type),
                                   since: AgentBackgroundEvent.milliseconds(now)))
            }
            if turnEnded == nil { turnEnded = AgentBackgroundEvent.milliseconds(now) }
        } else if background {
            tasks = listed
            turnEnded = AgentBackgroundEvent.milliseconds(now)
            listedByStop = true
        } else if onlyOpen {
            // Not `listedByStop`: no subagent is in it, so one that starts later adds itself.
            tasks = listed
            turnEnded = AgentBackgroundEvent.milliseconds(now)
        }
        if var old = entry, old.state == state, old.agent == agent {
            old.background = background
            old.tasks = tasks
            old.turnEnded = turnEnded
            old.listedByStop = listedByStop
            entries[session] = old
            return nil
        }
        let new = Entry(state: state, agent: agent, mono: entry?.mono ?? mono, reports: entry?.reports ?? false,
                        lastReport: entry?.lastReport, background: background, tasks: tasks, turnEnded: turnEnded,
                        listedByStop: listedByStop)
        entries[session] = new
        return new
    }

    /// A background subagent ended: it leaves the list, and the main agent's next Stop says what still runs. With
    /// nothing left the tab is no longer background work, so a quiet one settles (`settle`) if no Stop comes.
    private mutating func subagentEnded(_ id: String, session: UUID, _ entry: inout Entry, mono: UInt64?) -> Entry? {
        let worked = entry.tasks.contains { !$0.isOpen }
        entry.tasks.removeAll { $0.id == id }
        if let mono { entry.mono = mono }
        if worked, entry.tasks.allSatisfy(\.isOpen) {
            entry.background = false
            if entry.tasks.isEmpty { entry.turnEnded = nil }
            entry.listedByStop = false
        }
        entries[session] = entry
        return nil
    }

    /// The sessions with a background shell to look at (`shells`): one that may come to serve a port, or does. With when
    /// their turn ended (ms since 1970).
    var withShells: [UUID: UInt64] {
        entries.compactMapValues { entry in
            entry.tasks.contains { $0.kind == "shell" || $0.kind == "server" } ? entry.turnEnded : nil
        }
    }

    /// BG-D: what the background shells in `session` do now. One that listens is a server, left open rather than at
    /// work; it stays one while it restarts, and goes once its processes do. The new entry when only servers and
    /// artifacts are left of background work: the turn is done. `mono` stays, so your next message, on its way already,
    /// is never late.
    mutating func shells(session: UUID, ports: [String: Int], alive: Set<String>) -> Entry? {
        guard var entry = entries[session] else { return nil }
        entry.tasks = entry.tasks.compactMap { task in
            var task = task
            if task.kind == "shell" || task.kind == "server", let port = ports[task.id] {
                task.kind = "server"
                task.port = port
            } else if task.kind == "server", !alive.contains(task.id) {
                return nil
            }
            return task
        }
        if entry.tasks.isEmpty { entry.turnEnded = nil }
        let done = entry.state == .working && entry.background && !entry.tasks.isEmpty && entry.tasks.allSatisfy(\.isOpen)
            && entry.tasks.count < AgentBackgroundEvent.maxTasks
        if done {
            entry.state = .done
            entry.background = false
            entry.listedByStop = false
        }
        entries[session] = entry
        return done ? entry : nil
    }

    /// What the agent in `session` left running after its turn ended, for the app (v13).
    func backgroundEvent(of session: UUID) -> AgentBackgroundEvent {
        let entry = entries[session]
        return AgentBackgroundEvent(session: session, turnEnded: entry?.turnEnded, tasks: entry?.tasks ?? [])
    }

    /// A Stop's tasks in flight, in its order. One heard of before keeps when it was first heard.
    static func tasks(_ payload: [String: Any], keeping old: [AgentBackgroundEvent.Task],
                      now: Date) -> [AgentBackgroundEvent.Task] {
        inFlight(payload).prefix(AgentBackgroundEvent.maxTasks).map { task in
            // No id: what it is and does stands in, so another task never takes its place and its time.
            let id = (task["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "\(task["type"] as? String ?? ""):\(task["description"] as? String ?? task["command"] as? String ?? "")"
            let kind = task["type"] as? String ?? ""
            let words = [task["description"], task["command"], task["agent_type"], task["name"], task["tool"]]
                .compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let before = old.first { $0.id == id }
            let since = before?.since ?? AgentBackgroundEvent.milliseconds(now)
            // Claude Code's own watch on an artifact runs no command; one the agent set up does.
            if kind == "monitor", task["command"] == nil,
               let link = (task["description"] as? String).flatMap(AgentBackgroundEvent.artifact(watchedBy:)) {
                return .init(id: id, kind: "artifact", label: "Artifact", since: since, link: link)
            }
            // A shell that served a port still does until a look says otherwise (`shells`).
            let port = kind == "shell" ? before?.port : nil
            return .init(id: id, kind: port == nil ? label(kind.isEmpty ? "task" : kind) : "server", label: label(words ?? kind),
                         since: since, port: port)
        }
    }

    /// One line of at most `AgentBackgroundEvent.maxLabel` characters: controls become spaces, and the characters that
    /// draw nothing (direction overrides, joiners) go, so no label can turn the row's words around.
    static func label(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(4 * AgentBackgroundEvent.maxLabel) {
            if scalar.properties.generalCategory == .format { continue }
            scalars.append(CharacterSet.controlCharacters.contains(scalar) ? " " : scalar)
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        guard line.count > AgentBackgroundEvent.maxLabel else { return line }
        return String(line.prefix(AgentBackgroundEvent.maxLabel - 1)) + "…"
    }

    /// The program apps that speak for each agent in their reports' `app`.
    static let reportApps: [String: HookAgent] = [
        "claude-code": .claudeCode, "codex": .codex, "opencode": .openCode, "copilot": .copilot,
        // pi has no hooks: these reports are all Coral hears from it (pi 1.10, `ProgramStatusReporter`).
        "pi": .pi,
    ]

    /// An OSC 7501 report from `agent`, the session's foreground agent, read at `now` (the host's clock, as `mono`).
    /// The new entry when the state changed, else nil. A child record (`id`) never speaks for the tab's own state, but
    /// one that is blocked waits on you (`record`).
    mutating func report(session: UUID, agent: HookAgent, status: ProgramStatus, now: UInt64) -> Entry? {
        guard status.id == nil else { return record(session: session, agent: agent, status: status, now: now) }
        // `agent` is the one in front now (`Host.programStatus`): an entry of another is left over from before it.
        let kept = entries[session].flatMap { $0.agent == agent ? $0 : nil }
        var entry = kept ?? Entry(state: .idle, agent: agent, mono: nil, hooked: false)
        let fresh = kept == nil
        let previous = entry.lastReport
        entry.reports = true
        entry.lastReport = status.state
        let target: AgentHookState? = switch status.state {
        case .working: .working
        case .idle: .idle
        case .done, .error: .done
        case .blocked: .needsYou
        // The program is leaving: its foreground going (`Host.checkForegrounds`) clears the state.
        case .clear: nil
        }
        // Esc: idle right after the agent said it was working or asking. Codex also says idle as a new prompt
        // starts, after done, which ends nothing.
        let interrupted = target == .idle && (previous == .working || previous == .blocked)
        let applies: Bool
        if entry.hooked {
            // Hooks say more (asks, background tasks after a Stop): a report only ends a turn no Stop ended.
            applies = interrupted && !entry.background && (entry.state == .working || entry.state == .needsYou)
        } else {
            // A done turn stays done until the next one starts.
            applies = target != nil && (fresh || !(target == .idle && entry.state == .done))
        }
        guard applies, let target else {
            if !fresh { entries[session] = entry }
            return nil
        }
        if !entry.blockedRecords.isEmpty, entry.beforeBlocked != nil {
            // A record still waits on you: this is what the tab goes back to once it clears.
            entry.beforeBlocked = target
            entries[session] = entry
            return nil
        }
        let changed = fresh || entry.state != target
        // Newer than every hook started before it, so a late one from the turn it ended can't undo it.
        entry.mono = max(entry.mono ?? 0, now)
        entry.state = target
        entry.background = false
        entry.tasks = []
        entry.turnEnded = nil
        entry.listedByStop = false
        entries[session] = entry
        return changed ? entry : nil
    }

    /// At most this many blocked records per session; more are dropped, so a program can't grow the set without end.
    static let maxBlockedRecords = 16

    /// A child record's report (MS0.1). The spec keeps the root's state as it is, but a blocked record is still
    /// something in this tab waiting on you: Codex says `state=blocked:kind=permission:id=startup/hooks` on its hooks
    /// review before its first prompt, and nothing else then (no hook, no root report), so without this a started
    /// Codex sat at that screen looking idle. Any other state for the record ends its wait; `clear` ends its children's
    /// too. When the last one ends, the tab goes back to what it was.
    private mutating func record(session: UUID, agent: HookAgent, status: ProgramStatus, now: UInt64) -> Entry? {
        guard let id = status.id else { return nil }
        let kept = entries[session].flatMap { $0.agent == agent ? $0 : nil }
        if status.state == .blocked {
            var entry = kept ?? Entry(state: .idle, agent: agent, mono: nil, hooked: false)
            guard entry.blockedRecords.contains(id) || entry.blockedRecords.count < Self.maxBlockedRecords else { return nil }
            entry.blockedRecords.insert(id)
            guard entry.state != .needsYou else {
                entries[session] = entry
                return nil
            }
            entry.beforeBlocked = entry.state
            entry.state = .needsYou
            entry.mono = max(entry.mono ?? 0, now)
            entries[session] = entry
            return entry
        }
        guard var entry = kept, !entry.blockedRecords.isEmpty else { return nil }
        entry.blockedRecords = entry.blockedRecords.filter {
            status.state == .clear ? $0 != id && !$0.hasPrefix(id + "/") : $0 != id
        }
        guard entry.blockedRecords.isEmpty, let before = entry.beforeBlocked else {
            entries[session] = entry
            return nil
        }
        entry.beforeBlocked = nil
        guard entry.state == .needsYou, before != .needsYou else {
            entries[session] = entry
            return nil
        }
        entry.state = before
        entry.mono = max(entry.mono ?? 0, now)
        entries[session] = entry
        return entry
    }

    /// How long a hooked agent's turn may go with no output and no hook before it counts as over.
    static let quietFor: UInt64 = 3_000_000_000

    /// T3.3, cmux's settle rule: a hooked agent still Working that printed nothing for `quietFor` and sent no hook in
    /// that time ended its turn with no Stop (Esc, a timeout). It goes to Idle, never Done, so nothing alerts. Only
    /// for agents that never reported with OSC 7501: theirs say so at once. `quietSince`: the session's last output.
    mutating func settle(session: UUID, quietSince: UInt64?, now: UInt64) -> Entry? {
        guard var entry = entries[session], entry.canSettle else { return nil }
        let last = max(entry.mono ?? 0, quietSince ?? 0)
        guard now >= last, now - last >= Self.quietFor else { return nil }
        entry.state = .idle
        entry.mono = max(entry.mono ?? 0, now)
        entries[session] = entry
        return entry
    }

    /// The sessions `settle` may end a turn in.
    var settling: [UUID] {
        entries.compactMap { $0.value.canSettle ? $0.key : nil }
    }

    /// A held ask in the session was answered from Coral Terminal at `now` (the host's clock, as `mono`): the agent
    /// goes on. The answer counts as newer than every hook started before it, so a late one (the agent's own
    /// permission notification) can't set Needs you again.
    mutating func answered(session: UUID, now: UInt64) -> Entry? {
        guard var entry = entries[session] else { return nil }
        entry.mono = max(entry.mono ?? 0, now)
        let changed = entry.state != .working
        entry.state = .working
        // A background subagent's ask, answered: what still runs goes on in the background.
        entry.background = entry.tasks.contains { !$0.isOpen }
        entries[session] = entry
        return changed ? entry : nil
    }

    mutating func drop(_ session: UUID) {
        entries[session] = nil
    }

    /// Copilot's camelCase event names (coral-hook's `--event`, in the envelope's `event`) as Claude Code's, as
    /// Coral.app's `CopilotHook.eventNames` maps them. Its `notification` names itself in the payload.
    static let copilotEvents: [String: String] = [
        "sessionStart": "SessionStart", "sessionEnd": "SessionEnd", "preCompact": "PreCompact",
        "userPromptSubmitted": "UserPromptSubmit", "preToolUse": "PreToolUse", "postToolUse": "PostToolUse",
        "postToolUseFailure": "PostToolUseFailure", "permissionRequest": "PermissionRequest", "agentStop": "Stop",
    ]

    /// The event's name in Claude Code's words: the payload's `hook_event_name`, else Copilot's `event`.
    static func eventName(_ envelope: [String: Any]) -> String? {
        let payload = envelope["payload"] as? [String: Any] ?? [:]
        if let name = payload["hook_event_name"] as? String { return name }
        return (envelope["event"] as? String).flatMap { copilotEvents[$0] }
    }

    /// The state a routine event sets, or nil when it says nothing about it. `current` is the session's state now;
    /// `background`: it works on from a Stop that left tasks running.
    static func state(event: String?, payload: [String: Any], current: AgentHookState? = nil,
                      background: Bool = false) -> AgentHookState? {
        guard let event else { return nil }
        if workingEvents.contains(event) { return .working }
        switch event {
        case "SessionStart":
            // A compaction starts the session again mid-turn: the agent is still at work.
            return payload["source"] as? String == "compact" ? nil : .idle
        case "Notification":
            switch payload["notification_type"] as? String {
            case "permission_prompt", "elicitation_dialog", "agent_needs_input":
                return .needsYou
            case "idle_prompt":
                // Waiting for a prompt. After a Stop the agent is already done; still at work means the turn was
                // interrupted and no Stop came. Background work (a shell left running) waits at the prompt too, a
                // minute after its Stop: the agent still works, and the task's end wakes it.
                return current == .working && !background ? .idle : nil
            default:
                return nil
            }
        case "Stop":
            // Still at work in the background: a task in flight. Scheduled crons (e.g. `/loop` or a leftover
            // `ScheduleWakeup`) sit idle until their next fire time, so they don't keep a finished turn working.
            return !inFlight(payload).isEmpty ? .working : .done
        case "StopFailure":
            return .done
        case "Interrupt", "StopCancelled":
            return .idle
        case "SessionEnd":
            return .gone
        default:
            return nil
        }
    }

    /// A Stop's (or SubagentStop's) `background_tasks` still in flight. Claude Code lists only running and pending
    /// ones, with more statuses than it documents, so every entry counts unless it says it ended.
    static func inFlight(_ payload: [String: Any]) -> [[String: Any]] {
        let ended: Set<String> = ["completed", "failed", "killed", "cancelled", "stopped"]
        return (payload["background_tasks"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            .filter { !ended.contains($0["status"] as? String ?? "") }
    }

    /// The state a subagent's routine event sets: Working once the main agent's turn ended, as one started in the
    /// background, else nil. Its end says nothing: the main agent hears of it and its next Stop settles the tab.
    static func backgroundWork(event: String?, current: AgentHookState?, background: Bool) -> AgentHookState? {
        guard let event, workingEvents.contains(event), event != "SubagentStop",
              current == .done || (current == .working && background) else { return nil }
        return .working
    }

    /// A Stop's background work for the log: each task's type and status, never its command or description.
    static func backgroundSummary(_ payload: [String: Any]) -> String {
        let tasks = (payload["background_tasks"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let crons = (payload["session_crons"] as? [Any])?.count ?? 0
        // The agent's own words: short, and only so many, so a hook can't flood the log.
        func word(_ value: Any?) -> String { String(label(value as? String ?? "?").prefix(24)) }
        let names = tasks.prefix(AgentBackgroundEvent.maxTasks).map { "\(word($0["type"])):\(word($0["status"]))" }
        return "tasks \(tasks.count) [\(names.joined(separator: " "))], crons \(crons)"
    }
}
