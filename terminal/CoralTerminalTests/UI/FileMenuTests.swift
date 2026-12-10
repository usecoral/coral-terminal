@testable import CoralTerminal
import Foundation
import XCTest

/// T5.13 @ files in Chat, the pure parts: the `@` word at the caret, ranking, files that hold secrets, the chip's
/// text, and the chips as each agent takes them.
@MainActor
final class FileMenuTests: XCTestCase {
    func testTheWordAtTheCaretStartsWithAnAtAfterASpace() {
        XCTAssertEqual(FileMenu.query(in: "@que", caret: 4), FileMenu.Query(range: NSRange(location: 0, length: 4), word: "que"))
        XCTAssertEqual(FileMenu.query(in: "look at @src/qu please", caret: 15),
                       FileMenu.Query(range: NSRange(location: 8, length: 7), word: "src/qu"))
        // The caret inside the word: the word is what is before it; the range runs to the word's end.
        XCTAssertEqual(FileMenu.query(in: "@query", caret: 3), FileMenu.Query(range: NSRange(location: 0, length: 6), word: "qu"))
        XCTAssertEqual(FileMenu.query(in: "@", caret: 1), FileMenu.Query(range: NSRange(location: 0, length: 1), word: ""))
        XCTAssertNil(FileMenu.query(in: "me@mail.com", caret: 11))
        XCTAssertNil(FileMenu.query(in: "@que ry", caret: 7))
        XCTAssertNil(FileMenu.query(in: "plain", caret: 5))
    }

    private func entries(_ paths: [String]) -> [FileMenu.Entry] { ProjectFiles.entries(paths) }

    func testChangedFirstThenBestMatchThenShorterPathAndFoldersLast() {
        let all = entries(["docs/queryPlan.md", "src/search/queryCache.ts", "src/search/query.ts", "supabase/queries/a.sql",
                           "README.md"])
        let result = FileMenu.result(word: "que", entries: all, changed: ["src/search/query.ts": (38, 12)])
        XCTAssertEqual(result.files.map(\.entry.path), ["src/search/query.ts", "docs/queryPlan.md", "src/search/queryCache.ts"])
        XCTAssertEqual(result.files.first?.hits, [0, 1, 2])
        XCTAssertEqual(result.files.first?.changes?.added, 38)
        XCTAssertEqual(result.folders.map(\.entry.path), ["supabase/queries"])
        XCTAssertEqual(result.matched, 3)
        XCTAssertEqual(result.total, 5)
        // Letters in order, and a word with "/" matches the path.
        XCTAssertEqual(FileMenu.result(word: "qct", entries: all, changed: [:]).files.map(\.entry.path), ["src/search/queryCache.ts"])
        XCTAssertEqual(FileMenu.result(word: "search/q", entries: all, changed: [:]).files.count, 2)
    }

    func testSecretFilesShowOnlyWhenTypedInFull() {
        let all = entries([".env", ".env.local", "certs/server.pem", "id_ed25519", "env.ts"])
        XCTAssertEqual(FileMenu.result(word: "env", entries: all, changed: [:]).files.map(\.entry.path), ["env.ts"])
        let env = FileMenu.result(word: ".env", entries: all, changed: [:]).files
        XCTAssertEqual(env.map(\.entry.path), [".env"])
        XCTAssertEqual(env.first?.secret, true)
        XCTAssertEqual(FileMenu.result(word: "server.pem", entries: all, changed: [:]).files.first?.secret, true)
        XCTAssertTrue(FileMenu.result(word: "id_", entries: all, changed: [:]).files.isEmpty)
        for name in [".npmrc", ".netrc", "AuthKey_ABC123.p8", "credentials", "credentials.json"] {
            XCTAssertTrue(FileMenu.isSecret(name.lowercased()), name)
        }
        let more = entries([".npmrc", "keys/AuthKey_ABC123.p8", "gcp/credentials.json", "npm-guide.md"])
        XCTAssertEqual(FileMenu.result(word: "npm", entries: more, changed: [:]).files.map(\.entry.path), ["npm-guide.md"])
        XCTAssertTrue(FileMenu.result(word: "cred", entries: more, changed: [:]).files.isEmpty)
        XCTAssertEqual(FileMenu.result(word: "credentials.json", entries: more, changed: [:]).files.first?.secret, true)
    }

    func testTheChipQuotesASpaceAndAFolderEndsInASlash() {
        XCTAssertEqual(FileMenu.chip(for: FileMenu.Entry(path: "src/a.ts", folder: false)), "@src/a.ts ")
        XCTAssertEqual(FileMenu.chip(for: FileMenu.Entry(path: "my docs", folder: true)), "@\"my docs/\" ")
    }

    func testTenThousandFilesRankUnderFiftyMillisecondsPerLetter() {
        let paths = (0..<10_000).map { "pkg\($0 % 40)/module\($0 % 300)/file\($0).swift" }
        let all = entries(paths)
        let start = Date()
        for word in ["f", "fi", "fil", "file", "file9", "file99", "m3f", "pkg1/module2"] {
            _ = FileMenu.result(word: word, entries: all, changed: [:])
        }
        XCTAssertLessThan(Date().timeIntervalSince(start) / 8, TestSpeed.budget(0.05))
    }

    func testChipsAreRealPathsAndCodexGetsTheBarePath() throws {
        let folder = NSTemporaryDirectory() + "chips-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder + "/src/my dir", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder + "/src/a.ts", contents: Data())
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let text = "look at @src/a.ts and @\"src/my dir/\" not me@src/a.ts or @missing.ts or @../etc"
        XCTAssertEqual(ComposerFileChips.chips(in: text, folder: folder).map(\.path), ["src/a.ts", "src/my dir"])
        XCTAssertEqual(ComposerFileChips.forAgent(text, kind: .claudeCode, folder: folder), text)
        XCTAssertEqual(ComposerFileChips.forAgent(text, kind: .codex, folder: folder),
                       "look at src/a.ts and \"src/my dir/\" not me@src/a.ts or @missing.ts or @../etc")
    }
}
