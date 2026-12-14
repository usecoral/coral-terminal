import CoralHistory
import Darwin
import XCTest
@testable import CoralTerminal

/// Restore after restart (T4.2): when a launch offers, what it offers, the tabs it brings back waiting, the resume
/// guard (running sessions, Codex's writer lock, Claude Code's own record, the 60 s claim) and the sheet's words.
/// Temp folders only; the real home is never read.
@MainActor
final class RestoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RestoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: The offer

    private func rows() -> WorkspaceRows {
        var rows = WorkspaceRows()
        for (i, id) in ["b", "a"].enumerated() {
            rows.projects.append(ProjectRecord(id: id, folder: "/work/\(id)", name: id, color: 0, pinned: false,
                                               position: i, created: t0))
        }
        func tab(_ id: String, _ project: String, _ position: Int, agent: Bool = false) -> TabRecord {
            TabRecord(id: id, projectID: project, groupID: nil, position: position, title: id, kind: agent ? .agent : .shell,
                      agentKind: agent ? "claudeCode" : nil, sessionID: agent ? "s-\(id)" : nil, transcriptPath: nil,
                      cwd: "/work/\(project)", branch: nil, worktree: nil, pinned: false, created: t0, lastSeen: t0,
                      agentName: agent ? "Claude 1" : nil, state: agent ? "needsYou" : nil,
                      stateSince: agent ? t0 : nil)
        }
        rows.tabs = [tab("a2", "a", 1), tab("a1", "a", 0, agent: true), tab("b1", "b", 0), tab("x", "gone", 0)]
        rows.panes = [PaneRecord(id: "b1", tabID: "b1", position: 0, cwd: nil, hostSession: alive.uuidString)]
        return rows
    }

    private let alive = UUID()

    func testOnlyALaunchAfterARestartOffersAndInSidebarOrder() {
        let boot = t0.addingTimeInterval(100)
        let offer = RestoreOffer.decide(rows: rows(), alive: [], boot: boot, downAt: t0.addingTimeInterval(40),
                                        lastLaunch: t0, pending: nil)
        XCTAssertEqual(offer?.tabs, ["b1", "a1", "a2"], "projects as listed, tabs by place; a project that went has none")
        XCTAssertEqual(offer?.restartAt, boot)
        XCTAssertEqual(offer?.cutAt, t0.addingTimeInterval(40))
        // No restart since the last launch: a quit, a force quit or a crash.
        XCTAssertNil(RestoreOffer.decide(rows: rows(), alive: [], boot: t0, downAt: nil,
                                         lastLaunch: t0.addingTimeInterval(1), pending: nil))
        // The first launch ever, or a boot time that can't be read.
        XCTAssertNil(RestoreOffer.decide(rows: rows(), alive: [], boot: boot, downAt: nil, lastLaunch: nil, pending: nil))
        XCTAssertNil(RestoreOffer.decide(rows: rows(), alive: [], boot: nil, downAt: nil, lastLaunch: t0, pending: nil))
        // A tab a host still runs isn't offered.
        XCTAssertEqual(RestoreOffer.decide(rows: rows(), alive: [alive], boot: boot, downAt: nil, lastLaunch: t0,
                                           pending: nil)?.tabs, ["a1", "a2"])
        // A shutdown after the boot isn't this restart's.
        XCTAssertNil(RestoreOffer.decide(rows: rows(), alive: [], boot: boot, downAt: boot.addingTimeInterval(5),
                                         lastLaunch: t0, pending: nil)?.downAt)
    }

    func testAnOfferNotAnsweredStandsForTheTabsStillThere() {
        let pending = RestoreOffer(restartAt: t0, downAt: nil, tabs: ["a1", "gone", "b1"])
        let offer = RestoreOffer.decide(rows: rows(), alive: [alive], boot: t0, downAt: nil,
                                        lastLaunch: t0.addingTimeInterval(9), pending: pending)
        XCTAssertEqual(offer, RestoreOffer(restartAt: t0, downAt: nil, tabs: ["a1"]))
        XCTAssertNil(RestoreOffer.decide(rows: rows(), alive: [], boot: t0, downAt: nil, lastLaunch: t0,
                                         pending: RestoreOffer(restartAt: t0, downAt: nil, tabs: ["gone"])))
    }

    func testMemoryKeepsTheLaunchThePendingOfferAndHowTheLastRunEnded() throws {
        let suite = "RestoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = RestoreMemory(defaults: defaults)
        XCTAssertNil(memory.lastLaunch)
        XCTAssertFalse(memory.lastRunEndedUnexpectedly)
        let offer = RestoreOffer(restartAt: t0, downAt: t0.addingTimeInterval(-60), tabs: ["a"])
        memory.launched(at: t0, offer: offer)
        XCTAssertEqual(memory.lastLaunch, t0)
        XCTAssertEqual(memory.pending, offer)
        XCTAssertTrue(memory.lastRunEndedUnexpectedly, "until it quits")
        memory.quitting()
        XCTAssertFalse(memory.lastRunEndedUnexpectedly)
        memory.setPending(nil)
        XCTAssertNil(memory.pending)
    }

    func testTheDownTimeIsTheShutdownJustBeforeThisBoot() {
        let boot = t0
        // Newest first: this boot's own record, the shutdown, the boot before.
        XCTAssertEqual(BootClock.downTime(before: boot, newestFirst: [(true, boot.addingTimeInterval(-4)),
                                                                      (false, boot.addingTimeInterval(-90)),
                                                                      (true, boot.addingTimeInterval(-9_000))]),
                       boot.addingTimeInterval(-90))
        // A power loss or a panic wrote no shutdown: the record before this boot is the boot before it.
        XCTAssertNil(BootClock.downTime(before: boot, newestFirst: [(true, boot), (true, boot.addingTimeInterval(-9_000)),
                                                                    (false, boot.addingTimeInterval(-20_000))]))
        XCTAssertNil(BootClock.downTime(before: boot, newestFirst: []))
        // A quick restart: the shutdown 40 s before the boot still counts.
        XCTAssertEqual(BootClock.downTime(before: boot, newestFirst: [(true, boot.addingTimeInterval(-3)),
                                                                      (false, boot.addingTimeInterval(-40)),
                                                                      (true, boot.addingTimeInterval(-9_000))]),
                       boot.addingTimeInterval(-40))
        XCTAssertNotNil(BootClock.bootTime())
    }

    // MARK: Loading

    /// MS0.2: an app restart while a started agent's session lives on keeps it in its lead's tree; a typed agent's
    /// tab keys on its session as before.
    func testAStartedAgentStillRunningKeepsItsLeadsRun() throws {
        var rows = rows()
        rows.panes.append(PaneRecord(id: "a1", tabID: "a1", position: 0, cwd: nil, hostSession: alive.uuidString))
        rows.tabs[1].startedBy = "lead"
        rows.tabs[1].startedRun = "41b13e0c743d"
        let restored = WorkspaceStore.restore(rows, alive: [alive], now: t0)
        let child = try XCTUnwrap(restored.snapshot.tabs.first { $0.id == "a1" })
        XCTAssertEqual(child.startedRun, "41b13e0c743d")
        XCTAssertEqual(restored.launches["a1"]?.resumeKey, "41b13e0c743d")
        XCTAssertTrue(AgentTrees.runHolds(child, runKey: restored.launches["a1"]?.resumeKey))
        rows.tabs[1].startedBy = nil
        rows.tabs[1].startedRun = nil
        XCTAssertEqual(WorkspaceStore.restore(rows, alive: [alive], now: t0).launches["a1"]?.resumeKey, "s-a1")
    }

    func testAnOfferedAgentWaitsAsAnAgentWithItsState() throws {
        var rows = rows()
        rows.tabs[1].modelID = "opus"
        rows.tabs[1].model = "Opus"
        let restored = WorkspaceStore.restore(rows, alive: [], offered: ["a1"], now: t0)
        let tab = try XCTUnwrap(restored.snapshot.tabs.first { $0.id == "a1" })
        XCTAssertEqual(tab.kind, .claudeCode)
        XCTAssertEqual(tab.agentName, "Claude 1")
        XCTAssertEqual(tab.model, "Opus")
        XCTAssertEqual(tab.status, .needsYou)
        XCTAssertEqual(tab.since, t0)
        let launch = try XCTUnwrap(restored.launches["a1"])
        XCTAssertEqual(launch.state, .awaitingRestore)
        XCTAssertEqual(launch.resumes, "s-a1")
        XCTAssertEqual(launch.sessionID, "s-a1")
        XCTAssertEqual(launch.model, "opus")
        XCTAssertEqual(launch.workingFolder, "/work/a")
        // Not offered: a Terminal, as before.
        let plain = WorkspaceStore.restore(rows, alive: [], now: t0)
        XCTAssertEqual(plain.snapshot.tabs.first { $0.id == "a1" }?.kind, .shell)
        XCTAssertNil(plain.launches["a1"])
    }

    func testAnAgentTabSavesItsStateAndAShellNone() throws {
        let api = Project(id: "p", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE), folder: "/work/api")
        var agent = TabItem(id: "c", projectID: "p", groupID: nil, title: "c", kind: .claudeCode, agentName: "Claude 1",
                            model: nil, branch: "", status: .done, detail: "", last: "", next: nil, lastSeen: "now")
        agent.since = t0
        let shell = TabItem(id: "s", projectID: "p", groupID: nil, title: "s", kind: .shell, agentName: "Terminal",
                            model: nil, branch: "", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        let rows = WorkspaceStore.rows(WorkspaceStore.Live(projects: [api], groups: [], tabs: [agent, shell], launches: [:],
                                                          folders: [:], sessions: [:]), previous: .init(), now: t0)
        XCTAssertEqual(rows.tabs.map(\.state), ["done", nil])
        XCTAssertEqual(rows.tabs.map(\.stateSince), [t0, nil])
        // A state change alone saves the state but doesn't move last seen.
        agent.status = .working
        let later = WorkspaceStore.rows(WorkspaceStore.Live(projects: [api], groups: [], tabs: [agent, shell], launches: [:],
                                                           folders: [:], sessions: [:]),
                                        previous: rows, now: t0.addingTimeInterval(600))
        XCTAssertEqual(later.tabs.first?.state, "working")
        XCTAssertEqual(later.tabs.first?.lastSeen, t0)
    }

    func testTheStateRoundTripsThroughTheDatabase() throws {
        let db = try TerminalDatabase.inMemory()
        var rows = rows()
        rows.tabs.removeLast()
        rows.panes = []
        try db.apply(WorkspaceStore.change(from: WorkspaceRows(), to: rows), at: t0)
        let back = try db.workspaceRows()
        XCTAssertEqual(back.tabs.first { $0.id == "a1" }?.state, "needsYou")
        XCTAssertEqual(back.tabs.first { $0.id == "a1" }?.stateSince, t0)
    }

    // MARK: The guard

    private func guardian(processes: [pid_t]? = [], arguments: [pid_t: [String]] = [:]) -> ResumeGuard {
        var guardian = ResumeGuard(home: root, claims: root.appending(path: "claims"))
        guardian.processes = { processes }
        guardian.arguments = { arguments[$0] ?? [] }
        guardian.isAgent = { arguments[$0] != nil }
        guardian.isLive = { arguments[$0] != nil }
        guardian.codexLockWait = .milliseconds(100)
        return guardian
    }

    func testASessionInAnAgentsWordsIsRunning() async {
        let id = "0f6c1d2e-1111-4222-8333-444455556666"
        var check = await guardian(processes: [40, 41], arguments: [41: ["claude", "--resume", id]])
            .check(kind: .claudeCode, id: id)
        XCTAssertEqual(check, .running(41))
        check = await guardian(processes: [41], arguments: [41: ["copilot", "--resume=\(id)"]]).check(kind: .copilot, id: id)
        XCTAssertEqual(check, .running(41))
        check = await guardian(processes: [41], arguments: [41: ["claude", "--resume", id + "0"]])
            .check(kind: .claudeCode, id: id)
        XCTAssertEqual(check, .free)
        // Processes that can't be listed: unknown, never "not running".
        check = await guardian(processes: nil).check(kind: .claudeCode, id: id)
        XCTAssertEqual(check, .unknown)
    }

    func testClaudeCodesOwnRecordOfALiveProcessCounts() async throws {
        let id = "0f6c1d2e-1111-4222-8333-444455556666"
        let folder = root.appending(path: ".claude/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"pid":52,"sessionId":"\#(id)","cwd":"/work"}"#.utf8).write(to: folder.appending(path: "52.json"))
        try Data(#"{"pid":53,"sessionId":"\#(id)"}"#.utf8).write(to: folder.appending(path: "53.json"))
        // 52 runs (a claude typed with no id in its words, then /resume); 53 is gone.
        var check = await guardian(processes: [52], arguments: [52: ["claude"]]).check(kind: .claudeCode, id: id)
        XCTAssertEqual(check, .running(52))
        check = await guardian(processes: [], arguments: [:]).check(kind: .claudeCode, id: id)
        XCTAssertEqual(check, .free)
    }

    func testAHeldCodexWriterLockIsRunningAfterTheWait() async throws {
        let folder = root.appending(path: ".codex/thread-writer-locks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "thread-1.lock").path
        let fd = open(path, O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        // Another open file description: flock sees it as another holder, as it would Codex.
        var check = await guardian().check(kind: .codex, id: "thread-1")
        XCTAssertEqual(check, .running(nil))
        // Let go during the wait: free.
        Task.detached {
            try? await Task.sleep(for: .milliseconds(30))
            flock(fd, LOCK_UN)
        }
        var slow = guardian()
        slow.codexLockWait = .seconds(2)
        check = await slow.check(kind: .codex, id: "thread-1")
        XCTAssertEqual(check, .free)
        close(fd)
        // No lock file: no writer, and none is made.
        check = await guardian().check(kind: .codex, id: "thread-2")
        XCTAssertEqual(check, .free)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "thread-2.lock").path))
    }

    func testAClaimHoldsForAMinute() throws {
        let guardian = guardian()
        XCTAssertEqual(guardian.claim(kind: .codex, id: "thread-1", now: t0), .taken)
        XCTAssertEqual(guardian.claim(kind: .codex, id: "thread-1", now: Date()), .heldElsewhere)
        XCTAssertEqual(guardian.claim(kind: .claudeCode, id: "thread-1"), .taken, "per agent")
        XCTAssertEqual(guardian.claim(kind: .codex, id: "../x"), .unavailable, "an id that isn't one claims nothing")
        let file = root.appending(path: "claims/codex-thread-1").path
        let attributes = try FileManager.default.attributesOfItem(atPath: file)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(((try FileManager.default.attributesOfItem(atPath: root.appending(path: "claims").path))[.posixPermissions]
                        as? NSNumber)?.intValue, 0o700)
        // A minute later it can be taken again; the sweep drops old ones.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-61)], ofItemAtPath: file)
        XCTAssertEqual(guardian.claim(kind: .codex, id: "thread-1"), .taken)
        // A claims folder that can't be made: no claim, and the caller goes on.
        let blocked = ResumeGuard(home: root, claims: root.appending(path: "claims/codex-thread-1/inside"))
        XCTAssertEqual(blocked.claim(kind: .codex, id: "thread-9"), .unavailable)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-61)], ofItemAtPath: file)
        guardian.sweepClaims()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }

    func testTheNoteScriptOnlyPrints() {
        let script = StartScript(id: "abc123abc123", folder: root)
        let text = script.noteText("Coral: it's gone; $(rm -rf ~)")
        XCTAssertTrue(text.contains(#"printf '%s\n' 'Coral: it'\''s gone; $(rm -rf ~)'"#), text)
        XCTAssertFalse(text.contains("exec"))
        XCTAssertTrue(text.contains("rm -f '\(script.scriptURL.path)'"))
        // Escapes a title could carry never reach the terminal.
        XCTAssertTrue(script.noteText("Coral: \u{1B}]52;c;aGk=\u{07}x\u{9B}2J").contains("'Coral: ]52;c;aGk=x2J'"))
    }

    // MARK: Words

    func testSheetWords() {
        let calendar = Calendar(identifier: .gregorian)
        let line = RestoreAgents.subtitle(restartAt: t0, tabs: 8, projects: 4, now: t0.addingTimeInterval(120),
                                          calendar: calendar)
        XCTAssertTrue(line.hasPrefix("Your Mac restarted at "), line)
        XCTAssertTrue(line.hasSuffix(". 8 tabs in 4 projects."), line)
        XCTAssertEqual(RestoreAgents.subtitle(restartAt: t0, tabs: 1, projects: 1, now: t0.addingTimeInterval(86_400),
                                              calendar: calendar).components(separatedBy: ". ").last,
                       "1 tab in 1 project.")
        XCTAssertEqual(RestoreAgents.countLabel(total: 4, checked: 3), "3 of 4")
        XCTAssertEqual(RestoreAgents.countLabel(total: 2, checked: 2), "2 tabs")
        XCTAssertEqual(RestoreAgents.countLabel(total: 1, checked: 0), "1 tab · skip")

        func row(_ kind: AgentKind, _ status: AgentStatus, name: String, title: String = "x") -> RestoreAgents.TabRow {
            RestoreAgents.TabRow(id: name, title: title, kind: kind, agentName: name, status: status,
                                 since: t0.addingTimeInterval(-540), folderShown: "wt/search-p95")
        }
        XCTAssertEqual(RestoreAgents.projectLine([row(.codex, .done, name: "Codex 3"),
                                                  row(.claudeCode, .needsYou, name: "Claude 1")]),
                       "Claude 1 was waiting for you")
        XCTAssertEqual(RestoreAgents.projectLine([row(.shell, .idle, name: "Terminal", title: "sync worker")]),
                       "Terminal · sync worker")
        XCTAssertEqual(RestoreAgents.detail(row(.shell, .idle, name: "Terminal"), story: nil, cutAt: t0),
                       "Last: reopens in wt/search-p95.")
        let story = SessionStory(about: "Show p95 in the README", last: "Badge done.", lastAt: nil)
        XCTAssertEqual(RestoreAgents.detail(row(.codex, .done, name: "Codex 1"), story: story, cutAt: t0),
                       "About: show p95 in the README. Last: badge done, done 9 min before the restart.")
        XCTAssertEqual(RestoreAgents.detail(row(.codex, .idle, name: "Codex 1"), story: nil, cutAt: t0), "Nothing said yet.")
        XCTAssertEqual(RestoreAgents.shownFolder(NSHomeDirectory() + "/.coral/worktrees/core-api-1a2b3c/search-p95",
                                                 branch: "wt/search-p95"), "wt/search-p95")
        XCTAssertEqual(RestoreAgents.shownFolder("/work/api", project: "/work/api", name: "api"), "api")
        XCTAssertEqual(RestoreAgents.shownFolder("/work/api/server", project: "/work/api", name: "api"), "api/server")
        XCTAssertEqual(RestoreAgents.shownFolder("/work/apis", project: "/work/api", name: "api"), "/work/apis")
    }
}
