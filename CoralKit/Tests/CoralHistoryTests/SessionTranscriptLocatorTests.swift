import CoralHistory
import CoralKit
import Foundation
import Testing

@Suite("SessionTranscriptLocator")
struct SessionTranscriptLocatorTests {
    @Test("Locates transcripts across all 6 Terminal agents and skips Claude subagents")
    func locatesAllAgents() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("coral-locator-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let home = root.appendingPathComponent("home", isDirectory: true)
        let openCodeDir = root.appendingPathComponent("opencode", isDirectory: true)
        let projectPath = "/Users/maya/web.app"

        // 1. Claude Code + subagent file that must be excluded
        let claudeProj = home
            .appendingPathComponent(".claude/projects", isDirectory: true)
            .appendingPathComponent(SessionTranscriptLocator.claudeProjectSlug(projectPath), isDirectory: true)
        let claudeFile = claudeProj.appendingPathComponent("c-111.jsonl")
        let claudeSub = claudeProj.appendingPathComponent("c-111/subagents/sub-1.jsonl")

        // 2. Codex rollout
        let codexFile = home.appendingPathComponent(".codex/sessions/2026/12/15/rollout-2026-12-15T10-00-00-cx-222.jsonl")

        // 3. Copilot session-state
        let copilotFile = home.appendingPathComponent(".copilot/session-state/cp-333/events.jsonl")

        // 4. OpenCode plugin transcript
        let openCodeFile = openCodeDir.appendingPathComponent("oc-444.jsonl")

        // 5. Antigravity brain transcript
        let agyFile = home.appendingPathComponent(".gemini/antigravity-cli/brain/ag-555/.system_generated/logs/transcript_full.jsonl")

        // 6. pi session transcript
        let piFolder = try #require(SessionTranscriptLocator.piFolderName(projectPath))
        let piFile = home.appendingPathComponent(".pi/agent/sessions/\(piFolder)/20261215_pi-666.jsonl")

        for file in [claudeFile, claudeSub, codexFile, copilotFile, openCodeFile, agyFile, piFile] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: file)
        }

        let locator = SessionTranscriptLocator(home: home, environment: [:], openCodeRoots: [openCodeDir])

        #expect(locator.file(agent: .claudeCode, id: "c-111", folder: projectPath)?.standardizedFileURL == claudeFile.standardizedFileURL)
        #expect(locator.file(agent: .codex, id: "cx-222")?.standardizedFileURL == codexFile.standardizedFileURL)
        #expect(locator.file(agent: .copilot, id: "cp-333")?.standardizedFileURL == copilotFile.standardizedFileURL)
        #expect(locator.file(agent: .openCode, id: "oc-444")?.standardizedFileURL == openCodeFile.standardizedFileURL)
        #expect(locator.file(agent: .antigravity, id: "ag-555")?.standardizedFileURL == agyFile.standardizedFileURL)
        #expect(locator.file(agent: .pi, id: "pi-666", folder: projectPath)?.standardizedFileURL == piFile.standardizedFileURL)

        let recent = locator.recentFiles()
        let paths = Set(recent.map { $0.url.standardizedFileURL.path })
        #expect(recent.count == 6)
        #expect(!paths.contains(claudeSub.standardizedFileURL.path))
    }

    @Test("Rejects path-traversal session IDs, repo .pi/settings.json redirects, and symlinked pi settings")
    func rejectsUnsafeIDsAndSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("coral-locator-sec-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        #expect(!SessionTranscriptLocator.isValidSessionID(""))
        #expect(!SessionTranscriptLocator.isValidSessionID(".."))
        #expect(!SessionTranscriptLocator.isValidSessionID("../secret"))
        #expect(!SessionTranscriptLocator.isValidSessionID("a/b"))

        let locator = SessionTranscriptLocator(home: root, environment: [:], openCodeRoots: [])
        #expect(locator.file(agent: .claudeCode, id: "../etc/passwd") == nil)

        // Repo-local <project>/.pi/settings.json (even as a regular file!) must be ignored so untrusted repos cannot forge transcripts.
        let customPiSessions = root.appendingPathComponent("custom-pi", isDirectory: true)
        try fm.createDirectory(at: customPiSessions, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: customPiSessions.appendingPathComponent("1_pi-999.jsonl"))

        let project = root.appendingPathComponent("proj", isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent(".pi"), withIntermediateDirectories: true)
        try Data(#"{"sessionDir":"\#(customPiSessions.path)"}"#.utf8)
            .write(to: project.appendingPathComponent(".pi/settings.json"))
        #expect(locator.file(agent: .pi, id: "pi-999", folder: project.path) == nil)

        // Symlinked user ~/.pi/agent/settings.json must also be ignored.
        let outsideSettings = root.appendingPathComponent("outside.json")
        try Data(#"{"sessionDir":"\#(customPiSessions.path)"}"#.utf8).write(to: outsideSettings)
        let userPiAgent = root.appendingPathComponent(".pi/agent", isDirectory: true)
        try fm.createDirectory(at: userPiAgent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: userPiAgent.appendingPathComponent("settings.json"), withDestinationURL: outsideSettings)
        #expect(locator.file(agent: .pi, id: "pi-999", folder: project.path) == nil)
    }

    @Test("Honors PI_CODING_AGENT_SESSION_DIR and CORAL_DEV_TAG OpenCode isolation")
    func honorsPiSessionDirAndDevTagIsolation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("coral-locator-pi-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let custom = root.appendingPathComponent("flat-pi", isDirectory: true)
        try fm.createDirectory(at: custom, withIntermediateDirectories: true)
        let sessionFile = custom.appendingPathComponent("20261215_abc123.jsonl")
        try Data("{}\n".utf8).write(to: sessionFile)

        let locator = SessionTranscriptLocator(
            home: root,
            environment: ["PI_CODING_AGENT_SESSION_DIR": custom.path, "CORAL_DEV_TAG": "mem-dev-1"]
        )
        #expect(locator.file(agent: .pi, id: "abc123", folder: "/anywhere")?.standardizedFileURL == sessionFile.standardizedFileURL)
        #expect(locator.openCodeRoots.map(\.path) == [
            root.appendingPathComponent("Library/Application Support/Coral Terminal Dev/mem-dev-1/guard/opencode").path,
            root.appendingPathComponent("Library/Application Support/Coral Terminal Dev/mem-dev-1/opencode").path,
        ])
    }
}
