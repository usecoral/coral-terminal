import CoralHistory
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// Fixture transcripts in a temp home: a project's agents' sessions (Claude Code and Codex, live and past), a sibling
/// folder whose name starts the same, and another project's. Nothing here reads the person's real files.
@MainActor
struct TranscriptFixtures {
    let root: URL
    let home: URL
    let app: String
    let other: String
    let sibling: String

    static let live = "6f1c0a52-3b7e-4d55-9c3e-0d6b1e2a7f10"
    static let past = "1b2c3d4e-0000-4000-8000-000000000001"
    static let sub = "1b2c3d4e-0000-4000-8000-000000000002"
    static let siblings = "1b2c3d4e-0000-4000-8000-000000000003"
    static let others = "1b2c3d4e-0000-4000-8000-000000000004"
    static let planted = "1b2c3d4e-0000-4000-8000-000000000005"
    static let codex = "7a7a7a7a-0000-4000-8000-000000000006"
    static let codexOther = "7a7a7a7a-0000-4000-8000-000000000007"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Transcripts-\(UUID().uuidString)").resolvingSymlinksInPath()
        home = root.appendingPathComponent("home")
        for folder in ["code/app/sub", "code/app-old", "code/other", "home/.claude/projects", "home/.codex/sessions/2026/11/15"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        app = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/app").path))
        other = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/other").path))
        sibling = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/app-old").path))
        try claude(Self.live, cwd: app, words: "Fix the flaky login test")
        try claude(Self.past, cwd: app, words: "Why is the build slow")
        try claude(Self.sub, cwd: app + "/sub", words: "Tidy the sub folder")
        try claude(Self.siblings, cwd: sibling, words: "flaky in the old app")
        try claude(Self.others, cwd: other, words: "flaky in the other project")
        // A file in the project's own folder name whose lines say it ran elsewhere: judged by its lines.
        try claude(Self.planted, cwd: other, words: "flaky planted", folder: app)
        try codexRollout(Self.codex, cwd: app, words: "codex flaky question")
        try codexRollout(Self.codexOther, cwd: other, words: "codex flaky elsewhere")
    }

    var files: SessionFiles { SessionFiles(home: home, openCodeRoots: []) }

    func remove() { try? FileManager.default.removeItem(at: root) }

    private func json(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }

    /// A Claude Code session: a prompt, a command step with its output, a reply, and a prompt with a picture.
    func claude(_ id: String, cwd: String, words: String, folder: String? = nil) throws {
        let dir = home.appendingPathComponent(".claude/projects/" + SessionFiles.claudeProject(folder ?? cwd))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = json(cwd)
        let lines = [
            #"{"type":"user","cwd":\#(c),"sessionId":"\#(id)","timestamp":"2026-11-15T10:00:00.000Z","message":{"role":"user","content":\#(json(words))}}"#,
            #"{"type":"assistant","cwd":\#(c),"timestamp":"2026-11-15T10:00:05.000Z","message":{"id":"m1","model":"claude-opus-4-8","content":[{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"npm test"}}],"usage":{"input_tokens":100,"output_tokens":20,"cache_read_input_tokens":1000,"cache_creation_input_tokens":50}}}"#,
            #"{"type":"user","cwd":\#(c),"timestamp":"2026-11-15T10:00:09.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu1","content":"SECRET-OUTPUT 42 passed"}]}}"#,
            #"{"type":"assistant","cwd":\#(c),"timestamp":"2026-11-15T10:00:12.000Z","message":{"id":"m2","model":"claude-opus-4-8","stop_reason":"end_turn","content":[{"type":"text","text":"Done: \#(words) is handled."}],"usage":{"input_tokens":10,"output_tokens":30,"cache_read_input_tokens":1100}}}"#,
            #"{"type":"user","cwd":\#(c),"timestamp":"2026-11-15T10:01:00.000Z","message":{"role":"user","content":[{"type":"text","text":"look at this"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"SU1BR0VCWVRFUw=="}}]}}"#,
        ]
        try lines.joined(separator: "\n").appending("\n").write(to: dir.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
    }

    func codexRollout(_ id: String, cwd: String, words: String) throws {
        let day = home.appendingPathComponent(".codex/sessions/2026/11/15")
        let lines = [
            #"{"timestamp":"2026-11-15T09:00:00.000Z","type":"session_meta","payload":{"id":"\#(id)","cwd":\#(json(cwd))}}"#,
            #"{"timestamp":"2026-11-15T09:00:01.000Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-11-15T09:00:02.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":\#(json(words))}]}}}"#,
            #"{"timestamp":"2026-11-15T09:00:03.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"text","text":"codex reply"}]}}}"#,
            #"{"timestamp":"2026-11-15T09:00:04.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":70,"cached_input_tokens":30,"output_tokens":7},"last_token_usage":{"total_tokens":77},"model_context_window":272000}}}"#,
            #"{"timestamp":"2026-11-15T09:00:05.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#,
        ]
        try lines.joined(separator: "\n").appending("\n").write(to: day.appendingPathComponent("rollout-2026-11-15T09-00-00-\(id).jsonl"),
                                                                 atomically: true, encoding: .utf8)
    }
}

/// K8 · the reader (docs/39 section 14): only the granted project's sessions, text only, every read in the power log
/// with counts and sizes and never words.
@MainActor
final class TranscriptReaderTests: XCTestCase {
    private var fixtures: TranscriptFixtures!
    private var store: MemoryPowerStore!
    private var reader: TranscriptReader!
    private var yes = true
    private var tabs: [TranscriptTab] = []
    private var open: (id: String, project: String)?

    static let t1 = "11111111-1111-4111-8111-111111111111"
    static let t2 = "22222222-2222-4222-8222-222222222222"
    static let u1 = "33333333-3333-4333-8333-333333333333"

    override func setUp() async throws {
        fixtures = try TranscriptFixtures()
        store = MemoryPowerStore()
        yes = true
        tabs = [
            TranscriptTab(id: Self.t1, project: "p1", kind: .claudeCode, session: TranscriptFixtures.live, folder: fixtures.app, working: false),
            TranscriptTab(id: Self.t2, project: "p1", kind: .claudeCode, session: nil, folder: fixtures.app, working: true),
            TranscriptTab(id: Self.u1, project: "p2", kind: .claudeCode, session: TranscriptFixtures.others, folder: fixtures.other, working: false),
        ]
        open = (Self.t1, "p1")
        reader = TranscriptReader(source: TranscriptSource(listing: { [unowned self] _, project in
            TranscriptListing(tabs: self.tabs.filter { $0.project == project }, open: self.open)
        }))
        reader.files = fixtures.files
        reader.hasYes = { [unowned self] _, _ in self.yes }
        let store = store!
        reader.store = { store }
        let fixtures = fixtures!
        reader.projectRoot = { $0 == "p1" ? fixtures.app : $0 == "p2" ? fixtures.other : nil }
        reader.home = { fixtures.home.path }
    }

    override func tearDown() async throws {
        fixtures.remove()
    }

    private func manifest(_ reads: String = #"["transcripts"]"#) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "talk", "name": "Talk", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": \#(reads) } }"#.utf8))
    }

    private func logged() -> String {
        store.uses(mod: "talk", limit: 100).map { $0.summary + " " + ($0.reason ?? "") }.joined(separator: "\n")
    }

    func testAProjectsSessionsAreItsLiveTabsAndThePastOnesThatRanInIt() async throws {
        let scope = try XCTUnwrap(reader.scope("p1"))
        let sessions = await reader.projectSessions(project: "p1", scope: scope, window: nil) ?? []
        XCTAssertEqual(Set(sessions.map(\.id)), [TranscriptFixtures.live, TranscriptFixtures.past, TranscriptFixtures.sub, TranscriptFixtures.codex])
        XCTAssertEqual(sessions.first { $0.id == TranscriptFixtures.live }?.tab, Self.t1)
        XCTAssertEqual(sessions.first { $0.id == TranscriptFixtures.codex }?.kind, .codex)
        for never in [TranscriptFixtures.others, TranscriptFixtures.siblings, TranscriptFixtures.planted, TranscriptFixtures.codexOther] {
            XCTAssertFalse(sessions.contains { $0.id == never }, "never another folder's session: \(never)")
        }
    }

    func testAConversationIsTextOnlyWithNoToolOutputAndNoPicture() async throws {
        let outRead = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .agents, entries: 20)
        let out = try XCTUnwrap(outRead)
        let t1 = try XCTUnwrap(out[Self.t1])
        XCTAssertEqual(t1["session"], .string(TranscriptFixtures.live))
        XCTAssertEqual(t1["agent"], .string("claudeCode"))
        let entries = try XCTUnwrap(t1["entries"]?.array)
        XCTAssertEqual(entries.first?["kind"], .string("prompt"))
        XCTAssertEqual(entries.first?["text"], .string("Fix the flaky login test"))
        XCTAssertTrue(entries.contains { $0["steps"]?.array?.first?["text"] == .string("npm test") }, "a step's one line")
        let all = String(decoding: try JSONEncoder().encode(JSONValue.object(out)), as: UTF8.self)
        XCTAssertFalse(all.contains("SECRET-OUTPUT"), "a tool's output is never handed over")
        XCTAssertFalse(all.contains("SU1BR0VCWVRFUw"), "a picture's bytes are never handed over")
        XCTAssertEqual(out[Self.t2]?["error"], .string(TranscriptReader.Words.noSession))
        XCTAssertNil(out[Self.u1], "another project's tab is never listed")
    }

    func testAnotherProjectsTabIsAnErrorNotData() async throws {
        let oneRead = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.u1), entries: 5)
        let one = try XCTUnwrap(oneRead)
        XCTAssertEqual(one, [Self.u1: .object(["error": .string(TranscriptReader.Words.notInProject)])])
        open = (Self.u1, "p2")
        let shownRead = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .open, entries: 5)
        let shown = try XCTUnwrap(shownRead)
        XCTAssertEqual(shown, ["open": .object(["error": .string(TranscriptReader.Words.otherProject)])], "not even its id")
    }

    func testUsageComesFromTheAgentsOwnFile() async throws {
        let outRead = await reader.readUsage(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.t1))
        let out = try XCTUnwrap(outRead)
        let usage = try XCTUnwrap(out[Self.t1])
        XCTAssertEqual(usage["input"], .number(110))
        XCTAssertEqual(usage["output"], .number(50))
        XCTAssertEqual(usage["cacheRead"], .number(2100))
        XCTAssertEqual(usage["cacheWrite"], .number(50))
        XCTAssertEqual(usage["turns"], .number(2))
        XCTAssertEqual(usage["model"], .string("claude-opus-4-8"))
        XCTAssertEqual(usage["context"], .null, "Claude Code's file names no compaction point, so no share is guessed")
        guard case .number(let cost)? = usage["costUSD"] else { return XCTFail("a cost") }
        XCTAssertGreaterThan(cost, 0)
    }

    func testAdmitNeedsThePowerTheYesAndAProjectThatIsNotHome() throws {
        XCTAssertEqual(reader.admit(try manifest("[]"), project: "p1", place: "app"), TranscriptReader.Words.noPower)
        XCTAssertNil(reader.admit(try manifest(#"["usage"]"#), project: "p1", place: "app", power: .usage), "usage alone reads token use")
        XCTAssertEqual(reader.admit(try manifest(#"["usage"]"#), project: "p1", place: "app"), TranscriptReader.Words.noPower, "but no words")
        XCTAssertNil(reader.admit(try manifest(), project: "p1", place: "app", power: .usage), "the conversations cover their token use")
        yes = false
        XCTAssertEqual(reader.admit(try manifest(), project: "p1", place: "app"), TranscriptReader.Words.noYes)
        yes = true
        let fixtures = fixtures!
        reader.projectRoot = { _ in fixtures.home.path }
        XCTAssertNotNil(reader.admit(try manifest(), project: "p1", place: "Home"), "Coral's Home project is never read")
        reader.store = { nil }
        reader.projectRoot = { _ in fixtures.app }
        XCTAssertEqual(reader.admit(try manifest(), project: "p1", place: "app"), TranscriptReader.Words.noLog)
    }

    func testASearchFindsOnlyThisProjectsWordsAndLogsNone() async throws {
        let sessions = await reader.projectSessions(project: "p1", scope: try XCTUnwrap(reader.scope("p1")), window: nil) ?? []
        let searched = await reader.search("FLAKY", in: sessions, limit: 20, mod: "talk", project: "p1")
        let found = try XCTUnwrap(searched)
        let hits = try XCTUnwrap(found["hits"]?.array)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { [TranscriptFixtures.live, TranscriptFixtures.codex].contains($0["session"]?.string ?? "") })
        let all = String(decoding: try JSONEncoder().encode(found), as: UTF8.self)
        XCTAssertFalse(all.contains("other project") || all.contains("old app") || all.contains("planted") || all.contains("elsewhere"))
        XCTAssertFalse(all.contains("SECRET-OUTPUT"))
    }

    func testThePowerLogHasCountsAndNoWords() async throws {
        _ = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .agents, entries: 20)
        _ = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .agents, entries: 20)
        _ = await reader.readUsage(mod: "talk", project: "p1", place: "app", window: nil, which: .agents)
        reader.flush()
        let uses = store.uses(mod: "talk", limit: 20)
        XCTAssertTrue(uses.contains { $0.power == "reads.transcripts" && $0.summary == "conversations of agents in app · 2 tabs" && $0.bytes > 0 })
        XCTAssertTrue(uses.contains { $0.power == "reads.transcripts" && $0.summary.contains("1 more read") }, "a second read is counted")
        XCTAssertTrue(uses.contains { $0.power == "reads.usage" })
        XCTAssertFalse(logged().contains("flaky") || logged().contains("Fix the"), "never a word of the conversation")
    }

    // MARK: The review round

    private func write(_ name: String, folder: String, _ lines: [String]) throws -> String {
        let dir = fixtures.home.appendingPathComponent(".claude/projects/" + SessionFiles.claudeProject(folder))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name + ".jsonl")
        try lines.joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    private func json(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }

    private func prompt(_ text: String, cwd: String, at second: Int = 0) -> String {
        #"{"type":"user","cwd":\#(json(cwd)),"timestamp":"2026-11-15T10:00:\#(String(format: "%02d", second % 60)).000Z","message":{"role":"user","content":\#(json(text))}}"#
    }

    func testALiveTabFromAnotherFolderOrRunningAnotherProjectsSessionGetsNothing() async throws {
        // A tab of p1 that resumed p2's session: its file says it ran in p2.
        tabs = [TranscriptTab(id: Self.t1, project: "p1", kind: .claudeCode, session: TranscriptFixtures.others, folder: fixtures.app, working: false),
                TranscriptTab(id: Self.t2, project: "p1", kind: .claudeCode, session: TranscriptFixtures.past, folder: fixtures.other, working: false)]
        let readOut = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .agents, entries: 5)
        let out = try XCTUnwrap(readOut)
        XCTAssertEqual(out[Self.t1], TranscriptReader.error(TranscriptReader.Words.noSession), "a session that ran in p2 is p2's")
        XCTAssertEqual(out[Self.t2], TranscriptReader.error(TranscriptReader.Words.noSession), "a tab started in p2's folder is not read")
        let all = String(decoding: try JSONEncoder().encode(JSONValue.object(out)), as: UTF8.self)
        XCTAssertFalse(all.contains("other project"))
    }

    func testANestedProjectsSessionsAreItsOwnOnly() async throws {
        let sub = fixtures.app + "/sub"
        let app = fixtures.app
        reader.projectFolders = { [app, sub] }
        let scope = try XCTUnwrap(reader.scope("p1"))
        XCTAssertFalse(scope.owns(sub + "/x"))
        let sessions = await reader.projectSessions(project: "p1", scope: scope, window: nil) ?? []
        XCTAssertFalse(sessions.contains { $0.id == TranscriptFixtures.sub }, "the sub-project's session is the sub-project's")
        XCTAssertTrue(sessions.contains { $0.id == TranscriptFixtures.past })
    }

    func testAFolderIsJudgedAsWrittenNotOnlyThroughTodaysLinks() throws {
        // A link inside the project that leads out: a session recorded there is not the project's.
        let outside = fixtures.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: fixtures.app + "/link", withDestinationPath: outside.path)
        let scope = try XCTUnwrap(reader.scope("p1"))
        XCTAssertFalse(scope.owns(fixtures.app + "/link/x"), "resolved, it is outside")
        XCTAssertFalse(scope.owns(fixtures.app + "/../other"))
        XCTAssertTrue(scope.owns(fixtures.app + "/gone/folder"), "a folder that is gone is judged as written")
        XCTAssertEqual(ProjectScope.lexical("/private/var/x/./y/../z//w"), "/private/var/x/z/w", "never drops /private")
    }

    func testShellModeOutputIsNeverAPromptAndItsInputIsAStep() async throws {
        let cwd = fixtures.app
        _ = try write(TranscriptFixtures.live, folder: cwd, [
            prompt("<bash-input>cat .env</bash-input>", cwd: cwd),
            prompt("<bash-stdout>API_KEY=PLANTEDVALUE</bash-stdout><bash-stderr></bash-stderr>", cwd: cwd, at: 1),
            prompt("thanks", cwd: cwd, at: 2),
        ])
        let readOut = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.t1), entries: 20)
        let out = try XCTUnwrap(readOut)
        let all = String(decoding: try JSONEncoder().encode(JSONValue.object(out)), as: UTF8.self)
        XCTAssertFalse(all.contains("PLANTEDVALUE"), "what it printed is never handed over")
        XCTAssertTrue(all.contains("cat .env"), "what was run is a command step")
        let entries = try XCTUnwrap(out[Self.t1]?["entries"]?.array)
        XCTAssertEqual(entries.filter { $0["kind"] == .string("prompt") }.map { $0["text"] }, [.string("thanks")])
    }

    func testSecretShapesInAStepAreMasked() async throws {
        let cwd = fixtures.app
        _ = try write(TranscriptFixtures.live, folder: cwd, [
            prompt("deploy", cwd: cwd),
            #"{"type":"assistant","cwd":\#(json(cwd)),"timestamp":"2026-11-15T10:00:05.000Z","message":{"id":"m1","model":"claude-opus-4-8","content":[{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"curl -H 'Authorization: Bearer ghp_abcdefghijklmnopqrstuvwxyz0123456789' https://api.github.com"}}]}}"#,
        ])
        let readOut = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.t1), entries: 20)
        let all = String(decoding: try JSONEncoder().encode(JSONValue.object(try XCTUnwrap(readOut))), as: UTF8.self)
        XCTAssertFalse(all.contains("ghp_abcdefghijklmnop"))
        XCTAssertTrue(all.contains(SecretScrub.mask))
    }

    func testPagingAFileLongerThanWhatIsReadEnds() async throws {
        reader.limits.tailBytes = 1_500
        let cwd = fixtures.app
        _ = try write(TranscriptFixtures.past, folder: cwd, (0..<40).map { prompt("message number \($0) with some words to fill", cwd: cwd, at: $0) })
        let session = TranscriptReader.session(id: TranscriptFixtures.past, kind: .claudeCode, path: fixtures.home.path + "/.claude/projects/"
                                               + SessionFiles.claudeProject(cwd) + "/" + TranscriptFixtures.past + ".jsonl")
        let limits = reader.limits
        var before: String?
        var pages = 0, sawCut = false
        while pages < 50 {
            pages += 1
            let page = TranscriptReader.page(session, before: before, entries: 3, limits: limits)
            XCTAssertEqual(page["ok"], .bool(true))
            if page["cut"] == .bool(true) { sawCut = true }
            guard page["hasOlder"] == .bool(true) else { break }
            before = page["entries"]?.array?.first?["id"]?.string
        }
        XCTAssertLessThan(pages, 50, "paging ends")
        XCTAssertTrue(sawCut, "the last page says the file goes on before what was read")
        XCTAssertEqual(TranscriptReader.page(session, before: "no-such-entry", entries: 3, limits: limits)["ok"], .bool(false), "an unknown before is an error")
    }

    func testTheScanTakesTheNewestFilesAndCodexHasItsOwn() async throws {
        reader.limits.claudeScanned = 2
        reader.limits.codexScanned = 5
        let cwd = fixtures.app
        // Twenty old sessions whose names sort before the fixtures'.
        for n in 0..<20 {
            let id = String(format: "00000000-0000-4000-8000-%012d", n)
            let path = try write(id, folder: cwd, [prompt("old \(n)", cwd: cwd)])
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000 + Double(n))], ofItemAtPath: path)
        }
        let sessions = await reader.projectSessions(project: "p1", scope: try XCTUnwrap(reader.scope("p1")), window: nil) ?? []
        let ids = Set(sessions.map(\.id))
        XCTAssertTrue(ids.contains(TranscriptFixtures.codex), "Codex is scanned whatever Claude Code's count")
        XCTAssertFalse(ids.contains { $0.hasPrefix("00000000") }, "the newest files are read first")
    }

    func testAFirstLineLargerThanTheHeadStillNamesItsFolder() async throws {
        let cwd = fixtures.app
        let big = String(repeating: "x", count: 400 * 1024)
        let id = "1b2c3d4e-0000-4000-8000-0000000000ff"
        _ = try write(id, folder: cwd, [prompt("pasted " + big, cwd: cwd)])
        let sessions = await reader.projectSessions(project: "p1", scope: try XCTUnwrap(reader.scope("p1")), window: nil) ?? []
        XCTAssertTrue(sessions.contains { $0.id == id })
    }

    func testALinkedOrHardLinkedFileIsNeverRead() throws {
        let real = fixtures.root.appendingPathComponent("secret.jsonl").path
        try prompt("hidden", cwd: fixtures.app).write(toFile: real, atomically: true, encoding: .utf8)
        let link = fixtures.root.appendingPathComponent("link.jsonl").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertNil(SafeFile.head(link, 100))
        let hard = fixtures.root.appendingPathComponent("hard.jsonl").path
        try FileManager.default.linkItem(atPath: real, toPath: hard)
        XCTAssertNil(SafeFile.head(hard, 100), "a file with two names")
        XCTAssertNil(SafeFile.head(real, 100), "nor the first name, while it has two")
    }

    func testTheEntriesCountIsInTheCacheKey() async throws {
        let five = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.t1), entries: 1)
        let all = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .tab(Self.t1), entries: 20)
        XCTAssertEqual(five?[Self.t1]?["entries"]?.array?.count, 1)
        XCTAssertGreaterThan(all?[Self.t1]?["entries"]?.array?.count ?? 0, 1)
    }

    func testEveryModsMinuteOfReadingIsShared() async throws {
        reader.limits.bytesPerMinute = 1
        XCTAssertTrue(reader.spend(10), "the first read goes")
        let readOut = await reader.readConversations(mod: "talk", project: "p1", place: "app", window: nil, which: .agents, entries: 5)
        XCTAssertNil(readOut, "past the minute nothing more is read, by any mod")
    }

    func testAnEntryIsCutAndItsStepsCapped() {
        var limits = TranscriptReader.Limits()
        limits.entryText = 5
        limits.steps = 1
        let entry = ConversationEntry(id: "e", kind: .steps, at: nil, text: "Explored\u{1B}[31m 2 files", steps: [.init(kind: .read, text: "a"), .init(kind: .read, text: "b")])
        let value = TranscriptReader.entry(entry, limits: limits)
        XCTAssertEqual(value?["text"], .string("Explo"))
        XCTAssertEqual(value?["cut"], .bool(true))
        XCTAssertEqual(value?["steps"]?.array?.count, 1)
        XCTAssertEqual(value?["moreSteps"], .number(1))
        let (kept, dropped) = TranscriptReader.fit([.string("aaaa"), .string("bbbb"), .string("cccc")], bytes: 14)
        XCTAssertEqual(kept, [.string("bbbb"), .string("cccc")], "the newest that fit")
        XCTAssertTrue(dropped)
    }
}

/// K8 · `listSessions`, `readSession` and `searchSessions` as acts, through the manager's dispatch.
@MainActor
final class ModTranscriptsActTests: XCTestCase {
    private var fixtures: TranscriptFixtures!
    private var manager: PartsManager!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var heard: [JSONValue] = []

    override func setUp() async throws {
        fixtures = try TranscriptFixtures()
        let folder = ConfigFolder(url: fixtures.root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        manager.broker = broker
        let app = fixtures.app
        manager.projectFolder = { $0 == "p1" ? app : nil }
        let reader = try XCTUnwrap(TranscriptReader.of(manager))
        reader.files = fixtures.files
        reader.source = TranscriptSource(listing: { _, project in
            TranscriptListing(tabs: [TranscriptTab(id: TranscriptReaderTests.t1, project: "p1", kind: .claudeCode, session: TranscriptFixtures.live,
                                                   folder: app, working: false)].filter { $0.project == project }, open: nil)
        })
        // No mod is loaded here: the yes is the broker's grant itself.
        let broker = broker!
        reader.hasYes = { mod, project in
            project == "p1" && (try? PartManifest.read(Data(Self.manifestJSON.utf8))).flatMap { broker.validGrant($0, project: app) } != nil && mod == "talk"
        }
        heard = []
    }

    override func tearDown() async throws {
        manager.stop()
        fixtures.remove()
    }

    static let manifestJSON = #"{ "id": "talk", "name": "Talk", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["transcripts"] } }"#

    private func manifest(_ json: String = manifestJSON) throws -> PartManifest { try PartManifest.read(Data(json.utf8)) }

    private func grant(_ manifest: PartManifest) {
        store.save(ModGrant(mod: manifest.id, project: fixtures.app, version: manifest.version.description,
                            powersHash: ModGrant.hash(of: manifest, programs: [:]), programs: [:], grantedAt: Date()))
    }

    private func context(_ manifest: PartManifest, project: String? = "p1") -> ModEffectContext {
        ModEffectContext(mod: manifest.id, copy: manifest.id, event: "tick", activation: nil, project: project, window: AnyHashable("w1"),
                         manifest: manifest, stale: false,
                         answer: { [weak self] _, payload in
                             self?.heard.append(payload)
                             return true
                         })
    }

    private func until(_ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the answer came, 5 s at most
        }
        XCTFail("did not hold within 5 s", file: file, line: line)
        throw CancellationError()
    }

    private func act(_ kind: String, _ args: [String: JSONValue]) -> ModEffect {
        var all: [String: JSONValue] = ["limit": .null, "onResult": .string("got")]
        for (key, value) in args { all[key] = value }
        return ModEffect(kind: kind, args: all)
    }

    func testListReadAndSearchAnswerWithThisProjectsSessions() async throws {
        let manifest = try manifest()
        grant(manifest)
        XCTAssertEqual(manager.dispatch([act("sessions.list", [:])], context(manifest)), [.done])
        try await until { self.heard.count == 1 }
        let sessions = try XCTUnwrap(heard[0]["sessions"]?.array)
        XCTAssertEqual(Set(sessions.compactMap { $0["id"]?.string }),
                       [TranscriptFixtures.live, TranscriptFixtures.past, TranscriptFixtures.sub, TranscriptFixtures.codex])
        XCTAssertEqual(sessions.first { $0["id"] == .string(TranscriptFixtures.live) }?["tab"], .string(TranscriptReaderTests.t1))
        XCTAssertEqual(sessions.first { $0["id"] == .string(TranscriptFixtures.past) }?["title"], .string("Why is the build slow"))

        XCTAssertEqual(manager.dispatch([act("sessions.messages", ["session": .string(TranscriptFixtures.past), "before": .null, "limit": .number(2)])],
                                        context(manifest)), [.done])
        try await until { self.heard.count == 2 }
        XCTAssertEqual(heard[1]["ok"], .bool(true))
        XCTAssertEqual(heard[1]["entries"]?.array?.count, 2)
        XCTAssertEqual(heard[1]["hasOlder"], .bool(true))

        XCTAssertEqual(manager.dispatch([act("sessions.search", ["text": .string("flaky")])], context(manifest)), [.done])
        try await until { self.heard.count == 3 }
        let hits = try XCTUnwrap(heard[2]["hits"]?.array)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { [TranscriptFixtures.live, TranscriptFixtures.codex].contains($0["session"]?.string ?? "") })
        let uses = store.uses(mod: "talk", limit: 20)
        XCTAssertTrue(uses.contains { $0.power == "reads.transcripts" && $0.summary == "sessions · 4 listed in app" })
        XCTAssertTrue(uses.contains { $0.summary.hasPrefix("search for 5 characters") })
        XCTAssertFalse(uses.contains { ($0.summary + ($0.reason ?? "")).contains("flaky") }, "the words searched for are never logged")
    }

    func testAnotherProjectsSessionIsRefusedAndOnlyAMadeUpIdCounts() async throws {
        let manifest = try manifest()
        grant(manifest)
        // An id of another project (or one listed and gone since): refused, never counted.
        for _ in 0..<3 {
            XCTAssertEqual(manager.dispatch([act("sessions.messages", ["session": .string(TranscriptFixtures.others), "before": .null])],
                                            context(manifest)), [.done])
            try await until { !self.heard.isEmpty }
            XCTAssertEqual(heard.removeFirst()["ok"], .bool(false))
        }
        XCTAssertFalse(broker.paused.contains("talk"), "an honest mod isn't pushed toward the pause")
        XCTAssertFalse(String(describing: heard).contains("flaky"))
        // An id Coral could never have handed over: counted.
        for _ in 0..<3 {
            _ = manager.dispatch([act("sessions.messages", ["session": .string("../../etc/passwd"), "before": .null])], context(manifest))
        }
        XCTAssertTrue(broker.paused.contains("talk"))
    }

    func testNothingIsAnsweredOnceTheYesIsGone() async throws {
        let manifest = try manifest()
        grant(manifest)
        let reader = try XCTUnwrap(TranscriptReader.of(manager))
        XCTAssertEqual(manager.dispatch([act("sessions.search", ["text": .string("flaky")])], context(manifest)), [.done])
        XCTAssertEqual(manager.dispatch([act("sessions.list", [:])], context(manifest)), [.done])
        // Taken back before either read ends.
        broker.revoke("talk")
        try await until { reader.reading("talk") == 0 }
        XCTAssertTrue(heard.isEmpty, "nothing read goes out after the yes went: \(heard)")
        XCTAssertFalse(store.uses(mod: "talk", limit: 20).contains { $0.outcome == .ran })
    }

    func testNoReadWithoutThePowerTheYesOrAProject() throws {
        let none = try manifest(#"{ "id": "talk", "name": "Talk", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["usage"] } }"#)
        XCTAssertEqual(manager.dispatch([act("sessions.list", [:])], context(none)), [.refused(TranscriptReader.Words.noPower)])
        let manifest = try manifest()
        XCTAssertEqual(manager.dispatch([act("sessions.list", [:])], context(manifest)), [.refused(TranscriptReader.Words.noYes)])
        grant(manifest)
        XCTAssertNotEqual(manager.dispatch([act("sessions.list", [:])], context(manifest, project: nil)), [.done])
        XCTAssertEqual(manager.dispatch([act("sessions.search", ["text": .string("x")])], context(manifest)),
                       [.refused("the words to find are 2 to 200 characters")])
        XCTAssertEqual(manager.dispatch([act("sessions.list", ["limit": .number(1000)])], context(manifest)),
                       [.refused("limit is a whole number from 1 to 100")])
        XCTAssertTrue(heard.allSatisfy { $0["ok"] == .bool(false) })
    }

    func testTheLimitsHoldBackWithoutAPause() throws {
        let manifest = try manifest()
        grant(manifest)
        let reader = try XCTUnwrap(TranscriptReader.of(manager))
        reader.limits.atOnce = 100
        reader.limits.searchesPerMinute = 1
        XCTAssertEqual(manager.dispatch([act("sessions.search", ["text": .string("flaky")])], context(manifest)), [.done])
        XCTAssertEqual(manager.dispatch([act("sessions.search", ["text": .string("flaky")])], context(manifest)), [.refused("1 searches a minute at most")])
        XCTAssertFalse(broker.paused.contains("talk"))
    }
}

/// K8's card rows: the conversations amber with a way out, token use always a quiet line, both asked for.
@MainActor
final class ModConsentTranscriptsTests: XCTestCase {
    private func rows(_ powers: String) throws -> (PartManifest, [ModConsentRow]) {
        let mod = try PartManifest.read(Data(#"{ "id": "a", "name": "A", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
        return (mod, ModConsentText.rows(mod, programs: [:]))
    }

    func testTheConversationsAreAmberWithAWayOutAndUsageIsQuiet() throws {
        let (alone, quiet) = try rows(#"{ "reads": ["transcripts", "usage"] }"#)
        XCTAssertTrue(alone.asksConsent)
        XCTAssertEqual(quiet.map(\.text), ["Read this project's agents' conversations", "See this project's agents' token use"])
        XCTAssertTrue(quiet.allSatisfy { $0.warning == nil }, "no way out: nothing amber")
        let (_, out) = try rows(#"{ "reads": ["transcripts", "usage"], "net": ["api.example.com"] }"#)
        XCTAssertEqual(out.first { $0.id == "reads\u{0}transcripts" }?.warning, ModConsentText.seesSaid)
        XCTAssertNil(out.first { $0.id == "reads\u{0}usage" }?.warning, "token counts carry no words")
        XCTAssertEqual(out.first { $0.id.hasPrefix("net") }?.warning, ModConsentText.sendsOut, "a request could carry the conversations")
        let (usage, _) = try rows(#"{ "reads": ["usage"] }"#)
        XCTAssertTrue(usage.asksConsent, "token use is asked for too: it is per project")
    }
}
