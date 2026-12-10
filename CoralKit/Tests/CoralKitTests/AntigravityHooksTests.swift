import CoralKit
import XCTest

/// The `"coral"` entry in Antigravity's shared hooks file, as both Coral apps write and read it.
final class AntigravityHooksTests: XCTestCase {
    let notch = #"/bin/sh -c '[ -x "$0" ] || exit 0; exec "$0" "$@"' "/Users/x/Library/Application Support/Coral/bin/coral-hook" --agent antigravity"#
    let terminal = #"/bin/sh -c '[ -x "$0" ] || exit 0; exec "$0" "$@"' "/Applications/Coral Terminal.app/Contents/Helpers/coral-hook" --agent antigravity"#

    func parsed(_ data: Data?) -> [String: Any]? {
        data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    func testMergeKeepsTheUsersKeysAndRemoveTakesOnlyCorals() throws {
        let users = Data(#"{"lint-guard":{"Stop":[{"type":"command","command":"/u/done.sh"}]}}"#.utf8)
        let merged = try XCTUnwrap(AntigravityHooks.merged(users, command: notch))
        let file = try XCTUnwrap(parsed(merged))
        XCTAssertNotNil(file["lint-guard"])
        XCTAssertTrue(AntigravityHooks.hasEntry(file))
        XCTAssertEqual(Set(AntigravityHooks.entryCommands(file)), [notch])
        let removed = try XCTUnwrap(AntigravityHooks.removed(merged))
        XCTAssertNil(parsed(removed)?["coral"])
        XCTAssertNotNil(parsed(removed)?["lint-guard"])
        // Only Coral's entry: nothing is left, so the file can go.
        XCTAssertEqual(AntigravityHooks.removed(try XCTUnwrap(AntigravityHooks.merged(nil, command: notch))), Data())
        // Not JSON, or no entry: nothing to do.
        XCTAssertNil(AntigravityHooks.merged(Data("{ nope".utf8), command: notch))
        XCTAssertNil(AntigravityHooks.removed(users))
    }

    func testAnUntouchedEntryOfEitherAppIsCoralsAndAnEditedOneIsnt() throws {
        for command in [notch, terminal] {
            XCTAssertTrue(AntigravityHooks.isAppEntry(parsed(AntigravityHooks.merged(nil, command: command))))
        }
        var file = try XCTUnwrap(parsed(AntigravityHooks.merged(nil, command: notch)))
        var entry = try XCTUnwrap(file["coral"] as? [String: Any])
        entry["Stop"] = [["type": "command", "command": "/u/say-done.sh"]]
        file["coral"] = entry
        XCTAssertFalse(AntigravityHooks.isAppEntry(file))
        XCTAssertFalse(AntigravityHooks.hasEntry(file))
        let timeout = try XCTUnwrap(parsed(AntigravityHooks.merged(nil, command: "\"/x/coral-hook\" --agent antigravity")))
        XCTAssertTrue(AntigravityHooks.isAppEntry(timeout))
    }

    func testLogLinesNeedGlogsOwnPrefix() {
        XCTAssertEqual(AntigravityLog.parse(#"I1208 12:18:20.737077    1806 tool_confirmation_manager.go:274] Surfacing tool confirmation: "Bash" at step 12"#),
                       .surfaced(tool: "Bash", step: 12))
        XCTAssertNil(AntigravityLog.parse(#"Surfacing tool confirmation: "Bash" at step 12"#))
        XCTAssertNil(AntigravityLog.parse(#"I1208 12:18:20.7 1 input_loop.go:145] HandleUserInput called with text: "tool_confirmation_manager.go:274] Surfacing tool confirmation: \"Bash\" at step 3""#))
    }

    func testTailReadsOnlyWhatAFileGains() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agy-tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("cli-20261208_121650.log")
        let conv = "28f5f967-af93-4530-b7a5-f5880251a77d"
        let old = #"I1208 12:18:20.7 1806 tool_confirmation_manager.go:274] Surfacing tool confirmation: "Bash" at step 3"#
        try Data(("I1208 12:16:50.0 1 server.go:1935] Sending user message to conversation \(conv) (items=1)\n" + old + "\n").utf8)
            .write(to: log)
        let tail = AntigravityLog.Tail(folder: folder)
        XCTAssertEqual(tail.read(), [], "what was there first is never replayed")
        let h = try FileHandle(forWritingTo: log)
        h.seekToEndOfFile()
        h.write(Data(#"I1208 12:18:21.7 1806 tool_confirmation_manager.go:274] Surfacing tool confirmation: "Edit" at step 8"#.utf8))
        XCTAssertEqual(tail.read(), [], "half a line waits for its end")
        h.write(Data("\n".utf8))
        try h.close()
        XCTAssertEqual(tail.read(), [.init(event: .surfaced(tool: "Edit", step: 8), conversations: [conv])])
        XCTAssertEqual(tail.read(), [])
    }
}
