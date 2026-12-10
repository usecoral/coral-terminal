import CoralHistory
import CoralKit
import XCTest

final class SessionStoryTests: XCTestCase {
    func json(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }
    func parse(_ l: [String]) -> [JSONValue] { Transcript.lines(Data(l.joined(separator: "\n").utf8)) }
    func story(_ l: [String]) -> SessionStory {
        SessionStory.story(head: nil, tail: parse(l))
    }

    // Claude Code
    func prompt(_ text: String, ts: String = "2026-10-07T14:00:00.000Z") -> String {
        #"{"type":"user","timestamp":"\#(ts)","message":{"role":"user","content":\#(json(text))}}"#
    }
    func reply(_ text: String, id: String = "m1", ts: String = "2026-10-07T14:00:10.000Z") -> String {
        #"{"type":"assistant","timestamp":"\#(ts)","message":{"id":"\#(id)","model":"claude-opus-4-8","content":[{"type":"text","text":\#(json(text))}],"usage":{"output_tokens":0}}}"#
    }

    func testClaudeTitleWinsOverFirstPromptAndLastIsNewestReplysFirstSentence() {
        let s = story([
            prompt("Get /search p95 under 200 ms"),
            reply("Looking at the query plan."),
            #"{"type":"ai-title","aiTitle":"Search p95 under 200 ms","sessionId":"s"}"#,
            prompt("and the badge?", ts: "2026-10-07T14:01:00.000Z"),
            reply("The badge renders on web and tests pass. I also cleaned up two imports.", id: "m2",
                  ts: "2026-10-07T14:02:00.000Z"),
        ])
        XCTAssertEqual(s.about, "Search p95 under 200 ms")
        XCTAssertEqual(s.last, "The badge renders on web and tests pass.")
        XCTAssertEqual(s.lastAt, ISO8601DateFormatter.withFractions.date(from: "2026-10-07T14:02:00.000Z"))
    }

    func testClaudeCustomTitleAndNoReplyYet() {
        let s = story([
            prompt("fix the flaky auth test"),
            #"{"type":"ai-title","aiTitle":"Flaky auth test"}"#,
            #"{"type":"custom-title","customTitle":"Auth flake"}"#,
        ])
        XCTAssertEqual(s.about, "Auth flake")
        XCTAssertNil(s.last)
        XCTAssertNil(s.lastAt)
    }

    func testFirstPromptFromTheHeadWhenTheTailStartsMidSession() {
        let s = SessionStory.story(head: parse([prompt("Make the login test pass 10 of 10 runs")]),
                                   tail: parse([reply("Fixed, merged.")]))
        XCTAssertEqual(s.about, "Make the login test pass 10 of 10 runs")
        XCTAssertEqual(s.last, "Fixed, merged.")
    }

    func testSlashCommandsAreSkippedForAboutAndATitleInTheHeadCounts() {
        let s = story([prompt("/model sonnet"), prompt("Fix the flaky auth test"), reply("On it.")])
        XCTAssertEqual(s.about, "Fix the flaky auth test")
        XCTAssertEqual(story([prompt("/clear")]).about, "/clear", "only a slash command: still something")
        let titled = SessionStory.story(head: parse([prompt("x"), #"{"type":"custom-title","customTitle":"Auth flake"}"#]),
                                        tail: parse([reply("Done.")]))
        XCTAssertEqual(titled.about, "Auth flake", "a title written early is found in the head")
    }

    func testCodexRollout() {
        func event(_ payload: String, at ts: String = "2026-10-07T20:00:00.000Z") -> String {
            #"{"timestamp":"\#(ts)","type":"event_msg","payload":\#(payload)}"#
        }
        func item(_ item: String, at ts: String = "2026-10-07T20:00:00.000Z") -> String {
            event(#"{"type":"item_completed","item":\#(item)}"#, at: ts)
        }
        let s = story([
            event(#"{"type":"task_started","turn_id":"t"}"#),
            item(#"{"type":"UserMessage","content":[{"type":"text","text":"Show p95 in the README"}]}"#),
            item(#"{"type":"AgentMessage","content":[{"type":"Text","text":"**Done:** the badge is in README.md. Tests pass."}],"phase":"final_answer"}"#,
                 at: "2026-10-07T20:00:40.000Z"),
            event(#"{"type":"task_complete","duration_ms":42000}"#, at: "2026-10-07T20:00:41.000Z"),
        ])
        XCTAssertEqual(s.about, "Show p95 in the README")
        XCTAssertEqual(s.last, "Done: the badge is in README.md.")
    }

    func testCopilotEvents() {
        func ev(_ type: String, _ data: String, at ts: String = "2026-10-09T12:45:19.101Z") -> String {
            #"{"type":"\#(type)","data":\#(data),"id":"e","timestamp":"\#(ts)","parentId":null}"#
        }
        let s = story([
            ev("session.start", #"{"sessionId":"s1","context":{"cwd":"/w"}}"#),
            ev("user.message", #"{"content":"Check the build"}"#),
            ev("assistant.message", #"{"content":"","toolRequests":[{}]}"#),
            ev("assistant.message", #"{"content":"It builds! Two warnings left."}"#),
            ev("assistant.turn_end", #"{"turnId":"1"}"#),
        ])
        XCTAssertEqual(s.about, "Check the build")
        XCTAssertEqual(s.last, "It builds!")
    }

    func testOpenCodeAndAFailureCountsAsLast() {
        func oc(_ type: String, _ rest: String = "", at ts: Int) -> String {
            #"{"oc":1,"ts":\#(ts),"type":"\#(type)"\#(rest)}"#
        }
        let s = story([
            oc("user", #","text":"Run the migrations""#, at: 1_000),
            oc("assistant", #","text":"Ran 3 migrations.""#, at: 2_000),
            oc("stop", at: 2_001),
            oc("user", #","text":"Seed the data""#, at: 3_000),
            oc("tool", #","tool":"bash","title":"npm run seed","files":[]"#, at: 3_100),
            oc("user", #","text":"Hello?""#, at: 4_000),
        ])
        XCTAssertEqual(s.about, "Run the migrations")
        XCTAssertEqual(s.last, ConversationReader.noReply)
        XCTAssertEqual(s.lastAt, Date(timeIntervalSince1970: 4))
    }

    func testSentence() {
        XCTAssertEqual(SessionStory.sentence("Bumped to 1.5 and ran it. Then more."), "Bumped to 1.5 and ran it.")
        XCTAssertEqual(SessionStory.sentence("Use a cache, e.g. Redis. Then more."), "Use a cache, e.g. Redis.")
        XCTAssertEqual(SessionStory.sentence("Edited `src/a.swift`. Done."), "Edited src/a.swift.")
        XCTAssertEqual(SessionStory.sentence("## Summary\n\n- Fixed the [login](https://x.y) test\n- More"),
                       "Fixed the login test")
        XCTAssertEqual(SessionStory.sentence("Here is what changed:\n1. Moved the cache\n2. Added a test"),
                       "Here is what changed: Moved the cache")
        XCTAssertEqual(SessionStory.sentence("```swift\nlet x = 1\n```"), "let x = 1")
        XCTAssertEqual(SessionStory.sentence("```swift\nlet x = try await fetch()\n```\nThat fixes the race. More."),
                       "That fixes the race.")
        XCTAssertEqual(SessionStory.sentence("No end mark here"), "No end mark here")
        XCTAssertNil(SessionStory.sentence("  \n\n "))
        let long = String(repeating: "word ", count: 60) + "end."
        let cut = SessionStory.sentence(long)!
        XCTAssertLessThanOrEqual(cut.count, SessionStory.lastMax)
        XCTAssertTrue(cut.hasSuffix("word…"))
    }

    func testAboutIsOneShortLine() {
        XCTAssertEqual(SessionStory.about("Fix the bug\nin auth.ts\n\nand more context"), "Fix the bug in auth.ts")
        XCTAssertEqual(SessionStory.about(#"<pasted_content id="1">\#nhello there\#n</pasted_content>"#), "hello there")
        let long = String(repeating: "abc ", count: 40)
        XCTAssertLessThanOrEqual(SessionStory.about(long)!.count, SessionStory.aboutMax)
        XCTAssertNil(SessionStory.about("   "))
        let slash = "/search p95 is slow on the dashboard and needs to be under 200 ms for every region we serve today"
        XCTAssertTrue(SessionStory.about(slash)!.hasPrefix("/search p95"), "only the end is trimmed")
        XCTAssertTrue(SessionStory.about("[WIP] " + slash)!.hasPrefix("[WIP] /search"))
    }

    func testReadsAFileAndAnUnreadableOneIsNil() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "s.jsonl")
        try [prompt("Write the docs"), reply("Wrote 3 pages. Review them.")].joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionStory.read(transcriptAt: file.path),
                       SessionStory(about: "Write the docs", last: "Wrote 3 pages.",
                                    lastAt: ISO8601DateFormatter.withFractions.date(from: "2026-10-07T14:00:10.000Z")))
        XCTAssertNil(SessionStory.read(transcriptAt: dir.appending(path: "none.jsonl").path))
    }
}

private extension ISO8601DateFormatter {
    static var withFractions: ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }
}
