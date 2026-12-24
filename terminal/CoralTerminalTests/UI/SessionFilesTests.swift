import CoralHistory
import XCTest
import struct CoralKit.ConversationEntry
@testable import CoralTerminal

/// Session files are found and read from a temp folder with small invented transcripts; never the real home.
final class SessionFilesTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "SessionFilesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func write(_ path: String, _ text: String = "{}\n", modified: Date? = nil) throws -> URL {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    // MARK: Finding files

    /// pi's session by its id: in its folder's own sessions folder (pi's name for it), else in any.
    /// pi kept elsewhere: `PI_CODING_AGENT_SESSION_DIR` or a settings `sessionDir` hold the files right inside (seen
    /// with pi 1.10); `PI_CODING_AGENT_DIR` moves the folder-per-folder layout.
    func testPiSessionsInTheFoldersPiWasToldToUse() throws {
        let id = "01a27988-e72e-7261-b6e5-64fb6bb042ab"
        let custom = try write("custom/2026-12-15T11-49-04-943Z_\(id).jsonl")
        XCTAssertEqual(SessionFiles(home: home, piEnvironment: ["PI_CODING_AGENT_SESSION_DIR": home.appending(path: "custom").path])
            .file(kind: .pi, id: id, folder: "/Users/x/app")?.path, custom.path)
        XCTAssertNil(SessionFiles(home: home, piEnvironment: [:]).file(kind: .pi, id: id, folder: "/Users/x/app"))
        let other = "01a27988-e81f-7017-aada-38ab325a99ed"
        let agent = home.appending(path: "pi-agent")
        try write("pi-agent/settings.json", #"{"sessionDir":"\#(home.appending(path: "fromsettings").path)"}"#)
        let fromSettings = try write("fromsettings/2026-12-15T11-49-05-184Z_\(other).jsonl")
        XCTAssertEqual(SessionFiles(home: home, piEnvironment: ["PI_CODING_AGENT_DIR": agent.path])
            .file(kind: .pi, id: other, folder: "/Users/x/app")?.path, fromSettings.path)
        let project = home.appending(path: "proj")
        try write("proj/.pi/settings.json", #"{"sessionDir":".sessions"}"#)
        let relative = try write("proj/.sessions/2026-12-15T12-00-00-000Z_p3.jsonl")
        XCTAssertEqual(SessionFiles(home: home, piEnvironment: [:]).file(kind: .pi, id: "p3", folder: project.path)?.path,
                       relative.path, "a project's sessionDir, relative to its folder")
        let moved = try write("pi-agent/sessions/--Users-x-app--/2026-12-15T12-00-00-000Z_p4.jsonl")
        XCTAssertEqual(SessionFiles(home: home, piEnvironment: ["PI_CODING_AGENT_DIR": agent.path])
            .file(kind: .pi, id: "p4", folder: "/Users/x/app")?.path, moved.path)
    }

    func testPiSessionByIDInItsFolderFirst() throws {
        let id = "0193a2b4-c0de-7000-8000-000000000001"
        XCTAssertEqual(SessionFiles.piFolderName("/Users/x/my:app"), "--Users-x-my-app--")
        XCTAssertNil(SessionFiles.piFolderName("relative"))
        let own = try write(".pi/agent/sessions/--Users-x-app--/2026-12-15T09-50-08-056Z_\(id).jsonl")
        try write(".pi/agent/sessions/--Users-x-other--/2026-12-15T09-00-00-000Z_\(id).jsonl")
        try write(".pi/agent/sessions/--Users-x-app--/2026-12-15T09-00-00-000Z_other.jsonl")
        let files = SessionFiles(home: home, piEnvironment: [:])
        XCTAssertEqual(files.file(kind: .pi, id: id, folder: "/Users/x/app")?.lastPathComponent, own.lastPathComponent)
        XCTAssertNotNil(files.file(kind: .pi, id: id, folder: "/elsewhere"), "found in any folder")
        XCTAssertNil(files.file(kind: .pi, id: "missing", folder: "/Users/x/app"))
        XCTAssertNil(files.file(kind: .pi, id: "../x", folder: "/Users/x/app"), "an id that isn't one")
    }

    func testClaudeNewestFirstSkipsSubagentsAndOtherFiles() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let old = try write(".claude/projects/-a/old.jsonl", modified: base)
        let new = try write(".claude/projects/-b/new.jsonl", modified: base + 60)
        try write(".claude/projects/-b/new/subagents/agent-x.jsonl", modified: base + 120)
        try write(".claude/projects/-b/notes.txt", modified: base + 120)
        try write(".claude/projects/stray.jsonl", modified: base + 120)
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.newestClaude(5).map(\.lastPathComponent), [new, old].map(\.lastPathComponent))
        XCTAssertEqual(files.newestClaude(1).map(\.lastPathComponent), ["new.jsonl"])
        XCTAssertEqual(files.newestClaude(0), [])
    }

    func testCodexWalksNewestDaysFirstAndStops() throws {
        try write(".codex/sessions/2025/12/31/rollout-2025-12-31T23-00-00-a.jsonl")
        try write(".codex/sessions/2026/01/02/rollout-2026-01-02T08-00-00-b.jsonl")
        try write(".codex/sessions/2026/01/02/rollout-2026-01-02T09-30-00-c.jsonl")
        try write(".codex/sessions/2026/01/02/other.jsonl")
        try write(".codex/sessions/2026/notes/rollout-x.jsonl")
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.newestCodex(2).map(\.lastPathComponent),
                       ["rollout-2026-01-02T09-30-00-c.jsonl", "rollout-2026-01-02T08-00-00-b.jsonl"])
        XCTAssertEqual(files.newestCodex(9).count, 3)
        XCTAssertEqual(files.newestCodex(9).last?.lastPathComponent, "rollout-2025-12-31T23-00-00-a.jsonl")
    }

    func testMissingRootsFindNothing() {
        let files = SessionFiles(home: home.appending(path: "nobody"))
        XCTAssertEqual(files.newestClaude(3), [])
        XCTAssertEqual(files.newestCodex(3), [])
    }

    func testSampleTabsMapInOrderPerAgent() {
        let c = (0..<2).map { URL(fileURLWithPath: "/c\($0).jsonl") }
        let x = [URL(fileURLWithPath: "/x0.jsonl")]
        let tabs: [(id: String, kind: AgentKind)] = [
            ("a", .claudeCode), ("s", .shell), ("b", .codex), ("c", .claudeCode), ("d", .codex), ("e", .claudeCode),
            ("f", .copilot),
        ]
        let map = SessionFiles.assign(tabs, claude: c, codex: x)
        XCTAssertEqual(map["a"], c[0])
        XCTAssertEqual(map["c"], c[1])
        XCTAssertNil(map["e"])
        XCTAssertEqual(map["b"], x[0])
        XCTAssertNil(map["d"])
        XCTAssertNil(map["s"])
        XCTAssertNil(map["f"])
    }

    // MARK: Reading a session

    private func json(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }

    private func claudeTurn(_ prompt: String, _ reply: String, minute: Int = 0) -> String {
        let ts = String(format: "2026-10-07T14:%02d:00.000Z", minute)
        let te = String(format: "2026-10-07T14:%02d:30.000Z", minute)
        return [
            #"{"type":"user","timestamp":"\#(ts)","message":{"role":"user","content":\#(json(prompt))}}"#,
            #"{"type":"assistant","timestamp":"\#(te)","message":{"id":"m\#(minute)","model":"claude-opus-4-8","content":[{"type":"text","text":\#(json(reply))}],"usage":{"output_tokens":1}}}"#,
        ].joined(separator: "\n")
    }

    @MainActor
    private func waitLoaded(_ session: ChatSession, timeout: TimeInterval = 5) async {
        let end = Date() + timeout
        while session.state == .loading, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor
    func testSessionReadsAnInventedTranscript() async throws {
        let url = try write("t/one.jsonl", claudeTurn("Make it fast", "Done. | a | b |\n\nAll good.") + "\n")
        let session = ChatSession(tabID: "t1")
        session.setFile(url)
        await waitLoaded(session)
        XCTAssertEqual(session.state, .loaded)
        XCTAssertEqual(session.items.first?.entry.kind, .prompt)
        XCTAssertEqual(session.items.first?.entry.text, "Make it fast")
        XCTAssertTrue(session.items.contains { $0.entry.kind == .reply })
    }

    @MainActor
    func testMissingEmptyAndUnknownFilesShowTheEmptyState() async throws {
        for url in [home.appending(path: "gone.jsonl"), try write("t/empty.jsonl", ""),
                    try write("t/junk.jsonl", "not json at all\n\u{0}\u{1}\n")] {
            let session = ChatSession(tabID: url.lastPathComponent)
            session.setFile(url)
            await waitLoaded(session)
            XCTAssertEqual(session.state, .empty, url.lastPathComponent)
            XCTAssertTrue(session.items.isEmpty)
        }
        let none = ChatSession(tabID: "none")
        none.setFile(nil)
        XCTAssertEqual(none.state, .empty)
    }

    @MainActor
    func testALateReadForAnEarlierFileNeverLands() async throws {
        let first = try write("t/first.jsonl", claudeTurn("first prompt", "first reply") + "\n")
        let second = try write("t/second.jsonl", claudeTurn("second prompt", "second reply") + "\n")
        let session = ChatSession(tabID: "t")
        session.setFile(first)
        session.setFile(second)
        await waitLoaded(session)
        // lint: allow sleep-then-assert: proves a stale load doesn't replace the file, which only waiting can show
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.file, second)
        XCTAssertEqual(session.items.first?.entry.text, "second prompt")
        XCTAssertFalse(session.items.contains { $0.entry.text.contains("first") })
    }

    @MainActor
    func testRefreshAppendsAndCountsNewEntries() async throws {
        let url = try write("t/live.jsonl", claudeTurn("one", "reply one", minute: 0) + "\n")
        let session = ChatSession(tabID: "t")
        session.setFile(url)
        await waitLoaded(session)
        let before = session.items.count
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((claudeTurn("two", "reply two", minute: 5) + "\n").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date() + 5], ofItemAtPath: url.path)
        await session.refreshIfChanged()
        let end = Date() + 5
        while session.items.count == before, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(session.items.count, before)
        XCTAssertGreaterThan(session.appended, 0)
        XCTAssertEqual(session.change, .updated)
        XCTAssertTrue(session.items.contains { $0.entry.text == "two" })
    }

    // MARK: Live tabs (T5.1)

    private let claudeID = "6f1c0a52-8d3e-4b7a-9c21-1e2f3a4b5c6d"
    private let codexID = "019a2b3c-4d5e-7f60-8a9b-0c1d2e3f4a5b"

    func testClaudeFileByID() throws {
        let file = try write(".claude/projects/-Users-x-app/\(claudeID).jsonl")
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.claudeFile(id: claudeID)?.standardizedFileURL, file.standardizedFileURL)
        XCTAssertNil(files.claudeFile(id: "other"))
    }

    func testClaudeFileIgnoresFoldersSubagentsAndBadIDs() throws {
        try FileManager.default.createDirectory(at: home.appending(path: ".claude/projects/p/\(claudeID).jsonl"),
                                                withIntermediateDirectories: true)
        try write(".claude/projects/p/other/subagents/\(claudeID).jsonl")
        try write(".claude/projects/\(claudeID).jsonl")
        try write(".claude/a.jsonl")
        let files = SessionFiles(home: home)
        XCTAssertNil(files.claudeFile(id: claudeID))
        XCTAssertNil(files.claudeFile(id: "../a"))
        XCTAssertNil(files.claudeFile(id: "p/other"))
        XCTAssertNil(files.claudeFile(id: ".."))
        XCTAssertNil(files.claudeFile(id: ""))
    }

    func testCodexFileByID() throws {
        let file = try write(".codex/sessions/2026/10/28/rollout-2026-10-28T10-00-00-\(codexID).jsonl")
        try write(".codex/sessions/2026/10/27/rollout-2026-10-27T10-00-00-x\(codexID).jsonl")
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.codexFile(id: codexID)?.standardizedFileURL, file.standardizedFileURL)
        XCTAssertNil(files.codexFile(id: "nope"))
        XCTAssertNil(files.codexFile(id: "../\(codexID)"))
    }

    func testClaudeProjectFolderName() {
        XCTAssertEqual(SessionFiles.claudeProject("/Users/x/my.app"), "-Users-x-my-app")
        XCTAssertEqual(SessionFiles.claudeProject("/tmp/a_b c"), "-tmp-a-b-c")
    }

    func testClaudeFileLooksInItsOwnFolderFirst() throws {
        let own = try write(".claude/projects/-Users-x-my-app/\(claudeID).jsonl")
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.claudeFile(id: claudeID, folder: "/Users/x/my.app", scan: false)?.standardizedFileURL,
                       own.standardizedFileURL, "found with no scan")
        try FileManager.default.removeItem(at: own)
        let elsewhere = try write(".claude/projects/-private-Users-x-my-app/\(claudeID).jsonl")
        XCTAssertNil(files.claudeFile(id: claudeID, folder: "/Users/x/my.app", scan: false))
        XCTAssertEqual(files.claudeFile(id: claudeID, folder: "/Users/x/my.app")?.standardizedFileURL,
                       elsewhere.standardizedFileURL, "the scan still finds it")
    }

    func testCodexRepeatedLooksCheckOnlyTheNewestDays() throws {
        for day in 24...28 { try write(".codex/sessions/2026/10/\(day)/rollout-2026-10-\(day)T10-00-00-other\(day).jsonl") }
        let file = try write(".codex/sessions/2026/10/23/rollout-2026-10-23T10-00-00-\(codexID).jsonl")
        let files = SessionFiles(home: home)
        XCTAssertEqual(files.codexFile(id: codexID)?.standardizedFileURL, file.standardizedFileURL)
        XCTAssertNil(files.codexFile(id: codexID, days: 2))
        let lookup = LiveLookup(files: files, kind: .codex, id: codexID, folder: nil)
        XCTAssertNotNil(lookup.find(), "the first look walks back far")
        XCTAssertNil(lookup.find(), "later looks check the newest 2 day folders")
    }

    func testClaudeScansAtMostEvery20Seconds() throws {
        let files = SessionFiles(home: home)
        let lookup = LiveLookup(files: files, kind: .claudeCode, id: claudeID, folder: "/Users/x/app")
        let start = Date()
        XCTAssertNil(lookup.find(now: start))
        try write(".claude/projects/-elsewhere/\(claudeID).jsonl")
        XCTAssertNil(lookup.find(now: start + 5), "no scan yet")
        XCTAssertNotNil(lookup.find(now: start + 20))
        let lookup2 = LiveLookup(files: files, kind: .claudeCode, id: claudeID, folder: "/Users/x/app")
        XCTAssertNotNil(lookup2.find(now: start), "a new lookup scans at once")
    }

    func testCodexFileNeedsTheDashBeforeTheID() throws {
        try write(".codex/sessions/2026/10/28/rollout-2026-10-28T10-00-00-x\(codexID).jsonl")
        XCTAssertNil(SessionFiles(home: home).codexFile(id: codexID))
    }

    @MainActor
    private func until(_ timeout: TimeInterval = 5, _ done: () -> Bool) async {
        let end = Date() + timeout
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor
    private func liveStore(_ live: [String: (kind: AgentKind, sessionID: String?)], key: String? = "s1",
                           realSessions: Bool = true) -> ChatStore {
        let store = ChatStore(files: SessionFiles(home: home), realSessions: realSessions)
        store.liveTab = { live[$0].map { ($0.kind, $0.sessionID, "/Users/x/app", key) } }
        return store
    }

    private func tab(_ id: String, kind: AgentKind) -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: id, kind: kind, agentName: "Claude 4", model: nil,
                branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
    }

    @MainActor
    func testALiveTabNeverGetsASampleFile() async throws {
        try write(".claude/projects/-a/sample.jsonl", claudeTurn("sample", "sample reply") + "\n")
        try write(".codex/sessions/2026/10/28/rollout-2026-10-28T10-00-00-sample.jsonl", "{}\n")
        let store = liveStore(["live": (.claudeCode, claudeID), "codex": (.codex, nil)])
        let tabs = [tab("live", kind: .claudeCode), tab("codex", kind: .codex), tab("sample", kind: .claudeCode)]
        let live = store.session(for: tabs[0], in: tabs)
        let codex = store.session(for: tabs[1], in: tabs)
        let sample = store.session(for: tabs[2], in: tabs)
        await until { sample.state != .loading && live.state != .loading && codex.state != .loading }
        // lint: allow sleep-then-assert: proves the sample file isn't replaced later, which only waiting can show
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(sample.file?.lastPathComponent, "sample.jsonl", "a sample tab still reads a sample file")
        for session in [live, codex] {
            XCTAssertNil(session.file, session.tabID)
            XCTAssertEqual(session.state, .empty, session.tabID)
            XCTAssertTrue(session.live)
        }
        // Claude Code writes its file at the first message, in the folder named after where it runs: the next
        // refresh finds it.
        let file = try write(".claude/projects/-Users-x-app/\(claudeID).jsonl", claudeTurn("hello", "hi") + "\n")
        await live.refreshIfChanged()
        await until { live.state == .loaded }
        XCTAssertEqual(live.file?.lastPathComponent, file.lastPathComponent)
    }

    @MainActor
    func testSampleTabsReadMadeUpChatsNeverTheUsersSessions() async throws {
        try write(".claude/projects/-a/private.jsonl", claudeTurn("private", "private reply") + "\n")
        try write(".codex/sessions/2026/10/28/rollout-2026-10-28T10-00-00-private.jsonl",
                  claudeTurn("private", "private reply") + "\n")
        let store = liveStore([:], realSessions: false)
        let tabs = [tab("claude-1", kind: .claudeCode), tab("codex-1", kind: .codex), tab("new", kind: .claudeCode)]
        let sessions = tabs.map { store.session(for: $0, in: tabs) }
        await until { sessions.allSatisfy { $0.state != .loading } }
        XCTAssertEqual(sessions[0].file?.lastPathComponent, "claude-1.jsonl")
        XCTAssertEqual(sessions[1].file?.lastPathComponent, "codex-1.jsonl")
        XCTAssertNil(sessions[2].file, "an agent added to a sample project has no chat")
        XCTAssertEqual(sessions[2].state, .empty)
        for session in sessions.prefix(2) {
            let path = try XCTUnwrap(session.file).path
            XCTAssertTrue(path.hasPrefix(FileManager.default.temporaryDirectory.path))
            XCTAssertFalse(path.hasPrefix(home.path))
            XCTAssertEqual(session.state, .loaded)
        }
        // Closing an opened file goes back to the made-up chat, not to a scan of the user's sessions.
        let other = try write(".claude/projects/-b/other.jsonl", claudeTurn("other", "reply") + "\n")
        store.open(other, for: tabs[0])
        store.closeOverride(for: "claude-1")
        XCTAssertEqual(sessions[0].file?.lastPathComponent, "claude-1.jsonl")
    }

    func testEverySampleAgentHasAChatThatReads() throws {
        let agents = SampleWorkspace(busy: false).snapshot().tabs.filter { $0.kind == .claudeCode || $0.kind == .codex }
        XCTAssertFalse(agents.isEmpty)
        for tab in agents {
            let url = try XCTUnwrap(SampleChats.file(for: tab.id), tab.id)
            let page = try XCTUnwrap(ChatSession.read(url.path, before: nil, working: false).page, tab.id)
            XCTAssertEqual(page.items.filter { $0.entry.kind == .prompt || $0.entry.kind == .reply }.count,
                           SampleChats.conversations[tab.id]?.count, tab.id)
        }
        for line in SampleChats.conversations.values.flatMap({ $0 }) {
            XCTAssertFalse(line.text.contains("\u{2014}") || line.text.contains("\u{2013}"), line.text)
        }
    }

    // MARK: Queued messages

    private func queueOp(_ op: String, _ content: String, reason: String? = nil, second: Int) -> String {
        let r = reason.map { #","reason":"\#($0)""# } ?? ""
        return #"{"type":"queue-operation","operation":"\#(op)","timestamp":"2026-10-07T14:00:\#(String(format: "%02d", second)).000Z","content":\#(json(content))\#(r)}"#
    }

    private func absorbed(_ prompt: String, human: Bool = true, second: Int) -> String {
        let kind = human ? "human" : "agent"
        return #"{"type":"attachment","timestamp":"2026-10-07T14:00:\#(String(format: "%02d", second)).000Z","attachment":{"type":"queued_command","prompt":\#(json(prompt)),"commandMode":"prompt","origin":{"kind":"\#(kind)"}}}"#
    }

    func testAMessageReadMidTurnShowsAsTheUsersAndNotQueued() throws {
        let file = try write(".claude/projects/-a/q.jsonl", [
            claudeTurn("first", "working on it"),
            queueOp("enqueue", "also add docs", second: 40),
            queueOp("remove", "also add docs", reason: "absorbed_mid_turn", second: 45),
            absorbed("also add docs", second: 45),
            absorbed("<task-notification>done</task-notification>", human: false, second: 46),
        ].joined(separator: "\n") + "\n")
        let page = try XCTUnwrap(ChatSession.read(file.path, before: nil, working: true).page)
        XCTAssertEqual(page.items.filter { $0.entry.kind == .prompt }.map(\.entry.text), ["first", "also add docs"])
        XCTAssertEqual(page.queued, [])
    }

    func testTheQueueFollowsEnqueueDequeueRemoveAndPopAll() throws {
        func queued(_ lines: [String]) throws -> [String] {
            let file = try write(".claude/projects/-a/q\(UUID().uuidString).jsonl",
                                 ([claudeTurn("first", "working")] + lines).joined(separator: "\n") + "\n")
            return try XCTUnwrap(ChatSession.read(file.path, before: nil, working: true).page).queued
        }
        XCTAssertEqual(try queued([queueOp("enqueue", "one", second: 40), queueOp("enqueue", "two", second: 41)]),
                       ["one", "two"])
        XCTAssertEqual(try queued([queueOp("enqueue", "one", second: 40), queueOp("dequeue", "", second: 41)]), [])
        XCTAssertEqual(try queued([queueOp("enqueue", "one", second: 40), queueOp("enqueue", "two", second: 41),
                                   queueOp("remove", "two", reason: "absorbed_mid_turn", second: 42)]), ["one"])
        XCTAssertEqual(try queued([queueOp("enqueue", "one", second: 40), queueOp("popAll", "", second: 41)]), [])
        // A dequeue takes the prompt that follows it, not just the oldest.
        let next = #"{"type":"user","timestamp":"2026-10-07T14:00:43.000Z","message":{"role":"user","content":"two"}}"#
        XCTAssertEqual(try queued([queueOp("enqueue", "one", second: 40), queueOp("enqueue", "two", second: 41),
                                   queueOp("dequeue", "", second: 42), next]), ["one"])
        XCTAssertEqual(try queued([queueOp("enqueue", "<agent-message>hi</agent-message>", second: 40)]), [],
                       "the agent's own messages aren't the user's queue")
    }

    func testAChatSendWaitsUntilTheFileHasIt() {
        let sentAt = Date()
        let sent = [(id: UUID(), text: "fix it", at: sentAt), (id: UUID(), text: "and docs", at: sentAt)]
        func prompt(_ text: String, at: Date) -> ChatItem {
            ChatItem(CoralKit.ConversationEntry(id: UUID().uuidString, kind: .prompt, at: at, text: text))
        }
        XCTAssertEqual(ChatSession.unseen(sent, items: [], fileQueued: []).map(\.text), ["fix it", "and docs"])
        XCTAssertEqual(ChatSession.unseen(sent, items: [prompt("fix it", at: sentAt + 1)], fileQueued: []).map(\.text),
                       ["and docs"], "in the conversation now")
        XCTAssertEqual(ChatSession.unseen(sent, items: [prompt("fix it", at: sentAt - 60)], fileQueued: []).count, 2,
                       "an older message with the same words isn't this one")
        XCTAssertEqual(ChatSession.unseen(sent, items: [], fileQueued: ["and docs"]).map(\.text), ["fix it"],
                       "the file's queue shows it")
        XCTAssertEqual(ChatSession.unseen(sent, items: [], fileQueued: [], now: sentAt + ChatSession.sentLimit + 1).count, 0)
    }

    func testAChatSendWithImagesIsFoundBehindItsPlaceholders() {
        // Sent with two images (T5.7): the file has the agent's placeholders in front of the words.
        let sentAt = Date()
        let sent = [(id: UUID(), text: "and in dark mode", at: sentAt)]
        func prompt(_ text: String) -> ChatItem {
            ChatItem(CoralKit.ConversationEntry(id: UUID().uuidString, kind: .prompt, at: sentAt + 1, text: text))
        }
        XCTAssertEqual(ChatSession.unseen(sent, items: [prompt("[Image #3] [Image #4] and in dark mode")], fileQueued: []).count, 0)
        XCTAssertEqual(ChatSession.unseen(sent, items: [prompt("[Image #3]and in dark mode")], fileQueued: []).count, 0)
        XCTAssertEqual(ChatSession.unseen(sent, items: [], fileQueued: ["[Image #3] and in dark mode"]).count, 0,
                       "in Claude Code's own queue too")
        XCTAssertEqual(ChatSession.unseen(sent, items: [prompt("[Image #3] and in light mode")], fileQueued: []).count, 1)
        XCTAssertEqual(ChatSession.withoutPlaceholders("[Image #3] [Image #12] hi [Image #] [Image #07]"), "hi [Image #] [Image #07]")
        XCTAssertEqual(ChatSession.withoutPlaceholders("no images"), "no images")
    }

    @MainActor
    func testOnlyASendWhileWorkingWaitsAsQueued() {
        let session = ChatSession(tabID: "t")
        session.showEnd(sent: "hello")
        XCTAssertTrue(session.queued.isEmpty, "an idle agent reads it at once")
        session.setWorking(true)
        session.showEnd(sent: "/clear")
        XCTAssertTrue(session.queued.isEmpty, "a command may never show as a prompt")
        session.showEnd(sent: "also docs")
        XCTAssertEqual(session.queued.map(\.text), ["also docs"])
        session.setFile(nil)
        XCTAssertTrue(session.queued.isEmpty, "another conversation starts with nothing waiting")
    }

    /// A prompt line as Claude Code writes it, at `at`.
    private func promptLine(_ text: String, id: String, at: Date) -> String {
        let stamp = at.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return #"{"type":"user","uuid":"\#(id)","timestamp":"\#(stamp)","message":{"role":"user","content":"\#(text)"}}"#
    }

    @MainActor
    private func until(_ what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    @MainActor
    func testASendToAnAgentAtRestShowsAtOnceAndTheFilesCopyTakesItsPlace() async throws {
        let old = Date().addingTimeInterval(-600)
        let file = try write("fresh.jsonl", promptLine("commit", id: "u1", at: old) + "\n")
        let session = ChatSession(tabID: "t")
        session.setFile(file, working: false)
        try await until("read") { session.state == .loaded }
        let id = session.sending("commit\n")
        XCTAssertEqual(session.fresh.map(\.entry.text), ["commit"], "shows the moment it is sent")
        XCTAssertTrue(session.awaiting)
        XCTAssertEqual(session.items.count, 1, "never among the file's entries")
        session.sendArrived(id)
        // An older message with the same words isn't it.
        session.reload()
        // lint: allow sleep-then-assert: nothing may change, so there is nothing to poll for
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(session.fresh.count, 1)
        // The file is followed: no check asks for this read.
        let follow = Task { await session.followChanges() }
        defer { follow.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((promptLine("commit", id: "u2", at: Date()) + "\n").utf8))
        try handle.close()
        try await until("the file has it") { session.items.count == 2 }
        XCTAssertTrue(session.fresh.isEmpty)
        XCTAssertEqual(session.freshTakenBy, [try XCTUnwrap(session.items.last?.id)])
    }

    @MainActor
    func testASendThatDidNotGoInStopsShowingWithThoseBehindIt() {
        let session = ChatSession(tabID: "t")
        XCTAssertNil(session.sending("/clear"), "a command may never show as a prompt")
        XCTAssertTrue(session.fresh.isEmpty)
        let first = session.sending("one")
        session.sendArrived(first)
        let second = session.sending("two")
        _ = session.sending("three")
        XCTAssertEqual(session.fresh.map(\.entry.text), ["one", "two", "three"])
        session.sendFailed(second, behind: true)
        XCTAssertEqual(session.fresh.map(\.entry.text), ["one"], "the one that went in stays")
        XCTAssertFalse(session.awaiting)
        session.setWorking(true)
        let queued = session.sending("four")
        XCTAssertEqual(session.queued.map(\.text), ["four"], "a working agent's waits as queued")
        session.sendFailed(queued, behind: false)
        XCTAssertTrue(session.queued.isEmpty)
    }

    @MainActor
    func testAFirstMessageStaysWhileTheAgentsFileIsFound() throws {
        let session = ChatSession(tabID: "t")
        session.setFile(nil)
        _ = session.sending("hello")
        session.setFile(try write("found.jsonl", ""))
        XCTAssertEqual(session.fresh.count, 1, "the file it made the agent write")
        session.setFile(try write("cleared.jsonl", ""))
        XCTAssertTrue(session.fresh.isEmpty, "another conversation")
    }

    func testAFreshMessageTheAgentQueuedShowsInTheQueue() {
        let at = Date()
        let fresh = [ChatItem(CoralKit.ConversationEntry(id: "f", kind: .prompt, at: at, text: "go on"))]
        XCTAssertEqual(ChatSession.stillFresh(fresh, items: []).left, fresh)
        // An agent that writes no times: only a prompt that wasn't there before is it.
        let undated = [ChatItem(CoralKit.ConversationEntry(id: "p", kind: .prompt, at: nil, text: "go on"))]
        XCTAssertEqual(ChatSession.stillFresh(fresh, items: undated, before: ["p"]).left, fresh)
        XCTAssertEqual(ChatSession.stillFresh(fresh, items: undated).takenBy, ["p"])
        XCTAssertTrue(ChatSession.stillFresh(fresh, items: [], fileQueued: ["go on"]).left.isEmpty)
        XCTAssertTrue(ChatSession.stillFresh(fresh, items: [], now: at + ChatSession.sentLimit + 1).left.isEmpty)
    }

    @MainActor
    func testChatDrawsTheNewestAndShowsEarlierInSteps() async throws {
        let start = Date().addingTimeInterval(-9000)
        let lines = (0..<130).map { promptLine("m\($0)", id: "u\($0)", at: start + Double($0)) }
        let file = try write("long.jsonl", lines.joined(separator: "\n") + "\n")
        let session = ChatSession(tabID: "t")
        session.setFile(file, working: false)
        try await until("read") { session.state == .loaded }
        XCTAssertEqual(session.items.count, 130)
        XCTAssertEqual(session.drawn.map(\.entry.text), (100..<130).map { "m\($0)" })
        XCTAssertTrue(session.hasEarlier)
        XCTAssertFalse(session.hasOlder, "all of it is read")
        let anchor = try XCTUnwrap(session.drawn.first?.id)
        session.showEarlier()
        XCTAssertEqual(session.drawn.count, 90)
        XCTAssertEqual(session.change, .prepended(anchor: anchor))
        session.showEarlier()
        XCTAssertEqual(session.drawn.count, 130)
        XCTAssertFalse(session.hasEarlier)
        session.drawNewest()
        XCTAssertEqual(session.drawn.count, 30, "Chat was left")
        let early = session.items[40].id
        session.reveal(early)
        XCTAssertTrue(session.drawn.contains { $0.id == early }, "what is brought into view is drawn")
        _ = session.sending("next")
        XCTAssertEqual(session.drawn.count, 95, "a few more don't matter")
        session.showEarlier()
        _ = session.sending("and next")
        XCTAssertEqual(session.drawn.count, 30, "the reader goes to the end")
    }

    @MainActor
    func testASendShowsThinkingUntilTheAgentWorks() {
        let session = ChatSession(tabID: "t")
        XCTAssertFalse(session.awaiting)
        session.showEnd()
        XCTAssertTrue(session.awaiting)
        XCTAssertEqual(session.endRequests, 1)
        session.setWorking(true)
        XCTAssertFalse(session.awaiting, "the working line takes over")
    }

    @MainActor
    func testReportedSessionsSwitchFilesAndBadIDsAreIgnored() async throws {
        let first = try write(".codex/sessions/2026/10/28/rollout-2026-10-28T10-00-00-\(codexID).jsonl",
                              claudeTurn("one", "reply") + "\n")
        let secondID = "019a2b3c-0000-7f60-8a9b-0c1d2e3f4a5b"
        let second = try write(".codex/sessions/2026/10/28/rollout-2026-10-28T11-00-00-\(secondID).jsonl",
                               claudeTurn("two", "reply") + "\n")
        let store = liveStore(["c": (.codex, nil)])
        let c = tab("c", kind: .codex)
        let session = store.session(for: c, in: [c])
        await until { session.state != .loading }
        XCTAssertNil(session.file)
        store.setAgentSession(codexID, for: "c")
        await until { session.file != nil }
        XCTAssertEqual(session.file?.lastPathComponent, first.lastPathComponent)
        store.setAgentSession(secondID, for: "c")
        await until { session.file?.lastPathComponent == second.lastPathComponent }
        XCTAssertEqual(session.file?.lastPathComponent, second.lastPathComponent)
        store.setAgentSession("../\(codexID)", for: "c")
        // lint: allow sleep-then-assert: proves a bad id changes nothing, which only waiting can show
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.reported["c"]?.id, secondID)
        XCTAssertEqual(session.file?.lastPathComponent, second.lastPathComponent)
    }

    @MainActor
    func testAReportFromAnEarlierLaunchIsDropped() async throws {
        let oldID = "11111111-2222-3333-4444-555555555555"
        try write(".claude/projects/-Users-x-app/\(oldID).jsonl", claudeTurn("old", "reply") + "\n")
        let own = try write(".claude/projects/-Users-x-app/\(claudeID).jsonl", claudeTurn("new", "reply") + "\n")
        var key = "first"
        let id = claudeID
        let store = ChatStore(files: SessionFiles(home: home))
        store.liveTab = { _ in (.claudeCode, id, "/Users/x/app", key) }
        store.setAgentSession(oldID, for: "t")
        XCTAssertEqual(store.sessionID(for: "t", (.claudeCode, claudeID, "/Users/x/app", "first")), oldID)
        // Try again: a new launch key. The old report is not used, the launch's own id is.
        key = "second"
        XCTAssertEqual(store.sessionID(for: "t", (.claudeCode, claudeID, "/Users/x/app", key)), claudeID)
        XCTAssertNil(store.reported["t"])
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.file != nil }
        XCTAssertEqual(session.file?.lastPathComponent, own.lastPathComponent)
    }

    /// A session read before the tab's agent link came up (not live then) follows the agent once the link comes.
    @MainActor
    func testATabReadBeforeItsLinkFollowsItsAgentOnceLinked() async throws {
        let own = try write(".claude/projects/-Users-x-app/\(claudeID).jsonl", claudeTurn("hello", "reply") + "\n")
        var linked = false
        let id = claudeID
        let store = ChatStore(files: SessionFiles(home: home), realSessions: false)
        store.liveTab = { _ in linked ? (.claudeCode, id, "/Users/x/app", "s1") : nil }
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertFalse(session.live)
        linked = true
        store.linksChanged()
        XCTAssertTrue(session.live)
        await until { session.file != nil }
        XCTAssertEqual(session.file?.lastPathComponent, own.lastPathComponent)
    }

    /// The header's model comes from the live tab's own file, whether or not Chat shows, and follows a switch.
    @MainActor
    func testALiveTabsModelComesFromItsFile() async throws {
        func reply(_ model: String) -> String {
            #"{"type":"assistant","message":{"model":"\#(model)","content":[]},"effort":"medium"}"# + "\n"
        }
        let path = ".claude/projects/-Users-x-app/\(claudeID).jsonl"
        let file = try write(path, reply("claude-opus-5-6"))
        let store = liveStore(["t": (.claudeCode, claudeID)])
        var heard: [SessionModel] = []
        store.modelRead = { tab, model in if tab == "t" { heard.append(model) } }
        store.checkModel("other")
        store.checkModel("t")
        await until { !heard.isEmpty }
        XCTAssertEqual(heard, [SessionModel(name: "Opus 5.6", effort: "medium")])
        try write(path, reply("claude-opus-5-6") + reply("claude-fable-5-2"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        store.checkModel("t")
        await until { heard.count > 1 }
        XCTAssertEqual(heard.last?.name, "Fable 5.2")
    }

    /// The kinds Chat doesn't follow live show their model too.
    @MainActor
    func testAntigravitysModelIsRead() async throws {
        try write(".gemini/antigravity-cli/brain/\(claudeID)/.system_generated/logs/transcript_full.jsonl",
                  #"{"type":"PLANNER_RESPONSE","source":"MODEL","model":"gemini-4-carbon-medium"}"# + "\n")
        let store = liveStore(["t": (.antigravity, claudeID)])
        var heard: SessionModel?
        store.modelRead = { heard = $1 }
        store.checkModel("t")
        await until { heard != nil }
        XCTAssertEqual(heard, SessionModel(name: "Gemini 4 Carbon", effort: "medium"))
    }

    // MARK: Starting (T5.16)

    @MainActor
    private func startedStore(task: String?, showing: @escaping () -> Bool, at: Date = Date()) -> ChatStore {
        let store = liveStore(["t": (.claudeCode, claudeID)])
        store.startTask = { _ in task }
        store.agentShowing = { _ in showing() }
        store.launchChanged("t", now: at)
        return store
    }

    @MainActor
    func testAStartedTabShowsItsTaskUntilItsFileTakesOver() async throws {
        var showing = false
        let store = startedStore(task: "  Add a retry to the upload queue\n", showing: { showing })
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertEqual(session.state, .empty, "no file yet")
        XCTAssertEqual(session.startTask?.entry.text, "Add a retry to the upload queue")
        XCTAssertEqual(session.startTask?.entry.kind, .prompt)
        XCTAssertTrue(session.agentStarting)
        showing = true
        session.checkStarting()
        XCTAssertFalse(session.agentStarting, "the agent drew its screen")
        XCTAssertNotNil(session.startTask, "the task stays until the file has it")

        try write(".claude/projects/-Users-x-app/\(claudeID).jsonl",
                  claudeTurn("Add a retry to the upload queue", "On it.") + "\n")
        await session.refreshIfChanged()
        await until { session.state == .loaded }
        XCTAssertNil(session.startTask)
        let prompt = try XCTUnwrap(session.items.first { $0.entry.kind == .prompt })
        XCTAssertEqual(session.startTaskTakenBy, prompt.id, "the file's copy takes the task's place")
        XCTAssertEqual(session.change, .reset, "a first page starts at the end")
    }

    @MainActor
    func testAFileThatStartsElsewhereReplacesTheTask() async throws {
        let store = startedStore(task: "Add a retry", showing: { true })
        try write(".claude/projects/-Users-x-app/\(claudeID).jsonl", claudeTurn("Something else", "Sure.") + "\n")
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state == .loaded }
        XCTAssertNil(session.startTask)
        XCTAssertNil(session.startTaskTakenBy)
        XCTAssertEqual(session.change, .reset)
    }

    @MainActor
    func testANoTaskStartSaysStartingUntilTheAgentDraws() async throws {
        let started = Date()
        let store = startedStore(task: "", showing: { false }, at: started)
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertNil(session.startTask)
        XCTAssertTrue(session.agentStarting, "never 'Nothing here yet' before the agent is ready")
        session.checkStarting(now: started + ChatSession.startingLimit + 1)
        XCTAssertFalse(session.agentStarting, "a screen Coral doesn't know still ends the wait")
    }

    @MainActor
    func testChatSaysStartingFromItsFirstFrameThroughALongSetup() async throws {
        var launching = true
        let store = startedStore(task: "Add a retry", showing: { false })
        store.launching = { _ in launching }
        store.launchChanged("t")
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        XCTAssertTrue(session.agentStarting, "before the first read, so no spinner first")
        await until { session.state != .loading }
        let later = Date() + ChatStore.startTaskWindow * 3
        session.checkStarting(now: later)
        XCTAssertTrue(session.agentStarting, "a setup may take minutes")
        XCTAssertNotNil(session.startTask)
        launching = false
        store.launchChanged("t", now: later + 300)
        XCTAssertTrue(session.agentStarting, "started, not drawn yet: the limit counts from here")
        XCTAssertNotNil(session.startTask)
        session.checkStarting(now: later + 300 + ChatSession.startingLimit + 1)
        XCTAssertFalse(session.agentStarting)
    }

    @MainActor
    func testATaskTheFileNeverShowsGoesAfterAWhile() async throws {
        let started = Date()
        let store = startedStore(task: "Add a retry", showing: { true }, at: started)
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertNotNil(session.startTask)
        session.checkStarting(now: started + ChatStore.startTaskWindow + 1)
        XCTAssertNil(session.startTask, "the agent quit before it wrote anything: the empty state comes back")
    }

    @MainActor
    func testAnOldLaunchShowsNoTaskAndNoStart() async throws {
        let store = startedStore(task: "Add a retry", showing: { false },
                                 at: Date() - ChatStore.startTaskWindow - 1)
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertNil(session.startTask)
        XCTAssertFalse(session.agentStarting)
    }

    @MainActor
    func testATabWithNoKnownStartIsNeverStarting() async throws {
        let store = liveStore(["t": (.claudeCode, claudeID)])
        store.startTask = { _ in "Add a retry" }
        store.agentShowing = { _ in false }
        let t = tab("t", kind: .claudeCode)
        let session = store.session(for: t, in: [t])
        await until { session.state != .loading }
        XCTAssertNil(session.startTask, "opened before any launch change was seen (another window, a reopen)")
        XCTAssertFalse(session.agentStarting)
    }
}
