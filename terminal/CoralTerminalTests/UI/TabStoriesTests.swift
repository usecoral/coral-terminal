import CoralHistory
import XCTest
@testable import CoralTerminal

@MainActor
final class TabStoriesTests: XCTestCase {
    private func tab(_ title: String = "Search p95", kind: CoralTerminal.AgentKind = .claudeCode,
                     status: AgentStatus = .done) -> TabItem {
        TabItem(id: "t1", projectID: "p", groupID: nil, title: title, kind: kind, agentName: "Claude 1", model: nil,
                branch: "main", status: status, detail: "", last: "the sample's words.", next: "merge PR #217",
                lastSeen: "yesterday 18:40")
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    // MARK: Words

    func testHoverSaysWhereItStoppedAndWhen() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let story = SessionStory(about: "p95", last: "The badge renders on web and tests pass.",
                                 lastAt: now.addingTimeInterval(-86_400))
        let words = StoryWords.hover(tab(), story: story, now: now, calendar: utc)
        XCTAssertTrue(words.hasPrefix("Where it stopped, yesterday "), words)
        XCTAssertTrue(words.hasSuffix(": the badge renders on web and tests pass."), words)
    }

    func testHoverAddsTheStateAndKeepsNamesCapitalized() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let waiting = StoryWords.hover(tab(status: .needsYou), story: SessionStory(last: "README is updated.", lastAt: now),
                                       now: now, calendar: utc)
        XCTAssertEqual(waiting, "Where it stopped, just now: README is updated. Waiting for you.")
        XCTAssertEqual(StoryWords.hover(tab(status: .working), story: SessionStory(about: "x"), now: now),
                       "Working now.")
        XCTAssertEqual(StoryWords.hover(tab(status: .idle), story: SessionStory(about: "x"), now: now), "Nothing said yet.")
    }

    func testHoverWithoutAStoryKeepsTheSampleWords() {
        XCTAssertEqual(StoryWords.hover(tab(), story: nil),
                       "Where it stopped, yesterday 18:40: the sample's words. Next: merge PR #217.")
        XCTAssertEqual(StoryWords.hover(tab(kind: .shell), story: SessionStory(last: "x")),
                       "Where it stopped, yesterday 18:40: the sample's words. Next: merge PR #217.")
    }

    func testTitleIsAboutOnlyWhileTheTabHasItsFirstName() {
        let story = SessionStory(about: "Make /search answer under 200 ms")
        XCTAssertEqual(StoryWords.title(tab(TabNames.newSession), story: story), "Make /search answer under 200 ms")
        XCTAssertEqual(StoryWords.title(tab("Renamed"), story: story), "Renamed")
        XCTAssertEqual(StoryWords.title(tab(TabNames.newSession), story: nil), TabNames.newSession)
    }

    func testRestoreLast() {
        let restart = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(StoryWords.restoreLast(SessionStory(last: "Badge done."), status: .done,
                                              endedAt: restart.addingTimeInterval(-9 * 60), restartAt: restart),
                       "badge done, done 9 min before the restart.")
        XCTAssertEqual(StoryWords.restoreLast(SessionStory(last: "Asked to run rm -rf src/."), status: .needsYou,
                                              endedAt: nil, restartAt: restart),
                       "asked to run rm -rf src/, still waiting for you.")
        XCTAssertEqual(StoryWords.restoreLast(nil, status: .working, endedAt: nil, restartAt: restart),
                       "cut off by the restart.")
        XCTAssertEqual(StoryWords.restoreLast(SessionStory(last: "Fixed, merged."), status: .idle, endedAt: nil,
                                              restartAt: nil), "fixed, merged.")
        XCTAssertNil(StoryWords.restoreLast(nil, status: .idle, endedAt: nil, restartAt: nil))
    }

    func testWhenAndGap() {
        let now = Date(timeIntervalSince1970: 1_800_000_000) // a Friday, 08:00 UTC
        XCTAssertEqual(StoryWords.when(now.addingTimeInterval(-30), now: now, calendar: utc), "just now")
        XCTAssertTrue(StoryWords.when(now.addingTimeInterval(-3600), now: now, calendar: utc).hasPrefix("today "))
        XCTAssertTrue(StoryWords.when(now.addingTimeInterval(-3 * 86_400), now: now, calendar: utc).hasPrefix("Tuesday "))
        XCTAssertFalse(StoryWords.when(now.addingTimeInterval(-30 * 86_400), now: now, calendar: utc).contains(":"))
        XCTAssertEqual(StoryWords.gap(30), "1 min")
        XCTAssertEqual(StoryWords.gap(9 * 60), "9 min")
        XCTAssertEqual(StoryWords.gap(3 * 3600), "3 h")
        XCTAssertEqual(StoryWords.gap(26 * 3600), "1 day")
        XCTAssertEqual(StoryWords.gap(80 * 3600), "3 days")
    }

    func testLowercasedLead() {
        XCTAssertEqual(StoryWords.lowercasedLead("The badge."), "the badge.")
        XCTAssertEqual(StoryWords.lowercasedLead("README is done."), "README is done.")
        XCTAssertEqual(StoryWords.lowercasedLead("I fixed it."), "I fixed it.")
        XCTAssertEqual(StoryWords.lowercasedLead("iOS builds."), "iOS builds.")
        XCTAssertEqual(StoryWords.lowercasedLead("Package.swift has it."), "Package.swift has it.")
        XCTAssertEqual(StoryWords.lowercasedLead("I'll merge after CI passes."), "I'll merge after CI passes.")
        XCTAssertEqual(StoryWords.lowercasedLead("I\u{2019}m on it."), "I\u{2019}m on it.")
    }

    // MARK: Reading

    func testReadsOnceUntilTheFileChangesAndForgets() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let id = "ses_abc123"
        let oc = home.appending(path: "oc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oc, withIntermediateDirectories: true)
        let file = oc.appending(path: "\(id).jsonl")
        try #"{"oc":1,"ts":1000,"type":"user","text":"Seed the data"}"#.write(to: file, atomically: true, encoding: .utf8)

        let reads = Counter()
        let stories = TabStories(files: SessionFiles(home: home, openCodeRoots: [home.appending(path: "none"), oc])) {
            reads.add()
            return SessionStory.read(transcriptAt: $0, working: $1)
        }
        var working = true
        stories.locate = { $0 == "t1" ? .init(kind: .openCode, id: id, folder: nil, working: working) : nil }
        await stories.refresh("t1")?.value
        XCTAssertEqual(stories.stories["t1"]?.about, "Seed the data")
        XCTAssertNil(stories.stories["t1"]?.last, "a turn at work hasn't stopped")
        await stories.refresh("t1")?.value
        XCTAssertEqual(reads.value, 1, "an unchanged file isn't read again")
        working = false
        await stories.refresh("t1")?.value
        XCTAssertEqual(stories.stories["t1"]?.last, ConversationReader.noReply, "a turn no longer at work stopped")
        XCTAssertEqual(reads.value, 2, "a state change reads again")

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"oc\":1,\"ts\":2000,\"type\":\"assistant\",\"text\":\"Seeded 40 rows.\"}".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        await stories.refresh("t1")?.value
        XCTAssertEqual(stories.stories["t1"]?.last, "Seeded 40 rows.")
        XCTAssertEqual(reads.value, 3)

        XCTAssertNil(stories.refresh("other"), "a tab with no session reads nothing")
        stories.forget("t1")
        XCTAssertNil(stories.stories["t1"])
    }

    func testANewSessionDropsTheOldStory() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let oc = home.appending(path: "oc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oc, withIntermediateDirectories: true)
        try #"{"oc":1,"ts":1000,"type":"user","text":"Old work"}"#.write(to: oc.appending(path: "ses_old.jsonl"),
                                                                       atomically: true, encoding: .utf8)
        let stories = TabStories(files: SessionFiles(home: home, openCodeRoots: [oc]))
        var id: String? = "ses_old"
        stories.locate = { _ in id.map { .init(kind: .openCode, id: $0, folder: nil) } }
        await stories.refresh("t1")?.value
        XCTAssertEqual(stories.stories["t1"]?.about, "Old work")

        id = "ses_new" // no file yet, as after /clear
        await stories.refresh("t1")?.value
        XCTAssertNil(stories.stories["t1"], "the old conversation's words go")

        id = "ses_old"
        await stories.refresh("t1")?.value
        id = nil // the agent left the tab
        stories.refresh("t1")
        XCTAssertNil(stories.stories["t1"])
    }

    func testFilesForEveryAgent() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let copilot = home.appending(path: ".copilot/session-state/074f8cf5-5825", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copilot, withIntermediateDirectories: true)
        try Data().write(to: copilot.appending(path: "events.jsonl"))
        let files = SessionFiles(home: home, openCodeRoots: [])
        XCTAssertEqual(files.file(kind: .copilot, id: "074f8cf5-5825", folder: nil)?.lastPathComponent, "events.jsonl")
        XCTAssertNil(files.file(kind: .copilot, id: "../etc", folder: nil))
        XCTAssertNil(files.file(kind: .openCode, id: "ses_x", folder: nil))
        XCTAssertNil(files.file(kind: .shell, id: "x", folder: nil))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
