import XCTest
@testable import CoralTerminal

/// Codex's trust entry for the guard hook: the `-c` values, reading `hooks/list`, and the cache. Codex itself is
/// never started here.
final class CodexHookTrustTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexHookTrustTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testHookCommandAndOverride() {
        let guardFiles = AgentGuard(folder: URL(fileURLWithPath: "/A B/it's/guard"))
        XCTAssertEqual(CodexHookTrust.hookCommand(guard: guardFiles), #"/bin/sh '/A B/it'\''s/guard/guard.sh' codex"#)
        XCTAssertEqual(CodexHookTrust.hookOverride(guard: guardFiles),
                       #"hooks.PreToolUse=[{matcher="*",hooks=[{type="command","#
                        + #"command="/bin/sh '/A B/it'\\''s/guard/guard.sh' codex",timeout=30}]}]"#)
    }

    /// A trimmed `hooks/list` answer: the user's own hook first, then two from session flags.
    private let fixture = #"""
    {"id":2,"result":{"data":[{"cwd":"/","errors":[],"warnings":[],"hooks":[
      {"key":"/Users/me/.codex/hooks.json:pre_tool_use:0:0","eventName":"preToolUse","handlerType":"command",
       "command":"x","source":"user","currentHash":"sha256:user","trustStatus":"trusted","enabled":true},
      {"key":"/<session-flags>/config.toml:session_start:0:0","eventName":"sessionStart","handlerType":"command",
       "command":"y","source":"sessionFlags","currentHash":"sha256:start","trustStatus":"untrusted","enabled":true},
      {"key":"/<session-flags>/config.toml:pre_tool_use:0:0","eventName":"preToolUse","handlerType":"command",
       "command":"/bin/sh '/g/guard.sh' codex","source":"sessionFlags","currentHash":"sha256:076c19",
       "trustStatus":"untrusted","enabled":true}
    ]}]}}
    """#

    func testParseFindsTheSessionPreToolUseHook() {
        let expected = CodexHookTrust.Entry(key: "/<session-flags>/config.toml:pre_tool_use:0:0", hash: "sha256:076c19")
        XCTAssertEqual(CodexHookTrust.parse(hooksList: Data(fixture.utf8)), expected)
        // The bare result works too.
        let object = try? JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any]
        let result = try? JSONSerialization.data(withJSONObject: object?["result"] ?? [:])
        XCTAssertEqual(CodexHookTrust.parse(hooksList: result ?? Data()), expected)
    }

    func testParseWithoutTheHookIsNil() {
        XCTAssertNil(CodexHookTrust.parse(hooksList: Data(#"{"id":2,"result":{"data":[{"cwd":"/","hooks":[]}]}}"#.utf8)))
        XCTAssertNil(CodexHookTrust.parse(hooksList: Data(#"{"id":2,"error":{"code":-1,"message":"no"}}"#.utf8)))
        XCTAssertNil(CodexHookTrust.parse(hooksList: Data("not json".utf8)))
        let userOnly = fixture.replacingOccurrences(of: #""source":"sessionFlags""#, with: #""source":"user""#)
        XCTAssertNil(CodexHookTrust.parse(hooksList: Data(userOnly.utf8)))
    }

    func testCacheKeyFollowsCodexAndTheHook() throws {
        let codex = root.appendingPathComponent("codex")
        try Data("v1".utf8).write(to: codex)
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        let key = try XCTUnwrap(CodexHookTrust.cacheKey(codex: codex, guard: guardFiles))
        XCTAssertTrue(key.hasPrefix(codex.path + "\n2\n"))
        XCTAssertTrue(key.hasSuffix(CodexHookTrust.hookOverride(guard: guardFiles)))
        XCTAssertEqual(CodexHookTrust.cacheKey(codex: codex, guard: guardFiles), key)

        let other = AgentGuard(folder: root.appendingPathComponent("other"))
        XCTAssertNotEqual(CodexHookTrust.cacheKey(codex: codex, guard: other), key)
        try Data("version 2".utf8).write(to: codex)
        XCTAssertNotEqual(CodexHookTrust.cacheKey(codex: codex, guard: guardFiles), key)
        XCTAssertNil(CodexHookTrust.cacheKey(codex: root.appendingPathComponent("missing"), guard: guardFiles))
    }

    func testCacheRoundTripKeepsOneEntryPerCodex() throws {
        let codex = root.appendingPathComponent("codex")
        try Data("v1".utf8).write(to: codex)
        let guardFiles = AgentGuard(folder: root.appendingPathComponent("guard"))
        let first = try XCTUnwrap(CodexHookTrust.cacheKey(codex: codex, guard: guardFiles))
        XCTAssertNil(CodexHookTrust.cached(cacheKey: first, guard: guardFiles))

        let entry = CodexHookTrust.Entry(key: "k", hash: "sha256:1")
        CodexHookTrust.remember(entry, cacheKey: first, guard: guardFiles)
        XCTAssertEqual(CodexHookTrust.cached(cacheKey: first, guard: guardFiles), entry)
        let file = CodexHookTrust.cacheURL(guard: guardFiles)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)

        try Data("version 2".utf8).write(to: codex)
        let second = try XCTUnwrap(CodexHookTrust.cacheKey(codex: codex, guard: guardFiles))
        XCTAssertNil(CodexHookTrust.cached(cacheKey: second, guard: guardFiles))
        let newer = CodexHookTrust.Entry(key: "k", hash: "sha256:2")
        CodexHookTrust.remember(newer, cacheKey: second, guard: guardFiles)
        XCTAssertEqual(CodexHookTrust.cached(cacheKey: second, guard: guardFiles), newer)
        XCTAssertNil(CodexHookTrust.cached(cacheKey: first, guard: guardFiles))
    }
}
