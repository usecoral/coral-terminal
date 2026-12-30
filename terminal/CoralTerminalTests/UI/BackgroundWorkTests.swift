import XCTest
@testable import CoralTerminal

/// Figma BG-A: what an agent left running after its turn ended, as a tab carries and shows it.
final class BackgroundWorkTests: XCTestCase {
    private func tab(_ status: AgentStatus, kind: AgentKind = .claudeCode) -> TabItem {
        TabItem(id: "t", projectID: "p", groupID: nil, title: "t", kind: kind, agentName: "Claude 1", model: nil,
                branch: "main", status: status, detail: "", last: "", next: nil, lastSeen: "")
    }

    /// As `BackgroundWork.init(_: AgentBackgroundEvent)` builds it: the bundle has its own copy of TerminalKit's types.
    private func work(_ kinds: [String]) -> BackgroundWork? {
        guard !kinds.isEmpty else { return nil }
        return BackgroundWork(turnEnded: Date(timeIntervalSince1970: 1), tasks: kinds.enumerated().map {
            .init(id: "\($0.offset)", kind: .init($0.element), label: "task \($0.offset)", since: Date(timeIntervalSince1970: 2))
        })
    }

    func testClaudeCodesKindsBecomeOurs() throws {
        let work = try XCTUnwrap(work(["subagent", "shell", "monitor", "workflow"]))
        XCTAssertEqual(work.tasks.map(\.kind), [.agent, .shell, .monitor, .other("workflow")])
        XCTAssertEqual(work.tasks.map(\.kind.name), ["Agent", "Shell", "Monitor", "Workflow"])
        XCTAssertEqual(BackgroundWork.Task.Kind("teammate"), .agent)
    }

    func testWordsForTheRowAndVoiceOver() throws {
        let work = try XCTUnwrap(work(["subagent", "shell", "shell", "monitor"]))
        XCTAssertEqual(work.count, "4 running")
        XCTAssertEqual(work.spokenKinds, "1 agent, 2 shells, 1 monitor")
    }

    /// Only a working agent shows it: done, needs you or a shell never do.
    func testOnlyAWorkingAgentIsInBackground() {
        for status in [AgentStatus.done, .needsYou, .idle] {
            var item = tab(status)
            item.background = work(["shell"])
            XCTAssertNil(item.inBackground, "\(status)")
        }
        var item = tab(.working)
        XCTAssertNil(item.inBackground)
        item.background = work(["shell"])
        XCTAssertEqual(item.inBackground?.tasks.count, 1)
        var shell = tab(.working, kind: .shell)
        shell.background = work(["shell"])
        XCTAssertNil(shell.inBackground)
    }

    // MARK: Left open (BG-D)

    private func open(_ ended: TimeInterval, port: Int? = 3000, link: Bool = false) -> BackgroundWork {
        var tasks: [BackgroundWork.Task] = []
        if link { tasks.append(.init(id: "a", kind: .init("artifact"), label: "Artifact", since: .distantPast, link: URL(string: "https://claude.ai/artifact/x"))) }
        tasks.append(.init(id: "s", kind: .init(port == nil ? "shell" : "server"), label: "npm run dev", since: .distantPast, port: port))
        return BackgroundWork(turnEnded: Date(timeIntervalSince1970: ended), tasks: tasks)
    }

    func testADoneTabShowsWhatItLeftOpen() {
        var item = tab(.done)
        item.background = open(1, link: true)
        XCTAssertNil(item.inBackground)
        XCTAssertEqual(item.leftOpen?.open.compactMap(\.short), [":3000", "Artifact"], "servers first")
        XCTAssertEqual(item.leftOpen?.open.map(\.spoken), ["server on port 3000", "artifact"])
        item.status = .working
        XCTAssertNil(item.inBackground, "nothing it goes on from")
        XCTAssertNil(item.leftOpen)
    }

    func testAShellsOutputFileNamesIt() {
        XCTAssertEqual(ShellServers.id(output: "/private/tmp/claude-501/-Users-me-app/abc/tasks/bf6o11kk7.output"), "bf6o11kk7")
        for path in ["/dev/null", "/tmp/bf6.output", "/tmp/tasks/.output", "/tmp/tasks/x.log"] {
            XCTAssertNil(ShellServers.id(output: path), path)
        }
    }

    /// A real listener: a shell printing to its task's file, with a child that serves.
    func testAListeningShellIsFound() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "left-open-\(UUID().uuidString)/tasks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let output = folder.appending(path: "srv1.output")
        try Data().write(to: output)
        let port = Int.random(in: 20_000..<40_000)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/usr/bin/nc -lk 127.0.0.1 \(port); true"]
        shell.standardOutput = try FileHandle(forWritingTo: output)
        shell.standardInput = FileHandle.nullDevice
        try shell.run()
        defer {
            for pid in ListeningPorts.tree(shell.processIdentifier).reversed() { kill(pid, SIGTERM) }
        }
        var found: ShellServers.Found?
        for _ in 0..<50 where found?.ports.isEmpty != false {
            try await Task.sleep(for: .milliseconds(100))
            found = ShellServers.look(under: getpid())
        }
        XCTAssertEqual(found?.ports["srv1"], port)
        XCTAssertEqual(found?.alive.contains("srv1"), true)
    }

    func testAnArtifactsTitleComesFromItsPublish() throws {
        let link = try XCTUnwrap(URL(string: "https://claude.ai/artifact/abc"))
        let answer = #"{"title":"Checkout \u202eflow","url":"https://claude.ai/artifact/abc"}"#
        let line = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["content": [
            ["type": "tool_result", "content": [["type": "text", "text": answer]]]]]] as [String: Any])
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        try (line + Data("\n".utf8)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(ArtifactTitle.find(link, inSession: file.path), "Checkout flow")
        XCTAssertNil(ArtifactTitle.find(try XCTUnwrap(URL(string: "https://claude.ai/artifact/abd")), inSession: file.path))
    }
}
