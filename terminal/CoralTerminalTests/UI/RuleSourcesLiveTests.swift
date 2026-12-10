import XCTest
@testable import CoralTerminal

/// Not a unit test: the Swift half of F.8's live proof. It does nothing unless `CORAL_RULES_LIVE_DIR` is set (pass
/// `TEST_RUNNER_CORAL_RULES_LIVE_DIR=<dir>` to xcodebuild). With the real store and guard in `<dir>` and the
/// company's rules read from `<dir>/managed.plist` (the same reader `-SampleManagedRules` uses), it starts one
/// Claude Code agent and writes what Coral adds to its start to `<dir>/plan.json`. The caller then runs Claude Code
/// with exactly those arguments and that environment.
@MainActor
final class RuleSourcesLiveTests: XCTestCase {
    static let agentID = "f8f8f8f8-aaaa-4aaa-8aaa-000000000008"

    func testLiveStart() throws {
        guard let path = ProcessInfo.processInfo.environment["CORAL_RULES_LIVE_DIR"], !path.isEmpty else {
            throw XCTSkip("Live only: set CORAL_RULES_LIVE_DIR")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let managed = ManagedRules.read(file: dir.appendingPathComponent("managed.plist"))
        let store = PermissionsStore(fileURL: dir.appendingPathComponent("permissions.json"),
                                     guard: AgentGuard(folder: dir.appendingPathComponent("guard", isDirectory: true)),
                                     managed: { managed })
        let launch = store.startAgent(id: Self.agentID, kind: .claudeCode, project: dir.appendingPathComponent("work").path,
                                      servers: [], codexTrust: nil)
        let rules = try String(contentsOf: AgentGuard(folder: dir.appendingPathComponent("guard", isDirectory: true))
            .rulesURL(agentID: Self.agentID), encoding: .utf8)
        let plan: [String: Any] = [
            "managed": String(describing: managed),
            "arguments": launch.arguments,
            "environment": launch.environment,
            "unsetVariables": launch.unsetVariables,
            "liveGuard": launch.liveGuard,
            "rules": rules,
        ]
        let data = try JSONSerialization.data(withJSONObject: plan, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent("plan.json"))
    }
}
