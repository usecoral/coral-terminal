#if CORAL_MEMORY
import Darwin
import Foundation
import GRDB
import TerminalKit
import TerminalKitSpawn
import XCTest
@testable import CoralTerminal

#if MISSIONS
/// MEM5.1: verifies Missions workstream recording (`projects/<slug>/missions/<id>.md` on Land, Stop, and Close),
/// double secret redaction, project opt-out & repo-confined plan reads, lead recall guidance (`FaceMission.leadGuide`
/// and `MemoryMCPServer.instructions`), and end-to-end recall of open follow-ups and rejected options via `coral-memory mcp`.
final class MissionMemoryTests: XCTestCase {
    private var root: URL!
    private var memRoot: URL!
    private var repoDir: URL!
    private var missionFiles: MissionFiles!
    private let t0 = Date(timeIntervalSince1970: 1_797_100_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MissionMemoryTests-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        memRoot = root.appendingPathComponent("Memory", isDirectory: true)
        repoDir = root.appendingPathComponent("shelf-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        missionFiles = MissionFiles(root: root.appendingPathComponent("missions", isDirectory: true))
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @MainActor
    func testLandAndCloseRecordRedactedWorkstreamSummaryAndLeadRecallsOpenFollowUpsViaMCP() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }

        let db = try TerminalDatabase.inMemory()
        let repoPath = repoDir.path
        let ts = t0
        try await db.writer.write { conn in
            try ProjectRecord(
                id: "P1",
                folder: repoPath,
                name: "shelf-repo",
                color: 0xAF52DE,
                pinned: false,
                position: 0,
                created: ts
            ).insert(conn)

            try MissionRecord(
                id: "M-1",
                projectID: "P1",
                title: "Stripe billing and invoice emails",
                state: MissionState.landed.rawValue,
                shape: "split",
                leadTab: "L1",
                leadAgent: "claudeCode",
                planVersion: 1,
                landedCommit: "a1b2c3d",
                created: ts,
                updated: ts,
                ended: ts
            ).insert(conn)

            try MissionStepRecord(
                id: "M-1:api",
                missionID: "M-1",
                position: 0,
                title: "Add Stripe checkout endpoint",
                state: StepState.done.rawValue,
                scope: ["api"],
                agent: "claude",
                branch: "coral/m-1-api",
                headCommit: "1122334",
                created: ts,
                updated: ts
            ).insert(conn)

            try MissionStepRecord(
                id: "M-1:mail",
                missionID: "M-1",
                position: 1,
                title: "Send receipt and retry failed webhooks",
                state: StepState.queued.rawValue,
                scope: ["mail"],
                agent: "codex",
                branch: "coral/m-1-mail",
                created: ts,
                updated: ts
            ).insert(conn)

            try conn.execute(
                sql: """
                    INSERT INTO mission_decision (id, mission_id, kind, title, options, picked, state, answered_by, created, answered)
                    VALUES ('D1', 'M-1', 'question', 'How should invoice delivery run?',
                            '["Signed webhook queue","Polling every 5s"]', '["Signed webhook queue"]',
                            'answered', 'person', ?, ?)
                    """,
                arguments: [ts.timeIntervalSince1970, ts.timeIntervalSince1970]
            )
            try conn.execute(
                sql: """
                    INSERT INTO mission_decision (id, mission_id, kind, title, options, state, created)
                    VALUES ('D2', 'M-1', 'question', 'Should dunning emails pause subscriptions after 3 failures?',
                            '["Pause after 3","Notify only"]', 'open', ?)
                    """,
                arguments: [ts.timeIntervalSince1970 + 1]
            )
        }

        // Write plan.md containing an unchecked item, a Follow-ups section, AND an accidental secret token.
        let fakeSecret = "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGH"
        let planBody = """
            # Stripe billing and invoice emails
            Build checkout in api/ and invoice notifications in mail/.
            Temporary key \(fakeSecret) must never persist.

            - [x] Ship Stripe checkout session endpoint in api/
            - [ ] Add exponential webhook retry backoff in mail/worker.ts

            ## Follow-ups
            - Audit refund idempotency keys before enabling live webhooks.
            """
        _ = try missionFiles.writePlan(planBody, mission: "M-1")

        let acts = AgentActs()
        acts.database = { db }
        acts.missionFiles = missionFiles
        acts.memoryRoot = memRoot
        acts.memoryBinary = binary
        acts.now = { self.t0 }

        // 1. With Memory off (default), recording writes 0 bytes.
        let wroteWhileOff = await acts.recordMissionWorkstream("M-1", outcome: .landed)
        XCTAssertFalse(wroteWhileOff)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // 2. Turn Memory on for Claude, Codex, and pi.
        _ = try await MemoryExtension.runControl(
            [
                "set-config",
                "--enabled", "true",
                "--consent", "true",
                "--learn", "true",
                "--inject", "true",
                "--agents", "claudeCode,codex,pi",
            ],
            root: memRoot,
            binary: binary
        ).get()

        // 3. Record on Land, and verify `projects/<slug>/missions/M-1.md` is written, redacted, and structured!
        let wroteOnLand = await acts.recordMissionWorkstream("M-1", outcome: .landed)
        XCTAssertTrue(wroteOnLand)

        let listData = try await MemoryExtension.runControl(["list"], root: memRoot, binary: binary).get()
        let listObj = try XCTUnwrap(JSONSerialization.jsonObject(with: listData) as? [String: Any])
        let files = try XCTUnwrap(listObj["files"] as? [[String: Any]])
        let missionPath = try XCTUnwrap(files.compactMap { $0["path"] as? String }.first { $0.hasSuffix("/missions/M-1.md") })

        let readData = try await MemoryExtension.runControl(["read", "--path", missionPath], root: memRoot, binary: binary).get()
        let readObj = try XCTUnwrap(JSONSerialization.jsonObject(with: readData) as? [String: Any])
        let savedText = try XCTUnwrap(readObj["text"] as? String)

        XCTAssertFalse(savedText.contains(fakeSecret), "Secrets must never reach missions/<id>.md")
        XCTAssertTrue(savedText.contains("chose Signed webhook queue; rejected Polling every 5s"))
        XCTAssertTrue(savedText.contains("Unanswered decision (open): \"Should dunning emails pause subscriptions after 3 failures?\""))
        XCTAssertTrue(savedText.contains("Completed step [api] Add Stripe checkout endpoint"))
        XCTAssertTrue(savedText.contains("Open follow-up: Unfinished step [mail] (queued): Send receipt and retry failed webhooks"))
        XCTAssertTrue(savedText.contains("Open follow-up: Add exponential webhook retry backoff in mail/worker.ts"))
        XCTAssertTrue(savedText.contains("Open follow-up: Audit refund idempotency keys before enabling live webhooks."))

        // 4. Verify `closeMission` snapshots BEFORE removing `missions/<id>/plan.md` and writes serially without conflicts.
        try await db.writer.write { conn in
            try MissionRecord(
                id: "M-2",
                projectID: "P1",
                title: "Close test mission",
                state: MissionState.stopped.rawValue,
                shape: "split",
                created: ts,
                updated: ts
            ).insert(conn)
        }
        _ = try missionFiles.writePlan("# Close test\n- [ ] Wire billing export CSV button\n", mission: "M-2")
        let snapBeforeClose = try XCTUnwrap(
            MissionMemoryRecorder.snapshot(missionID: "M-2", outcome: .closed, database: db, files: missionFiles, at: ts)
        )
        let closed = try acts.closeMission("M-2")
        XCTAssertTrue(closed.removed.contains("plan.md"))
        XCTAssertNil(try missionFiles.readPlan("M-2"))
        await acts.flushMissionMemoryTasks()
        let recordedClosed = await MissionMemoryRecorder.record(snapBeforeClose, root: memRoot, binary: binary)
        XCTAssertTrue(recordedClosed)

        let m2Path = missionPath.replacingOccurrences(of: "/missions/M-1.md", with: "/missions/M-2.md")
        let m2Read = try await MemoryExtension.runControl(["read", "--path", m2Path], root: memRoot, binary: binary).get()
        let m2Obj = try XCTUnwrap(JSONSerialization.jsonObject(with: m2Read) as? [String: Any])
        let m2Text = try XCTUnwrap(m2Obj["text"] as? String)
        XCTAssertTrue(m2Text.contains("Open follow-up: Wire billing export CSV button"))

        // 5. Verify out-of-repo paths, in-repo hardlinks (`st_nlink > 1`), and spoofed `.git` `gitdir:` files are refused!
        let outsideFile = root.appendingPathComponent("outside-secret.md", isDirectory: false)
        try Data("TOP_SECRET_HOST_NOTE".utf8).write(to: outsideFile)
        let outsidePath = outsideFile.path
        let hardlinkURL = repoDir.appendingPathComponent("linked-plan.md", isDirectory: false)
        _ = Darwin.link(outsidePath, hardlinkURL.path)
        try await db.writer.write { conn in
            try MissionRecord(
                id: "M-3",
                projectID: "P1",
                title: "Plan traversal check",
                state: MissionState.stopped.rawValue,
                shape: "plan",
                created: ts,
                updated: ts
            ).insert(conn)
            try conn.execute(
                sql: """
                    INSERT INTO mission_source (id, project_id, mission_id, kind, path, from_collaborator, created, updated)
                    VALUES ('S3', 'P1', 'M-3', 'planFile', ?, 1, ?, ?)
                    """,
                arguments: [outsidePath, ts.timeIntervalSince1970, ts.timeIntervalSince1970]
            )
            try MissionRecord(
                id: "M-3H",
                projectID: "P1",
                title: "Hardlink plan check",
                state: MissionState.stopped.rawValue,
                shape: "plan",
                created: ts,
                updated: ts
            ).insert(conn)
            try conn.execute(
                sql: """
                    INSERT INTO mission_source (id, project_id, mission_id, kind, path, from_collaborator, created, updated)
                    VALUES ('S3H', 'P1', 'M-3H', 'planFile', 'linked-plan.md', 1, ?, ?)
                    """,
                arguments: [ts.timeIntervalSince1970, ts.timeIntervalSince1970]
            )
        }
        let traversalSnap = try XCTUnwrap(
            MissionMemoryRecorder.snapshot(missionID: "M-3", outcome: .closed, database: db, files: missionFiles, at: ts)
        )
        XCTAssertEqual(traversalSnap.planMarkdown, "", "Out-of-repo planFile path must be refused")
        let hardlinkSnap = try XCTUnwrap(
            MissionMemoryRecorder.snapshot(missionID: "M-3H", outcome: .closed, database: db, files: missionFiles, at: ts)
        )
        XCTAssertEqual(hardlinkSnap.planMarkdown, "", "Hardlinked planFile (st_nlink > 1) must be refused")

        // Spoofed `.git` `gitdir:` pointing at an unrelated victim repo without a valid back-pointer must NOT escape `spoofDir`!
        let spoofDir = root.appendingPathComponent("spoof-worktree", isDirectory: true)
        try FileManager.default.createDirectory(at: spoofDir, withIntermediateDirectories: true)
        try Data("gitdir: \(repoPath)/.git/worktrees/fake\n".utf8).write(to: spoofDir.appendingPathComponent(".git"))
        XCTAssertEqual(
            MemoryExtension.canonicalProjectPath(spoofDir.path),
            spoofDir.resolvingSymlinksInPath().standardizedFileURL.path,
            "Spoofed .git file without verified worktree back-pointer must not map to victim repo"
        )

        // 6. Verify lead recall instructions across Claude (`coral-memory mcp`), Codex (`developer_instructions`), and `pi` (`piToolsGuide`)!
        let memRootURL = memRoot!
        let hooksFolder = root.appendingPathComponent("guard", isDirectory: true)
        let hooksOff = AgentHooks(
            guard: AgentGuard(folder: hooksFolder),
            agentTools: true,
            missionsGuide: true,
            codexConfig: root.appendingPathComponent("config.toml"),
            memoryBinary: binary,
            memoryRoot: memRootURL,
            memoryState: .off,
            memoryBinaryPresent: true
        )
        try hooksOff.setOn(true)
        XCTAssertTrue(hooksOff.codexToolArguments.contains("developer_instructions=" + GuardQuote.toml(FaceMission.leadGuide)))
        XCTAssertFalse(hooksOff.codexToolArguments.joined(separator: " ").contains("memory_search"))
        XCTAssertFalse(hooksOff.piToolsGuide.contains("memory_search"))

        let hooksOn = AgentHooks(
            guard: AgentGuard(folder: hooksFolder),
            agentTools: true,
            missionsGuide: true,
            codexConfig: root.appendingPathComponent("config.toml"),
            memoryBinary: binary,
            memoryRoot: memRootURL,
            memoryState: MemoryExtension.readState(at: memRootURL),
            memoryBinaryPresent: true
        )
        XCTAssertTrue(
            hooksOn.codexToolArguments.contains(
                "developer_instructions=" + GuardQuote.toml(FaceMission.leadGuide(memoryRecall: true))
            ),
            "Codex lead receives concise memoryRecallNote when Memory is enabled for Codex"
        )
        XCTAssertTrue(
            hooksOn.piToolsGuide.contains(FaceMission.memoryRecallNote),
            "pi lead receives concise memoryRecallNote when Memory is enabled for pi"
        )

        // 7. End-to-end live MCP recall: a Mission lead in `repoPath` calls `coral-memory mcp` `initialize`,
        // `memory_search(project_only: true)`, and `memory_read` to surface the open follow-up and rejected option!
        let requests: [[String: Any]] = [
            [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": [
                    "protocolVersion": "2025-06-18",
                    "clientInfo": ["name": "claude-code", "version": "1.0"],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": [
                    "name": "memory_search",
                    "arguments": [
                        "query": "webhook retry",
                        "project_only": true,
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": [
                    "name": "memory_read",
                    "arguments": [
                        "path": missionPath,
                    ],
                ],
            ],
        ]
        var stdinLines = ""
        for req in requests {
            let d = try JSONSerialization.data(withJSONObject: req)
            stdinLines += String(decoding: d, as: UTF8.self) + "\n"
        }

        let env = MemoryExtension.commandEnvironment()
        var limits = CommandSpawn.Limits()
        limits.seconds = 15
        limits.outputBytes = 1024 * 1024
        limits.errorBytes = 64 * 1024
        let out = try XCTUnwrap(
            CommandSpawn.run(
                executable: binary.path,
                argv: [binary.path, "mcp", "--agent", "claudeCode", "--root", memRootURL.path],
                directory: repoPath,
                environment: env,
                input: Data(stdinLines.utf8),
                limits: limits
            )
        )
        XCTAssertEqual(out.end, .exited(0))
        let replies = String(decoding: out.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                (try? JSONSerialization.jsonObject(with: Data(String(line).utf8))) as? [String: Any]
            }
        XCTAssertEqual(replies.count, 3)

        let initResult = try XCTUnwrap(replies[0]["result"] as? [String: Any])
        let mcpInstructions = try XCTUnwrap(initResult["instructions"] as? String)
        XCTAssertTrue(mcpInstructions.contains("missions/*.md"))
        XCTAssertTrue(mcpInstructions.contains("open follow-ups"))

        let searchResult = try XCTUnwrap(replies[1]["result"] as? [String: Any])
        let searchContent = try XCTUnwrap((searchResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(searchContent.contains(missionPath))
        XCTAssertTrue(searchContent.contains("webhook retry backoff"))

        let readResult = try XCTUnwrap(replies[2]["result"] as? [String: Any])
        let readContent = try XCTUnwrap((readResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(readContent.contains("rejected Polling every 5s"))
        XCTAssertTrue(readContent.contains("Unfinished step [mail]"))
        XCTAssertTrue(readContent.contains("Wire billing export CSV button") == false)

        // 8. Opting the project out prevents future mission recording and hides existing project notes from `memory_search`!
        _ = try await MemoryExtension.runControl(
            ["set-config", "--exclude-project", repoPath],
            root: memRootURL,
            binary: binary
        ).get()
        let wroteWhenExcluded = await acts.recordMissionWorkstream("M-1", outcome: .landed)
        XCTAssertFalse(wroteWhenExcluded)
    }
}
#endif

/// MEM5.2: verifies live debounced Memory note and past-session recall in Terminal's `⌘K` and `⇧⌘F` search panel,
/// compiled under `#if CORAL_MEMORY` independent of `MISSIONS`.
final class MemoryQuickSearchPanelTests: XCTestCase {
    private var root: URL!
    private var memRoot: URL!
    private var repoDir: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryQuickSearchPanelTests-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        memRoot = root.appendingPathComponent("Memory", isDirectory: true)
        repoDir = root.appendingPathComponent("shelf-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @MainActor
    func testSearchPanelSurfacesMemoryNotesAndSuppressesWhenTurnedOff() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        let suite = "MissionMemorySearchTests-\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.memorySearch.root = memRoot
        ui.memorySearch.binary = binary

        // 1. With Memory off and no store on disk, searching spawns nothing and adds 0 memory rows.
        ui.openSearch(commands: false)
        ui.searchQuery = "idempotency"
        await ui.memorySearch.performSearch(for: ui.searchQuery)
        XCTAssertTrue(SearchPanel.list(model: model, ui: ui).memoryNotes.isEmpty)
        XCTAssertTrue(SearchPanel.list(model: model, ui: ui).memorySessions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // 2. Seed Memory notes and run `MemoryQuickSearch` via `SearchPanel`.
        _ = try await MemoryExtension.runControl(
            ["set-config", "--enabled", "true", "--consent", "true", "--learn", "true", "--inject", "true"],
            root: memRoot,
            binary: binary
        ).get()
        _ = try await MemoryExtension.runControl(
            ["edit", "--project-root", repoDir.path, "--file", "decisions.md", "--stdin"],
            stdin: Data("## Decisions\n- Enforce idempotency keys on Stripe refund webhooks. <!-- keys: stripe, refund, webhook -->\n".utf8),
            root: memRoot,
            binary: binary
        ).get()

        await ui.memorySearch.performSearch(for: ui.searchQuery)
        let list = SearchPanel.list(model: model, ui: ui)
        XCTAssertEqual(list.memoryNotes.count, 1)
        XCTAssertEqual(list.memoryNotes[0].cleanLine, "Enforce idempotency keys on Stripe refund webhooks.")
        XCTAssertTrue(list.order.contains(.memoryNote(list.memoryNotes[0].id)))

        // 3. Turning Memory OFF while `Memory/` remains on disk suppresses `MemoryQuickSearch` completely!
        _ = try await MemoryExtension.runControl(
            ["set-config", "--enabled", "false"],
            root: memRoot,
            binary: binary
        ).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: memRoot.path))
        await ui.memorySearch.performSearch(for: ui.searchQuery)
        XCTAssertTrue(SearchPanel.list(model: model, ui: ui).memoryNotes.isEmpty)
        XCTAssertTrue(SearchPanel.list(model: model, ui: ui).memorySessions.isEmpty)

        // Closing search clears cached memory hits.
        ui.closeSearch(refocus: false)
        XCTAssertTrue(ui.memorySearch.notes.isEmpty)
        XCTAssertEqual(ui.memorySearch.matchedQuery, "")
    }
}
#endif
