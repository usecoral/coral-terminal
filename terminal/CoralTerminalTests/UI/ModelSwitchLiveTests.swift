import CoralHistory
import XCTest
@testable import CoralTerminal

/// The driver on a real Claude Code or Codex in a tmux pane: `TEST_RUNNER_CORAL_LIVE_PANE="socket pane"` with
/// `TEST_RUNNER_CORAL_LIVE_KIND=claudeCode|codex`. Skipped without them. For a look after an agent's update.
@MainActor
final class ModelSwitchLiveTests: XCTestCase {
    nonisolated private static func tmux(_ socket: String, _ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/tmux")
        process.arguments = ["-L", socket] + arguments
        process.standardOutput = pipe
        try? process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }

    func testARealAgent() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let where_ = env["CORAL_LIVE_PANE"]?.split(separator: " ").map(String.init), where_.count == 2,
              let kind = env["CORAL_LIVE_KIND"].flatMap(AgentKind.init(rawValue:)) else { throw XCTSkip("no live agent") }
        let (socket, pane) = (where_[0], where_[1])
        let seams = ModelSwitch.Seams(
            screen: { Self.tmux(socket, ["capture-pane", "-p", "-t", pane]) },
            type: { text in
                _ = Self.tmux(socket, ["set-buffer", "-b", pane, text])
                _ = Self.tmux(socket, ["paste-buffer", "-p", "-b", pane, "-t", pane])
                try? await Task.sleep(for: .milliseconds(200))
                _ = Self.tmux(socket, ["send-keys", "-t", pane, "Enter"])
                return true
            },
            press: { key in
                let name = switch key {
                case .up: "Up"
                case .down: "Down"
                case .left: "Left"
                case .right: "Right"
                case .enter: "Enter"
                case .escape: "Escape"
                case .session: "s"
                case .space: "Space"
                case .backspace: "BSpace"
                }
                _ = Self.tmux(socket, ["send-keys", "-t", pane, name])
                return true
            },
            sleep: { try? await Task.sleep(for: $0) })
        var now = kind == .codex ? SessionModel(name: "GPT-6.3-Astra", effort: "medium") : SessionModel(name: "Sonnet 5.6", effort: "medium")
        let picks: [(ModelChange.To, String?)] = kind == .codex
            ? [(.effort("high"), "high"), (.effort("ultra"), "ultra"), (.model(ModelOption(id: "l", name: "GPT-5.6-Luna", efforts: ["low", "medium", "high", "xhigh", "max"])), "medium"),
               (.model(ModelOption(id: "a", name: "GPT-6.3-Astra", efforts: Effort.order)), "medium"), (.effort("low"), "low")]
            : [(.effort("max"), "max"), (.effort("low"), "low"), (.model(ModelOption(id: "o", name: "Opus 5.6")), nil),
               (.effort("xhigh"), "xhigh"), (.model(ModelOption(id: "h", name: "Haiku 5.5")), nil)]
        // Words left in the prompt by the run's setup: `CORAL_LIVE_PROMPT=draft|suggestion`.
        if let words = env["CORAL_LIVE_PROMPT"] {
            let before = seams.screen()
            let only = await ModelSwitch.onlySuggests(kind, seams: seams)
            XCTAssertEqual(only, words == "suggestion", before ?? "")
            if words == "draft" { return XCTAssertEqual(seams.screen(), before) }
        }
        for (to, effort) in picks {
            var outcome = await ModelSwitch.run(ModelChange(to: to), kind: kind, now: now, seams: seams)
            print("LIVE", to, outcome)
            if outcome == .asks {
                outcome = await ModelSwitch.run(ModelChange(to: to, confirmed: true), kind: kind, now: now, seams: seams)
                print("LIVE yes", outcome)
            }
            guard case .done(let next) = outcome else { return XCTFail("\(to): \(outcome)\n\(seams.screen() ?? "")") }
            if let effort { XCTAssertEqual(next.effort, effort) }
            if case .model(let option) = to { XCTAssertEqual(next.name, option.name) }
            now = next
        }
        let missing = await ModelSwitch.run(ModelChange(to: .model(ModelOption(id: "x", name: "Nope 1"))), kind: kind, now: now, seams: seams)
        XCTAssertEqual(missing, .failed)
        XCTAssertTrue(ChatLive.inputEmpty(kind, screen: seams.screen() ?? ""), seams.screen() ?? "")
    }
}
