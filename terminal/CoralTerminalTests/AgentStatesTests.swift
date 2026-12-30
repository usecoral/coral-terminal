import Foundation
import XCTest

/// coral-pty-host's agent state reducer (T3.1), compiled into this bundle on its own: hook events in, one state per
/// host session out.
final class AgentStatesTests: XCTestCase {
    private let tab = UUID()
    private var states = AgentStates()

    @discardableResult
    private func apply(_ event: String?, _ payload: [String: Any] = [:], mono: UInt64? = nil, blocking: Bool = false,
                       agent: HookAgent = .claudeCode) -> AgentHookState? {
        states.apply(session: tab, agent: agent, event: event, payload: payload, mono: mono, blocking: blocking)?.state
    }

    func testEventsSetTheState() {
        XCTAssertEqual(apply("SessionStart"), .idle)
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("Stop"), .done)
        XCTAssertEqual(apply("PreCompact"), .working)
        XCTAssertEqual(apply("StopFailure"), .done)
        XCTAssertEqual(apply("Interrupt"), .idle)
        XCTAssertEqual(apply("Notification", ["notification_type": "permission_prompt"]), .needsYou)
        XCTAssertEqual(apply("SubagentStop"), .working)
        XCTAssertEqual(apply("Notification", ["notification_type": "elicitation_dialog"]), .needsYou)
        XCTAssertEqual(apply("StopCancelled"), .idle)
        XCTAssertNil(apply("permissionRequest"), "Copilot's camelCase events say nothing")
        XCTAssertNil(apply(nil))
    }

    func testASubagentEventIsIgnored() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertNil(apply("Stop", ["agent_id": "a1b2"]))
        XCTAssertNil(apply("Notification", ["agent_id": "a1b2", "notification_type": "permission_prompt"]))
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(apply("Stop", ["agent_id": ""]), .done, "an empty agent_id is the main agent")
    }

    /// A background subagent still at work after the main agent's turn ended: the tab works on, and its end waits for
    /// the main agent's next Stop.
    func testASubagentAfterTheTurnEndedIsBackgroundWork() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 10), .working)
        XCTAssertEqual(apply("Stop", mono: 20), .done)
        XCTAssertNil(apply("PreToolUse", ["agent_id": "a1"], mono: 15), "late, from the turn that ended")
        XCTAssertEqual(apply("SubagentStart", ["agent_id": "a1"], mono: 30), .working)
        XCTAssertEqual(states.entries[tab]?.background, true)
        XCTAssertNil(apply("SubagentStop", ["agent_id": "a1"], mono: 40))
        XCTAssertEqual(apply("Stop", ["background_tasks": [Any]()], mono: 50), .done)
        XCTAssertNil(apply("SubagentStop", ["agent_id": "a1"], mono: 60), "its end never starts work")
    }

    /// BG-A's list: a Stop's tasks, kept by id across Stops, and a new turn that clears them. Its subagents are named by
    /// Claude Code's task id, so their hooks add no second row.
    func testTheBackgroundListFollowsTheTasks() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 1_060)
        apply("UserPromptSubmit", mono: 10)
        let stop: [String: Any] = ["background_tasks": [
            ["id": "s1", "type": "shell", "status": "running", "description": "", "command": "npm run bench\n--watch"],
            ["id": "t9", "type": "subagent", "status": "running", "description": "Counting entries"],
        ]]
        XCTAssertNil(states.apply(session: tab, agent: .claudeCode, event: "Stop", payload: stop, mono: 20,
                                  blocking: false, at: t0))
        var event = states.backgroundEvent(of: tab)
        XCTAssertEqual(event.tasks.map(\.label), ["npm run bench --watch", "Counting entries"])
        XCTAssertEqual(event.tasks.map(\.kind), ["shell", "subagent"])
        XCTAssertEqual(event.turnEnded, 1_000_000)

        _ = states.apply(session: tab, agent: .claudeCode, event: "PreToolUse", payload: ["agent_id": "a-xyz"], mono: 30,
                         blocking: false, at: t1)
        apply("SubagentStop", ["agent_id": "a-xyz"], mono: 40)
        event = states.backgroundEvent(of: tab)
        XCTAssertEqual(event.tasks.map(\.id), ["s1", "t9"], "no second row, and its end waits for the Stop")

        _ = states.apply(session: tab, agent: .claudeCode, event: "Stop",
                         payload: ["background_tasks": [["id": "s1", "type": "shell", "status": "running"]]],
                         mono: 50, blocking: false, at: t1)
        XCTAssertEqual(states.backgroundEvent(of: tab).tasks.map(\.since), [1_000_000], "kept from when first heard")

        apply("UserPromptSubmit", mono: 60)
        XCTAssertEqual(states.backgroundEvent(of: tab), AgentBackgroundEvent(session: tab, turnEnded: nil, tasks: []))
    }

    /// A subagent that starts after the turn ended is added by its hook id, and its end takes it out. With nothing
    /// left the tab may settle if no Stop comes.
    func testASubagentAfterDoneIsListedUntilItEnds() {
        apply("UserPromptSubmit", mono: 10)
        apply("Stop", mono: 20)
        _ = states.apply(session: tab, agent: .claudeCode, event: "SubagentStart",
                         payload: ["agent_id": "a1", "agent_type": "Explore"], mono: 30, blocking: false,
                         at: Date(timeIntervalSince1970: 1_060))
        let event = states.backgroundEvent(of: tab)
        XCTAssertEqual(event.tasks.map(\.label), ["Explore"])
        XCTAssertEqual(event.tasks.first?.since, 1_060_000)
        XCTAssertEqual(event.turnEnded, 1_060_000)
        XCTAssertNil(apply("SubagentStop", ["agent_id": "a1"], mono: 40))
        XCTAssertEqual(states.entries[tab]?.tasks, [])
        XCTAssertEqual(states.entries[tab]?.canSettle, true)
    }

    /// A subagent's hook that changes nothing leaves the session's `mono` alone: a main-thread hook started before it
    /// still counts when it arrives after it.
    func testASubagentsHookDoesntHideAnOlderMainOne() {
        apply("UserPromptSubmit", mono: 10)
        XCTAssertNil(apply("PreToolUse", ["agent_id": "a1"], mono: 30))
        XCTAssertEqual(apply("Stop", mono: 20), .done)
    }

    /// A background subagent asks: the list waits through Needs you, and the answer makes it background work again.
    func testABackgroundSubagentsAskKeepsTheList() {
        apply("UserPromptSubmit", mono: 10)
        apply("Stop", ["background_tasks": [["id": "t1", "type": "subagent", "status": "running"]]], mono: 20)
        XCTAssertEqual(apply("PermissionRequest", ["agent_id": "a1"], mono: 30, blocking: true), .needsYou)
        XCTAssertEqual(states.entries[tab]?.tasks.map(\.id), ["t1"])
        XCTAssertEqual(states.answered(session: tab, now: 40)?.state, .working)
        XCTAssertEqual(states.entries[tab]?.background, true)
        XCTAssertEqual(states.entries[tab]?.canSettle, false)
    }

    func testATaskWithNoIdKeepsItsOwn() {
        apply("UserPromptSubmit", mono: 10)
        apply("Stop", ["background_tasks": [["type": "shell", "status": "running", "command": "a"]]], mono: 20)
        apply("Stop", ["background_tasks": [["type": "shell", "status": "running", "command": "b"]]], mono: 30)
        XCTAssertEqual(states.entries[tab]?.tasks.map(\.id), ["shell:b"])
    }

    func testALongLabelIsCut() {
        let label = AgentStates.label(String(repeating: "x", count: 500))
        XCTAssertEqual(label.count, AgentBackgroundEvent.maxLabel)
        XCTAssertTrue(label.hasSuffix("…"))
        XCTAssertEqual(AgentStates.label("npm\u{202E}tset\t--watch\u{200D}"), "npmtset --watch", "no overrides or tabs")
    }

    func testTheListHoldsAtMostItsLimit() {
        apply("UserPromptSubmit", mono: 1)
        let many = (0..<100).map { ["id": "s\($0)", "type": "shell", "status": "running"] }
        apply("Stop", ["background_tasks": many], mono: 2)
        XCTAssertEqual(states.entries[tab]?.tasks.count, AgentBackgroundEvent.maxTasks)
        apply("SubagentStart", ["agent_id": "extra"], mono: 3)
        XCTAssertEqual(states.entries[tab]?.tasks.count, AgentBackgroundEvent.maxTasks)
    }

    func testASubagentAfterEscChangesNothing() {
        XCTAssertEqual(apply("SessionStart"), .idle)
        XCTAssertNil(apply("PreToolUse", ["agent_id": "a1"]))
    }

    /// A subagent's ask waits on you as the main agent's would.
    func testASubagentsAskNeedsYou() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("PermissionRequest", ["agent_id": "a1b2"], blocking: true), .needsYou)
    }

    func testAnOlderMonoIsIgnored() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 200), .working)
        XCTAssertNil(apply("Stop", mono: 100))
        XCTAssertEqual(states.entries[tab], .init(state: .working, agent: .claudeCode, mono: 200))
    }

    func testAnEqualMonoIsIgnored() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 200), .working)
        XCTAssertNil(apply("Stop", mono: 200))
    }

    func testANilMonoAlwaysApplies() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 200), .working)
        XCTAssertEqual(apply("Stop"), .done)
        XCTAssertEqual(states.entries[tab]?.mono, 200, "the newest mono stays")
        XCTAssertNil(apply("UserPromptSubmit", mono: 150), "still older than the newest")
    }

    func testANewerMonoIsKeptWhenTheStateStays() {
        XCTAssertEqual(apply("PreToolUse", mono: 100), .working)
        XCTAssertNil(apply("PostToolUse", mono: 300))
        XCTAssertNil(apply("Notification", ["notification_type": "auth_success"], mono: 400))
        XCTAssertEqual(states.entries[tab]?.mono, 400)
        XCTAssertNil(apply("Stop", mono: 350))
    }

    // MARK: Left open (BG-D)

    private static var artifact: [String: Any] { ["id": "a1", "type": "monitor", "status": "running",
        "description": "live updates for artifact https://claude.ai/artifact/1gGVfLwinAzgvwvVcGQGAg (auto-armed on publish)"] }
    private static var dev: [String: Any] { ["id": "d1", "type": "shell", "status": "running", "description": "Dev server",
                                             "command": "npm run dev"] }

    func testAnArtifactLeftOpenIsDone() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 10), .working)
        XCTAssertEqual(apply("Stop", ["background_tasks": [Self.artifact]], mono: 20), .done)
        let task = states.backgroundEvent(of: tab).tasks.first
        XCTAssertEqual(task?.kind, "artifact")
        XCTAssertEqual(task?.link, "https://claude.ai/artifact/1gGVfLwinAzgvwvVcGQGAg")
        XCTAssertEqual(apply("UserPromptSubmit", mono: 30), .working)
        XCTAssertEqual(states.entries[tab]?.tasks, [], "a new turn clears it")
    }

    func testOnlyClaudeCodesOwnArtifactWatchIsLeftOpen() {
        for description in ["live updates for artifact https://claude.ai.evil.com/artifact/x", "live updates for artifact http://claude.ai/artifact/x",
                            "live updates for artifact https://u:p@claude.ai/artifact/x", "live updates for artifact https://claude.ai/settings",
                            "live updates for artifact https://claude.ai/artifact/../oauth/authorize?client_id=x",
                            "live updates for artifact https://claude.ai/artifact/%2e%2e/logout", "live updates for artifact https://claude.ai/artifact/x?q=1",
                            "live updates for artifact https://claude.ai:8443/artifact/x", "live updates for artifact https://claude.ai/artifact/x/..",
                            "watch https://claude.ai/artifact/x"] {
            XCTAssertNil(AgentBackgroundEvent.artifact(watchedBy: description), description)
        }
        var own = Self.artifact
        own["command"] = "tail -f log"
        XCTAssertEqual(apply("UserPromptSubmit", mono: 10), .working)
        XCTAssertNil(apply("Stop", ["background_tasks": [own]], mono: 20), "a monitor the agent set up still works")
    }

    func testAShellThatServesAPortIsDone() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 10), .working)
        XCTAssertNil(apply("Stop", ["background_tasks": [Self.dev, Self.artifact]], mono: 20))
        XCTAssertNotNil(states.withShells[tab])
        XCTAssertNil(states.shells(session: tab, ports: [:], alive: ["d1"]), "not listening yet")
        XCTAssertEqual(states.shells(session: tab, ports: ["d1": 3000], alive: ["d1"])?.state, .done)
        XCTAssertEqual(states.backgroundEvent(of: tab).tasks.map(\.port), [3000, nil])
        // It restarts: still a server. Then its processes go, and so does its row.
        XCTAssertNil(states.shells(session: tab, ports: [:], alive: ["d1"]))
        XCTAssertEqual(states.backgroundEvent(of: tab).tasks.count, 2)
        XCTAssertNil(states.shells(session: tab, ports: [:], alive: []))
        XCTAssertEqual(states.backgroundEvent(of: tab).tasks.map(\.kind), ["artifact"])
        XCTAssertEqual(states.entries[tab]?.state, .done)
        XCTAssertEqual(apply("UserPromptSubmit", mono: 21), .working, "your next message is never late")
    }

    func testAServerBesideRunningWorkStillWorks() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 10), .working)
        let agent: [String: Any] = ["id": "s1", "type": "subagent", "status": "running", "description": "Counting"]
        XCTAssertNil(apply("Stop", ["background_tasks": [Self.dev, agent]], mono: 20))
        XCTAssertNil(states.shells(session: tab, ports: ["d1": 3000], alive: ["d1"]))
        XCTAssertEqual(states.entries[tab]?.state, .working)
    }

    func testAStopWithARunningBackgroundTaskStillWorks() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        let tasks: [[String: Any]] = [["id": "b1", "status": "completed"], ["id": "b2", "status": "running"]]
        XCTAssertNil(apply("Stop", ["background_tasks": tasks]))
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(apply("Stop", ["background_tasks": [["id": "b1", "status": "completed"]]]), .done)
    }

    /// A scheduled cron (e.g. `/loop` or a leftover `ScheduleWakeup`) waits for its fire time: it doesn't keep a
    /// finished turn working.
    func testAStopWithOnlySessionCronsIsDone() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("Stop", ["background_tasks": [Any](), "session_crons": [["id": "c1"]]]), .done)
        XCTAssertEqual(states.entries[tab]?.background, false)
        XCTAssertEqual(states.entries[tab]?.tasks, [])
    }

    /// Claude Code 2.1.312's shape: it lists running and pending tasks, each with a type.
    func testAStopWithAPendingOrUnknownTaskStillWorks() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertNil(apply("Stop", ["background_tasks": [["id": "m1", "type": "monitor", "status": "pending"]]]))
        XCTAssertEqual(states.entries[tab]?.background, true)
        XCTAssertNil(apply("Stop", ["background_tasks": [["id": "s1", "type": "shell"]]]), "no status: still listed")
        XCTAssertEqual(apply("Stop", ["background_tasks": [["id": "s1", "status": "killed"]]]), .done)
    }

    func testTheStopSummaryNamesTypesOnly() {
        let payload: [String: Any] = [
            "background_tasks": [["type": "shell", "status": "running", "command": "secret"],
                                 ["type": "subagent", "status": "pending", "description": "private"]],
            "session_crons": [["id": "c1"]],
        ]
        XCTAssertEqual(AgentStates.backgroundSummary(payload), "tasks 2 [shell:running subagent:pending], crons 1")
        let flood: [String: Any] = ["background_tasks": Array(repeating: ["type": String(repeating: "x", count: 999)], count: 100)]
        let summary = AgentStates.backgroundSummary(flood)
        XCTAssertTrue(summary.hasPrefix("tasks 100 ["))
        XCTAssertLessThan(summary.count, 1_100, "32 short names at most")
    }

    func testAStopWithEmptyArraysIsDone() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("Stop", ["background_tasks": [Any](), "session_crons": [Any]()]), .done)
    }

    func testAnIdleNotificationAfterAStopChangesNothing() {
        XCTAssertEqual(apply("Stop"), .done)
        XCTAssertNil(apply("Notification", ["notification_type": "idle_prompt"]))
        XCTAssertEqual(states.entries[tab]?.state, .done)
    }

    /// Waiting for a prompt while it looked busy: the turn was interrupted and no Stop came.
    func testAnIdleNotificationWhileWorkingIsIdle() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("Notification", ["notification_type": "idle_prompt"]), .idle)
    }

    /// A shell left running after the Stop: Claude Code waits at its prompt a minute later, still at work.
    func testAnIdleNotificationDuringBackgroundWorkChangesNothing() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertNil(apply("Stop", ["background_tasks": [["id": "s1", "type": "shell", "status": "running"]]]))
        XCTAssertNil(apply("Notification", ["notification_type": "idle_prompt"]))
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(states.entries[tab]?.background, true)
        XCTAssertEqual(apply("Stop"), .done, "the shell ended and the agent's next turn ended")
    }

    func testAnAgentNeedingInputNeedsYou() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("Notification", ["notification_type": "agent_needs_input"]), .needsYou)
    }

    /// A compaction starts the session again in the middle of a turn: still working.
    func testACompactingSessionStartKeepsWorking() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertNil(apply("SessionStart", ["source": "compact"]))
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(apply("SessionStart", ["source": "clear"]), .idle)
    }

    func testSessionEndIsGone() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("SessionEnd"), .gone)
    }

    func testABlockingEventNeedsYou() {
        XCTAssertEqual(apply("UserPromptSubmit"), .working)
        XCTAssertEqual(apply("PermissionRequest", blocking: true), .needsYou)
        XCTAssertEqual(apply("PreToolUse", ["tool_name": "request_user_input"], blocking: true, agent: .codex), .needsYou,
                       "another agent: a change")
    }

    func testTheSameStateTwiceIsNil() {
        XCTAssertEqual(apply("PreToolUse"), .working)
        XCTAssertNil(apply("PostToolUse"))
        XCTAssertNil(apply("PreToolUse"))
    }

    func testAnAnswerMeansWorking() {
        XCTAssertNil(states.answered(session: tab, now: 10), "no state yet")
        XCTAssertEqual(apply("PermissionRequest", blocking: true), .needsYou)
        XCTAssertEqual(states.answered(session: tab, now: 10), .init(state: .working, agent: .claudeCode, mono: 10))
        XCTAssertNil(states.answered(session: tab, now: 20))
    }

    /// The agent's own permission notification started before the answer and came after it: still working.
    func testAHookStartedBeforeTheAnswerCantAskAgain() {
        XCTAssertEqual(apply("PermissionRequest", mono: 100, blocking: true), .needsYou)
        XCTAssertEqual(states.answered(session: tab, now: 300)?.state, .working)
        XCTAssertNil(apply("Notification", ["notification_type": "permission_prompt"], mono: 200))
        XCTAssertEqual(states.entries[tab]?.state, .working)
        XCTAssertEqual(apply("Stop", mono: 400), .done, "a hook started after it applies")
    }

    /// A `mono` past the host's own clock is cut to it, so it can't hold off every hook still to come.
    func testAMonoFromTheFutureIsClamped() {
        XCTAssertEqual(AgentStates.clamped(5_000, now: 1_000_000_000), 5_000)
        XCTAssertEqual(AgentStates.clamped(.max, now: 1_000), 1_000 + AgentStates.monoSlack)
        XCTAssertNil(AgentStates.clamped(nil, now: 1_000))
        XCTAssertEqual(apply("UserPromptSubmit", mono: AgentStates.clamped(.max, now: 1_000)), .working)
        XCTAssertEqual(apply("Stop", mono: 1_000 + AgentStates.monoSlack + 1), .done)
    }

    /// Copilot's camelCase event comes in the envelope, not the payload.
    func testCopilotsEventNameComesFromTheEnvelope() {
        XCTAssertEqual(AgentStates.eventName(["event": "permissionRequest", "payload": [String: Any]()]), "PermissionRequest")
        XCTAssertEqual(AgentStates.eventName(["event": "agentStop"]), "Stop")
        XCTAssertEqual(AgentStates.eventName(["event": "postToolUse", "payload": ["toolName": "bash"]]), "PostToolUse")
        XCTAssertEqual(AgentStates.eventName(["event": "notification", "payload": ["hook_event_name": "Notification"]]),
                       "Notification", "its notification names itself")
        XCTAssertEqual(AgentStates.eventName(["payload": ["hook_event_name": "Stop"]]), "Stop")
        XCTAssertNil(AgentStates.eventName(["event": "somethingNew"]))
    }

    func testDropThenApplyStartsFresh() {
        XCTAssertEqual(apply("UserPromptSubmit", mono: 500), .working)
        states.drop(tab)
        XCTAssertNil(states.entries[tab])
        XCTAssertEqual(apply("UserPromptSubmit", mono: 100), .working, "no old mono or state left")
    }

    func testTheEnvelopeNamesTheAgent() {
        XCTAssertEqual(AgentStates.agent(nil), .claudeCode)
        XCTAssertEqual(AgentStates.agent("codex"), .codex)
        XCTAssertEqual(AgentStates.agent("opencode"), .openCode)
        XCTAssertEqual(AgentStates.agent("openCode"), .openCode, "OpenCode's plugin says openCode (T0.15)")
        XCTAssertEqual(AgentStates.agent("copilot"), .copilot)
        XCTAssertEqual(AgentStates.agent("grok"), .other)
        XCTAssertEqual(AgentStates.agent("antigravity"), .antigravity)
        XCTAssertEqual(AgentStates.agent("pi"), .pi)
    }
}
