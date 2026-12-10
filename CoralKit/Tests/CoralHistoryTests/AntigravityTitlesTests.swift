@testable import CoralHistory
import SQLite3
import XCTest

/// agy's `conversation_summaries.db` as Antigravity CLI 1.5.26 writes it (2026-12-08), trimmed to the columns read.
final class AntigravityTitlesTests: XCTestCase {
    var home: String!

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "agy-titles-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home + "/conversation_summaries.db", &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT);
            INSERT INTO conversation_summaries VALUES ('6a71c15e-3323-4722-be38-106f1e0e28ac', 'Nano Banana Parallax Site', '');
            INSERT INTO conversation_summaries VALUES ('c2bdc346-f04c-451f-919a-512dd0ef6fc9', '  ', '');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: home)
    }

    func transcript(_ id: String) -> String { "\(home!)/brain/\(id)/.system_generated/logs/transcript_full.jsonl" }

    func testTitleForItsConversation() {
        XCTAssertEqual(AntigravityTitles.title(transcriptAt: transcript("6a71c15e-3323-4722-be38-106f1e0e28ac")),
                       "Nano Banana Parallax Site")
        XCTAssertEqual(SessionStory.sessionTitle(transcriptAt: transcript("6a71c15e-3323-4722-be38-106f1e0e28ac")),
                       "Nano Banana Parallax Site")
    }

    func testNoTitleYetOrUnknownConversation() {
        XCTAssertNil(AntigravityTitles.title(transcriptAt: transcript("c2bdc346-f04c-451f-919a-512dd0ef6fc9")))
        XCTAssertNil(AntigravityTitles.title(transcriptAt: transcript("00000000-0000-0000-0000-000000000000")))
    }

    func testOnlyAgyTranscriptPaths() {
        XCTAssertNil(AntigravityTitles.conversation(transcriptAt: "/Users/a/.claude/projects/x/abc.jsonl"))
        XCTAssertNil(AntigravityTitles.conversation(transcriptAt: "\(home!)/brain/x' OR 1=1/.system_generated/logs/t.jsonl"))
        XCTAssertEqual(AntigravityTitles.conversation(transcriptAt: transcript("ab-12"))?.id, "ab-12")
        XCTAssertEqual(AntigravityTitles.conversation(transcriptAt: transcript("ab-12"))?.home, home)
        // No database there: nil, nothing created.
        XCTAssertNil(AntigravityTitles.title(id: "ab-12", database: home + "/missing.db"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/missing.db"))
    }
}
