import XCTest
@testable import CoralTerminal

/// Not a unit test: the Swift half of the I2 live proof (`terminal/spikes/perm-live/` in the main tree). It does
/// nothing unless `CORAL_PERM_LIVE_DIR` is set (pass `TEST_RUNNER_CORAL_PERM_LIVE_DIR=<dir>` to xcodebuild).
/// Each run does one step for one agent kind with the real store and guard in `<dir>`, and writes what Coral
/// would add to that agent's start (`plan-<kind>.json`) or what changed (`<step>-<kind>.json`). The harness
/// starts the agents itself with exactly those arguments and that environment.
///
/// - `CORAL_PERM_LIVE_STEP`: `start` (New agents: supa execute_sql, all of supa2 and gh off; start the agent),
///   `mid` (list_tables off for the running agent), `on` (execute_sql back on for it), `restart` (start it again:
///   first as the store does on its own, then with New agents matching the agent's switches).
/// - `CORAL_PERM_LIVE_KIND`: `claudeCode`, `codex`, `copilot`, `openCode` or `shell`.
/// - `CORAL_PERM_LIVE_CODEX`: the Codex executable `CodexHookTrust.resolve` asks (Codex only).
/// - `CORAL_PERM_LIVE_CASE`: `secret` runs the shell secret steps instead (see `secretStep`).
@MainActor
final class PermissionLivePlanTests: XCTestCase {
    private static let ids: [AgentKind: String] = [
        .claudeCode: "11111111-aaaa-4aaa-8aaa-000000000001",
        .codex: "22222222-bbbb-4bbb-8bbb-000000000002",
        .copilot: "33333333-cccc-4ccc-8ccc-000000000003",
        .openCode: "44444444-dddd-4ddd-8ddd-000000000004",
        .shell: "55555555-eeee-4eee-8eee-000000000005",
    ]
    private static let servers: Set<String> = ["supa", "supa2"]
    private static let targets: [(String, PermissionTarget)] = [
        ("supa", .tool("supa")),
        ("supa.execute_sql", .action(server: "supa", name: "execute_sql")),
        ("supa.list_tables", .action(server: "supa", name: "list_tables")),
        ("supa2", .tool("supa2")),
        ("gh", .cli("gh")),
    ]

    func testLiveStep() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["CORAL_PERM_LIVE_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Live plan only: set CORAL_PERM_LIVE_DIR")
        }
        let step = env["CORAL_PERM_LIVE_STEP"] ?? "start"
        let kind = try XCTUnwrap(AgentKind(rawValue: env["CORAL_PERM_LIVE_KIND"] ?? ""), "CORAL_PERM_LIVE_KIND")
        let id = try XCTUnwrap(Self.ids[kind])
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let guardFiles = AgentGuard(folder: dir.appendingPathComponent("guard", isDirectory: true))
        let store = PermissionsStore(fileURL: dir.appendingPathComponent("permissions.json"), guard: guardFiles)
        // One project per kind, so runs of different agents never share a New agents column.
        let project = dir.appendingPathComponent("project-\(kind.rawValue)").path
        var out: [String: Any] = ["step": step, "kind": kind.rawValue, "agentID": id, "project": project]

        if env["CORAL_PERM_LIVE_CASE"] == "secret" {
            try await secretStep(step, kind: kind, id: id, project: project, store: store, guardFiles: guardFiles,
                                 dir: dir, env: env, out: &out)
            return
        }

        switch step {
        case "start":
            // The New agents switches every run starts from.
            store.set(.action(server: "supa", name: "execute_sql"), on: false, column: .newAgents, project: project)
            store.set(.action(server: "supa", name: "list_tables"), on: true, column: .newAgents, project: project)
            store.set(.tool("supa"), on: true, column: .newAgents, project: project)
            store.set(.tool("supa2"), on: false, column: .newAgents, project: project)
            store.set(.cli("gh"), on: false, column: .newAgents, project: project)
            out["plan"] = try await start(store: store, kind: kind, id: id, project: project, guardFiles: guardFiles,
                                          env: env, record: &out)
        case "mid":
            store.set(.action(server: "supa", name: "list_tables"), on: false, column: .agent(id), project: project)
        case "on":
            store.set(.action(server: "supa", name: "execute_sql"), on: true, column: .agent(id), project: project)
        case "restart":
            // 1. A fresh start with nothing else changed: what the store gives the agent on its own.
            let before = store.rules(.agent(id), project: project)
            out["rulesBeforeRestart"] = describe(before)
            out["planAsIs"] = try await start(store: store, kind: kind, id: id, project: project,
                                              guardFiles: guardFiles, env: env, record: &out)
            out["rulesAfterAsIsRestart"] = describe(store.rules(.agent(id), project: project))
            // 2. New agents set to the agent's switches from before, then started again.
            for (_, target) in Self.targets {
                let on: Bool
                switch target {
                case .tool(let server): on = before.isToolOn(server)
                case .action(let server, let name): on = before.isActionChecked(server: server, action: name)
                case .cli(let name): on = before.isCLIOn(name)
                case .secret(let name): on = before.isSecretOn(name)
                }
                store.set(target, on: on, column: .newAgents, project: project)
            }
            out["newAgents"] = describe(store.rules(.newAgents, project: project))
            out["plan"] = try await start(store: store, kind: kind, id: id, project: project, guardFiles: guardFiles,
                                          env: env, record: &out)
        default:
            XCTFail("unknown step \(step)")
            return
        }
        out["rules"] = describe(store.rules(.agent(id), project: project))
        out["rulesFile"] = (try? String(contentsOf: guardFiles.rulesURL(agentID: id), encoding: .utf8)) ?? NSNull()
        out["waitsForNextStart"] = Dictionary(uniqueKeysWithValues: Self.targets.map {
            ($0.0, store.waitsForNextStart($0.1, agent: id, project: project))
        })
        out["strength"] = Dictionary(uniqueKeysWithValues: Self.targets.map {
            ($0.0, PermissionStrength.of($0.1, kind: kind).title)
        })
        let fileName = switch step {
        case "start": "plan-\(kind.rawValue).json"
        case "restart": "plan-\(kind.rawValue)-restart.json"
        default: "\(step)-\(kind.rawValue).json"
        }
        let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys,
                                                                             .withoutEscapingSlashes])
        try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    private func start(store: PermissionsStore, kind: AgentKind, id: String, project: String,
                       guardFiles: AgentGuard, env: [String: String], record: inout [String: Any]) async throws
        -> [String: Any] {
        var trust: CodexHookTrust.Entry?
        if kind == .codex {
            let codex = URL(fileURLWithPath: try XCTUnwrap(env["CORAL_PERM_LIVE_CODEX"], "CORAL_PERM_LIVE_CODEX"))
            trust = await CodexHookTrust.resolve(codex: codex, guard: guardFiles)
            record["codexTrust"] = trust.map { ["key": $0.key, "hash": $0.hash] } ?? NSNull()
        }
        let launch = store.startAgent(id: id, kind: kind, project: project, servers: Self.servers, codexTrust: trust)
        return ["arguments": launch.arguments, "environment": launch.environment, "liveGuard": launch.liveGuard,
                "unsetVariables": launch.unsetVariables]
    }

    // MARK: - Secrets (`CORAL_PERM_LIVE_CASE=secret`)

    private static let testSecret = "CORAL_TEST_SECRET_KEY"
    private static let otherSecret = "CORAL_OTHER_SECRET_KEY"
    private static let secretTargets: [(String, PermissionTarget)] = [
        (testSecret, .secret(testSecret)),
        (otherSecret, .secret(otherSecret)),
    ]
    /// Stands in for the agent's full command line; the harness puts its real argv in its place.
    private static let agentPlaceholder = "<agent>"

    /// The secret steps: `start` (New agents: CORAL_TEST_SECRET_KEY hidden; start the agent), `mid`
    /// (CORAL_OTHER_SECRET_KEY hidden for the running agent), `on` (CORAL_TEST_SECRET_KEY back on for it),
    /// `restart` (`startAgent` again with the same id, nothing else changed). Writes `secret-plan-<kind>.json`,
    /// `secret-mid-<kind>.json`, `secret-on-<kind>.json` or `secret-plan-<kind>-restart.json`, each with the
    /// launch's `unsetVariables` and `command`: `PermissionLaunch.command(["<agent>"] + arguments, unsetting:)`.
    private func secretStep(_ step: String, kind: AgentKind, id: String, project: String, store: PermissionsStore,
                            guardFiles: AgentGuard, dir: URL, env: [String: String], out: inout [String: Any])
        async throws {
        out["case"] = "secret"
        switch step {
        case "start":
            store.set(.secret(Self.testSecret), on: false, column: .newAgents, project: project)
            out["newAgents"] = describe(store.rules(.newAgents, project: project))
            out["plan"] = try await secretStart(store: store, kind: kind, id: id, project: project,
                                                guardFiles: guardFiles, env: env, record: &out)
        case "mid":
            store.set(.secret(Self.otherSecret), on: false, column: .agent(id), project: project)
        case "on":
            store.set(.secret(Self.testSecret), on: true, column: .agent(id), project: project)
        case "restart":
            out["rulesBeforeRestart"] = describe(store.rules(.agent(id), project: project))
            out["newAgents"] = describe(store.rules(.newAgents, project: project))
            out["plan"] = try await secretStart(store: store, kind: kind, id: id, project: project,
                                                guardFiles: guardFiles, env: env, record: &out)
        default:
            XCTFail("unknown step \(step)")
            return
        }
        out["rules"] = describe(store.rules(.agent(id), project: project))
        out["rulesFile"] = (try? String(contentsOf: guardFiles.rulesURL(agentID: id), encoding: .utf8)) ?? NSNull()
        out["enforcement"] = Dictionary(uniqueKeysWithValues: Self.secretTargets.map {
            ($0.0, describe(store.enforcement($0.1, agent: id, project: project)))
        })
        out["waitsForNextStart"] = Dictionary(uniqueKeysWithValues: Self.secretTargets.map {
            ($0.0, store.waitsForNextStart($0.1, agent: id, project: project))
        })
        out["strength"] = Dictionary(uniqueKeysWithValues: Self.secretTargets.map {
            ($0.0, PermissionStrength.of($0.1, kind: kind).title)
        })
        let fileName = switch step {
        case "start": "secret-plan-\(kind.rawValue).json"
        case "restart": "secret-plan-\(kind.rawValue)-restart.json"
        default: "secret-\(step)-\(kind.rawValue).json"
        }
        let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys,
                                                                             .withoutEscapingSlashes])
        try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    private func secretStart(store: PermissionsStore, kind: AgentKind, id: String, project: String,
                             guardFiles: AgentGuard, env: [String: String], record: inout [String: Any]) async throws
        -> [String: Any] {
        var plan = try await start(store: store, kind: kind, id: id, project: project, guardFiles: guardFiles,
                                   env: env, record: &record)
        let arguments = plan["arguments"] as? [String] ?? []
        let unset = plan["unsetVariables"] as? [String] ?? []
        plan["command"] = PermissionLaunch.command([Self.agentPlaceholder] + arguments, unsetting: unset)
        return plan
    }

    private func describe(_ enforcement: PermissionsStore.Enforcement) -> String {
        switch enforcement {
        case .live(let strength): "live(\(strength.title))"
        case .nextStart: "nextStart"
        case .none: "none"
        }
    }

    private func describe(_ rules: PermissionRules) -> [String: Any] {
        ["offTools": rules.offTools.sorted(), "offCLIs": rules.offCLIs.sorted(),
         "offActions": rules.offActions.mapValues { $0.sorted() }, "offSecrets": rules.offSecrets.sorted()]
    }
}
