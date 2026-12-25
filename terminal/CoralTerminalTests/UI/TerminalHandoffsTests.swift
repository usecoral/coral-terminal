import CoralHistory
import SQLite3
import XCTest
@testable import CoralTerminal

/// Hand off (T5.14) with fake seams over temp folders: the note request, which turn end carries the note, the
/// fallback, Start (the new tab under the old one, the prompt pointing to the history, the folder it may read),
/// and that a put-away hand off leaves no history behind. No agent runs and the real home folder is never touched.
@MainActor
final class TerminalHandoffsTests: XCTestCase {
    private var root: URL!
    private var model: WorkspaceModel!
    private var sent: [String] = []
    private var sendResult = true
    private var reply: String? = "## Done\nQuery rewrite in.\n## Next step\nRebuild src/."
    private var opened: [(kind: AgentKind, from: String, prompt: String, readDirs: [String], project: String?)] = []
    private var tab: TabItem!
    /// Each tab's session file, as the hover card would find it.
    private var paths: [String: String] = [:]

    /// Answers in order, then the last one again.
    private final class Replies: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [String?]
        init(_ replies: [String?]) { left = replies }
        func next() -> String? { lock.withLock { left.count > 1 ? left.removeFirst() : left.first ?? nil } }
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalHandoffs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        sent = []
        sendResult = true
        reply = "## Done\nQuery rewrite in.\n## Next step\nRebuild src/."
        opened = []
        paths = [:]
        model = WorkspaceModel(source: SampleWorkspace(busy: false))
        tab = try XCTUnwrap(model.tabs.first { $0.kind == .claudeCode })
        model.setLaunch(TabLaunch(kind: .claudeCode, agentName: tab.agentName, projectFolder: root.path,
                                  workingFolder: root.path, task: "t", model: nil, worktree: nil, state: .started),
                        for: tab.id)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var handoffsFolder: URL { root.appendingPathComponent("Handoffs", isDirectory: true) }

    /// A Claude Code transcript with one exchange, so the history has something to write.
    private func transcript() throws -> URL {
        let url = root.appendingPathComponent("session.jsonl")
        let lines = [
            #"{"type":"user","isSidechain":false,"cwd":"/c","message":{"role":"user","content":"Make search fast"}}"#,
            #"{"type":"assistant","isSidechain":false,"message":{"content":[{"type":"text","text":"The bundler flag --minify stays off."}]}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private func make(transcript url: URL? = nil, titleLookAgain: Duration = .seconds(10)) -> TerminalHandoffs {
        let handoffs = TerminalHandoffs(actions: model.actions, seams: .init(
            send: { [unowned self] text, _ in
                sent.append(text)
                return sendResult
            },
            transcript: { _ in url },
            noteReply: { [reply] _ in reply },
            reads: 1,
            folder: handoffsFolder,
            sessionPath: { [unowned self] in paths[$0] },
            titleLookAgain: titleLookAgain))
        handoffs.open = { [unowned self] kind, old, prompt, readDirs, project in
            opened.append((kind, old.id, prompt, readDirs, project))
            return model.openLaunchedTab(title: old.title, kind: kind, modelName: nil, branch: old.branch,
                                         in: old.projectID, group: old.groupID, after: old.id)
        }
        return handoffs
    }

    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    private func ready(_ handoffs: TerminalHandoffs) async throws {
        handoffs.request(try XCTUnwrap(model.tabs.first { $0.id == tab.id }))
        await settle()
        handoffs.agentState(.done, of: tab.id)
        for _ in 0..<200 where handoffs.entry(for: tab.id)?.stage != .ready { await Task.yield() }
    }

    // MARK: Ask and capture

    func testRequestSendsTheNoteRequestAndMarksTheTab() async {
        model.setStatus(.working, of: tab.id)
        let handoffs = make()
        handoffs.request(tab)
        await settle()
        XCTAssertEqual(sent, [HandoffPrompt.request])
        XCTAssertEqual(handoffs.entry(for: tab.id)?.stage, .writing)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.handingOff, true)
        XCTAssertTrue(model.tabs.first { $0.id == tab.id }?.subtitle.hasSuffix("handing off") == true)
    }

    /// A turn end whose session file has no reply to the request yet keeps waiting; the next one carries the note.
    func testATurnEndWithoutTheReplyKeepsWaiting() async throws {
        let replies = Replies([nil, "## Done\nIt"])
        let handoffs = TerminalHandoffs(actions: model.actions, seams: .init(
            send: { _, _ in true }, transcript: { [root] _ in root!.appendingPathComponent("s.jsonl") },
            noteReply: { _ in replies.next() }, reads: 1, folder: handoffsFolder))
        handoffs.request(tab)
        await settle()
        handoffs.agentState(.done, of: tab.id)
        await settle()
        XCTAssertEqual(handoffs.entry(for: tab.id)?.stage, .writing)
        handoffs.agentState(.working, of: tab.id)
        await settle()
        XCTAssertEqual(handoffs.entry(for: tab.id)?.stage, .writing, "a turn start reads nothing")
        handoffs.agentState(.done, of: tab.id)
        for _ in 0..<200 where handoffs.entry(for: tab.id)?.stage != .ready { await Task.yield() }
        XCTAssertEqual(handoffs.entry(for: tab.id)?.note, "## Done\nIt")
        XCTAssertEqual(handoffs.entry(for: tab.id)?.noteIsFallback, false)
    }

    /// The note is the reply to Coral's request, and only while that request is the newest prompt.
    func testNoteReplyReadsTheReplyToTheRequest() async throws {
        let url = root.appendingPathComponent("t.jsonl")
        func write(_ lines: [String]) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url) }
        let request = HandoffPrompt.request.replacingOccurrences(of: "\n", with: "\\n")
        let before = #"{"type":"user","isSidechain":false,"cwd":"/c","message":{"role":"user","content":"Make it fast"}}"#
        let old = #"{"type":"assistant","isSidechain":false,"message":{"content":[{"type":"text","text":"Old turn."}]}}"#
        let asked = #"{"type":"user","isSidechain":false,"message":{"role":"user","content":"\#(request)"}}"#
        let note = ###"{"type":"assistant","isSidechain":false,"message":{"content":[{"type":"text","text":"## Done\nThe note"}]}}"###
        try write([before, old])
        var reply = await TerminalHandoffs.noteReply(url.path)
        XCTAssertNil(reply, "the request isn't in yet")
        try write([before, old, asked])
        reply = await TerminalHandoffs.noteReply(url.path)
        XCTAssertNil(reply, "asked, no reply yet")
        try write([before, old, asked, note])
        reply = await TerminalHandoffs.noteReply(url.path)
        XCTAssertEqual(reply, "## Done\nThe note")
        try write([before, old, asked, note, before])
        reply = await TerminalHandoffs.noteReply(url.path)
        XCTAssertNil(reply, "another prompt came after it")
    }

    func testAnAgentThatQuitGivesTheFallbackAtOnce() async {
        let handoffs = make()
        handoffs.request(tab)
        await settle()
        handoffs.agentGone(tab.id)
        XCTAssertEqual(handoffs.entry(for: tab.id)?.stage, .ready)
        XCTAssertEqual(handoffs.entry(for: tab.id)?.noteIsFallback, true)
    }

    func testClosingTheTabDropsItsHandOff() async {
        let handoffs = make()
        handoffs.request(tab)
        await settle()
        handoffs.tabClosed(tab.id)
        XCTAssertNil(handoffs.entry(for: tab.id))
    }

    func testNoHandOffWhereChatCannotType() {
        let handoffs = TerminalHandoffs(actions: model.actions, seams: .init(
            send: { _, _ in true }, transcript: { _ in nil }, canType: { _ in false }, folder: handoffsFolder))
        XCTAssertFalse(handoffs.canHandOff(tab))
    }

    func testARequestThatDidNotGoInDropsTheHandOff() async {
        sendResult = false
        let handoffs = make()
        handoffs.request(tab)
        await settle()
        XCTAssertNil(handoffs.entry(for: tab.id))
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.handingOff, false)
    }

    func testSampleAndShellTabsCannotHandOff() throws {
        let handoffs = make()
        let other = try XCTUnwrap(model.tabs.first { $0.kind == .claudeCode && $0.id != tab.id })
        XCTAssertFalse(handoffs.canHandOff(other), "no launch: a sample tab")
        XCTAssertTrue(handoffs.canHandOff(tab))
    }

    // MARK: Start

    func testStartOpensTheNewTabUnderTheOldWithNoteAndHistory() async throws {
        let handoffs = make(transcript: try transcript())
        try await ready(handoffs)
        handoffs.choose(.codex, for: tab.id)
        await handoffs.start(tab.id)

        let start = try XCTUnwrap(opened.first)
        XCTAssertEqual(start.kind, .codex)
        XCTAssertEqual(start.from, tab.id)
        let files = try XCTUnwrap(TerminalHandoffs.files(inPrompt: start.prompt, under: handoffsFolder))
        XCTAssertTrue(start.prompt.hasPrefix("Continue the work from this handoff note"))
        XCTAssertEqual(start.readDirs, [(files.history as NSString).deletingLastPathComponent])
        XCTAssertTrue(files.history.hasPrefix(handoffsFolder.path))
        let history = try String(contentsOfFile: files.history, encoding: .utf8)
        XCTAssertTrue(history.contains("--minify stays off"))
        XCTAssertEqual(try String(contentsOfFile: files.note, encoding: .utf8), reply)
        let noteMode = try FileManager.default.attributesOfItem(atPath: files.note)[.posixPermissions] as? Int
        XCTAssertEqual(noteMode, 0o600)

        XCTAssertNil(handoffs.entry(for: tab.id))
        let old = try XCTUnwrap(model.tabs.first { $0.id == tab.id })
        let new = try XCTUnwrap(model.tabs.first { $0.id == old.handedOffTo })
        XCTAssertEqual(model.tabs.firstIndex { $0.id == new.id }, model.tabs.firstIndex { $0.id == old.id }.map { $0 + 1 })
        XCTAssertEqual(old.subtitle, "\(old.shortName) · handed off")
        XCTAssertEqual(new.continuedFrom, old.agentName)
        XCTAssertTrue(new.subtitle.hasSuffix("from \(old.shortName)"))
        XCTAssertFalse(handoffs.canHandOff(old), "a handed-off tab can't hand off again")
    }

    /// Figma AG4 and AG5: dropped on another project, the hand off's new session starts there. Never into the tab's own
    /// project, Home, or out of a worktree.
    func testADropHandsOffIntoAnotherProject() async throws {
        let handoffs = make(transcript: try transcript())
        let folder = root.appendingPathComponent("core-api", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let other = model.addProject(folder: Worktrees.canonical(folder.path))
        XCTAssertTrue(handoffs.canHandOff(tab, into: other.id))
        XCTAssertFalse(handoffs.canHandOff(tab, into: tab.projectID))
        if let home = model.homeProjectID { XCTAssertFalse(handoffs.canHandOff(tab, into: home)) }
        if let bare = model.projects.first(where: { $0.folder == nil }) { XCTAssertFalse(handoffs.canHandOff(tab, into: bare.id)) }

        handoffs.request(tab, into: other.id)
        XCTAssertEqual(handoffs.entry(for: tab.id)?.project, other.id)
        await settle()
        handoffs.agentState(.done, of: tab.id)
        for _ in 0..<200 where handoffs.entry(for: tab.id)?.stage != .ready { await Task.yield() }
        XCTAssertEqual(handoffs.entry(for: tab.id)?.stage, .ready)
        await handoffs.start(tab.id)
        XCTAssertEqual(opened.first?.project, other.id)

        var launch = try XCTUnwrap(model.launches[tab.id])
        launch.worktree = Worktree(repo: root.path, path: root.path, branch: "wt/b")
        model.setLaunch(launch, for: tab.id)
        XCTAssertFalse(handoffs.canHandOff(tab, into: other.id), "a worktree stays with its repo")
    }

    func testEditedNoteIsWhatStarts() async throws {
        let handoffs = make(transcript: try transcript())
        try await ready(handoffs)
        handoffs.beginEdit(tab.id)
        XCTAssertEqual(handoffs.entry(for: tab.id)?.editing, true)
        handoffs.endEdit(tab.id, note: "  ## Done\nMine  ")
        await handoffs.start(tab.id)
        XCTAssertTrue(opened.first?.prompt.hasPrefix(HandoffPrompt.continuePrompt(note: "## Done\nMine")) == true)
    }

    /// Put away on the card: the history folder goes too.
    func testCancelRemovesTheHistoryFolder() async throws {
        let handoffs = make(transcript: try transcript())
        try await ready(handoffs)
        for _ in 0..<400 {
            if (try? FileManager.default.contentsOfDirectory(atPath: handoffsFolder.path))?.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: handoffsFolder.path).count, 1)
        handoffs.cancel(tab.id)
        XCTAssertNil(handoffs.entry(for: tab.id))
        for _ in 0..<400 {
            if (try? FileManager.default.contentsOfDirectory(atPath: handoffsFolder.path))?.isEmpty == true { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: handoffsFolder.path), [])
    }

    // MARK: The new session's name

    /// A Claude Code session file whose first prompt is `prompt`, plus `extra` lines (an `ai-title`).
    private func session(prompt: String, extra: [[String: Any]] = []) throws -> String {
        let url = root.appendingPathComponent("named-\(UUID().uuidString).jsonl")
        let lines: [[String: Any]] = [
            ["type": "user", "isSidechain": false, "cwd": "/c", "message": ["role": "user", "content": prompt]],
            ["type": "assistant", "isSidechain": false, "message": ["content": [["type": "text", "text": "On it."]]]],
        ] + extra
        let text = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try Data((text.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url.path
    }

    /// One turn end, with its look for a name over: a turn that ends during a look starts none of its own.
    private func turn(_ handoffs: TerminalHandoffs, _ id: String) async {
        await looked(handoffs, id)
        handoffs.agentState(.done, of: id)
        await looked(handoffs, id)
        for _ in 0..<400 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<40 { await Task.yield() }
    }

    private func looked(_ handoffs: TerminalHandoffs, _ id: String) async {
        for _ in 0..<1000 where handoffs.naming.contains(id) { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(handoffs.naming.contains(id), "the look for a name ends")
    }

    func testOwnHandoffFileNamesATerminalTab() async throws {
        let note = root.appendingPathComponent("handoff-XXXXXX.md.5H3D64CH3U")
        try Data("# Handoff: Coral docs nav and site content\n\n## Done\n".utf8).write(to: note)
        model.updateTab(tab.id) { $0.title = "Terminal" }
        paths[tab.id] = try session(prompt: "cotninue  \(note.path)")
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Coral docs nav and site content")
    }

    func testANameThePersonTypedStays() async throws {
        let note = root.appendingPathComponent("handoff-AB12.md")
        try Data("# Search speed\n".utf8).write(to: note)
        model.renameTab(tab.id, to: "Mine")
        paths[tab.id] = try session(prompt: "continue \(note.path)")
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Mine")
    }

    /// `claude` typed in a plain Terminal: Claude Code's title for the session names the tab.
    func testClaudesTitleNamesATerminalTab() async throws {
        model.updateTab(tab.id) { $0.title = "Terminal" }
        paths[tab.id] = try session(prompt: "Make search fast", extra: [["type": "ai-title", "aiTitle": "Speed up search queries"]])
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Speed up search queries")
    }

    /// Claude Code titles a session after a turn or so: its title is waited for, then the first prompt names the tab.
    func testNoTitleFallsBackToTheFirstPrompt() async throws {
        model.updateTab(tab.id) { $0.title = TabNames.newSession }
        paths[tab.id] = try session(prompt: "make search fast please.")
        let handoffs = make()
        for _ in 0..<3 { await turn(handoffs, tab.id) }
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, TabNames.newSession)
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Make search fast please")
    }

    /// A long first turn: the title Claude Code writes a few seconds in names the tab before the turn ends.
    func testATitleWrittenMidTurnNamesTheTabBeforeTheTurnEnds() async throws {
        model.updateTab(tab.id) { $0.title = "Terminal" }
        let path = try session(prompt: "why this doesn't autocomplete?")
        paths[tab.id] = path
        let handoffs = make(titleLookAgain: .milliseconds(150))
        handoffs.agentState(.working, of: tab.id)
        for _ in 0..<400 { await Task.yield() }
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Terminal")
        let title = String(decoding: try JSONSerialization.data(withJSONObject: ["type": "ai-title", "aiTitle": "Autocomplete not working"]), as: UTF8.self)
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try file.seekToEnd()
        try file.write(contentsOf: Data((title + "\n").utf8))
        try file.close()
        for _ in 0..<100 where model.tabs.first(where: { $0.id == tab.id })?.title == "Terminal" {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Autocomplete not working")
    }

    /// The look mid-turn finds no title: nothing changes, and turn ends still fall back to the first prompt.
    func testAMidTurnLookWithNoTitleNamesNothing() async throws {
        model.updateTab(tab.id) { $0.title = TabNames.newSession }
        paths[tab.id] = try session(prompt: "make search fast please.")
        let handoffs = make(titleLookAgain: .milliseconds(20))
        handoffs.agentState(.working, of: tab.id)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, TabNames.newSession)
        for _ in 0..<3 { await turn(handoffs, tab.id) }
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Make search fast please")
    }

    func testAnAgentWithNoTitlesIsNamedByItsFirstPrompt() async throws {
        model.updateTab(tab.id) { $0.title = "Terminal"; $0.kind = .codex }
        paths[tab.id] = try session(prompt: "Make search fast")
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Make search fast")
    }

    /// `agy` typed in a plain Terminal, started with a skill: agy's own title (its summaries database) names the tab.
    func testAntigravitysTitleNamesATerminalTabStartedWithASkill() async throws {
        let id = "6a71c15e-3323-4722-be38-106f1e0e28ac"
        let agyHome = root.appendingPathComponent("antigravity-cli")
        let logs = agyHome.appendingPathComponent("brain/\(id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let step = #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-08T19:34:57Z","content":"<USER_REQUEST>\n/nano-banana-parallax make site5\n</USER_REQUEST>"}"#
        let transcript = logs.appendingPathComponent("transcript_full.jsonl")
        try Data((step + "\n").utf8).write(to: transcript)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(agyHome.appendingPathComponent("conversation_summaries.db").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT);"
            + "INSERT INTO conversation_summaries VALUES ('\(id)', 'Nano Banana Parallax Site');", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        model.updateTab(tab.id) { $0.title = "Terminal"; $0.kind = .antigravity }
        paths[tab.id] = transcript.path
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Nano Banana Parallax Site")
    }

    func testASlashCommandNamesNothing() async throws {
        model.updateTab(tab.id) { $0.title = "Terminal"; $0.kind = .codex }
        paths[tab.id] = try session(prompt: "/model sonnet")
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Terminal")
    }

    func testOwnTitleDoesNotReplaceAName() async throws {
        model.renameTab(tab.id, to: "Mine")
        paths[tab.id] = try session(prompt: "Make search fast", extra: [["type": "ai-title", "aiTitle": "Speed up search"]])
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Mine")
    }

    func testCoralsNoteTitleNamesTheNewTab() async throws {
        reply = "# Search speed\n## Done\nQuery rewrite in."
        model.updateTab(tab.id) { $0.title = TabNames.newSession }
        let handoffs = make(transcript: try transcript())
        try await ready(handoffs)
        await handoffs.start(tab.id)
        let new = try XCTUnwrap(model.tabs.first { $0.continuedFrom != nil }).id
        // It opened with the old tab's name, which Coral gave it: the note's title replaces it.
        XCTAssertEqual(model.tabs.first { $0.id == new }?.title, TabNames.newSession)
        paths[new] = try session(prompt: try XCTUnwrap(opened.first?.prompt))
        await turn(handoffs, new)
        XCTAssertEqual(model.tabs.first { $0.id == new }?.title, "Search speed")
    }

    func testAnUntitledNoteWaitsForTheSessionsOwnTitle() async throws {
        let note = root.appendingPathComponent("handoff-AB12.md")
        try Data("Some notes, no heading.\n".utf8).write(to: note)
        model.updateTab(tab.id) { $0.title = "Terminal" }
        let path = try session(prompt: "continue \(note.path)", extra: [["type": "ai-title", "aiTitle": "Continue handoff doc"]])
        paths[tab.id] = path
        let handoffs = make()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Terminal", "a title about the hand off says nothing")
        let line = #"{"type":"ai-title","aiTitle":"Fix the login redirect"}"# + "\n"
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
        await turn(handoffs, tab.id)
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.title, "Fix the login redirect")
    }

    // MARK: The new tab's first message

    func testFilesInPrompt() {
        let root = URL(fileURLWithPath: "/a b/Handoffs")
        let id = UUID().uuidString
        let prompt = HandoffPrompt.continuePrompt(note: "n", history: "/a b/Handoffs/\(id)/history.md")
        let files = TerminalHandoffs.files(inPrompt: prompt, under: root)
        XCTAssertEqual(files?.history, "/a b/Handoffs/\(id)/history.md")
        XCTAssertEqual(files?.note, "/a b/Handoffs/\(id)/note.md")
        XCTAssertNil(TerminalHandoffs.files(inPrompt: HandoffPrompt.continuePrompt(note: "n"), under: root))
        XCTAssertNil(TerminalHandoffs.files(inPrompt: "Search is slow", under: root))
        // A message can name any file: only a hand off's own history counts.
        for path in ["/Users/me/.ssh/id_rsa", "/a b/Handoffs/\(id)/../../.ssh/history.md", "/a b/Handoffs/x/history.md",
                     "/a b/Handoffs/\(id)/secrets.md"] {
            XCTAssertNil(TerminalHandoffs.files(inPrompt: HandoffPrompt.continuePrompt(note: "n", history: path), under: root),
                         path)
        }
    }

    func testClaudeGetsTheHistoryFolderBeforeItsSessionID() {
        let command = StartCommand.make(kind: .claudeCode, executable: URL(fileURLWithPath: "/bin/claude"),
                                        launch: PermissionLaunch(arguments: [], environment: [:], liveGuard: false),
                                        model: nil, sessionID: "11111111-2222-3333-4444-555555555555",
                                        readDirs: ["/S/Handoffs/X"])
        XCTAssertEqual(command.words, ["/bin/claude", "--add-dir", "/S/Handoffs/X",
                                       "--session-id", "11111111-2222-3333-4444-555555555555"])
    }
}
