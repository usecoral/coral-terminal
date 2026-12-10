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
}
