import CoralKit
import XCTest
@testable import CoralTerminal

/// Screen 11 (T5.4): code blocks and the files the agent wrote, Run in shell's text, All code's list, paths.
final class CodeActionsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "code-actions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let sql = """
    CREATE TABLE bench_runs (
      id          bigserial PRIMARY KEY,
      commit_sha  text NOT NULL,
      p95_ms      numeric(6,1) NOT NULL,
      ran_at      timestamptz DEFAULT now()
    );
    CREATE INDEX ON bench_runs (commit_sha);
    """

    private func items(writing path: String, reply: String) -> [ChatItem] {
        let steps = ConversationEntry(id: "s", kind: .steps, steps: [
            .init(kind: .edit, text: "migrations/0042.sql", added: 7, path: path),
        ])
        return [ChatItem(steps), ChatItem(ConversationEntry(id: "r", kind: .reply, text: reply))]
    }

    func testBlockMatchesTheFileTheAgentWrote() throws {
        let file = folder.appending(path: "0042_bench_runs.sql")
        // The file ends with a line break, the block doesn't: still the same text.
        try (Self.sql + "\n").write(to: file, atomically: true, encoding: .utf8)
        let list = items(writing: file.path, reply: "Here:\n\n```sql\n\(Self.sql)\n```\n")
        let codes = list[1].blocks.compactMap { block -> CodeContent? in
            if case .code(let code) = block { return code }
            return nil
        }
        XCTAssertEqual(codes.map(\.text), [Self.sql])
        XCTAssertEqual(codes.first?.kind, .text, "a fenced language is code, never a drawing")
        let found = CodeFiles.match(list)
        XCTAssertEqual(found[Self.sql], file.path)
    }

    func testCopyTakesTheFilesOwnBytes() throws {
        let file = folder.appending(path: "0042_bench_runs.sql")
        let bytes = Self.sql.replacingOccurrences(of: "  id", with: "\tid") + "\n"
        try bytes.write(to: file, atomically: true, encoding: .utf8)
        let block = Self.sql.replacingOccurrences(of: "  id", with: "\tid")
        XCTAssertEqual(CodeFiles.copyText(block, file: file.path), bytes, "byte for byte, trailing line break too")
        // Changed since: the block as written.
        try "other".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(CodeFiles.copyText(block, file: file.path), block)
        XCTAssertEqual(CodeFiles.copyText(block, file: nil), block)
    }

    func testNoMatchForOtherTextOrRelativePaths() throws {
        let file = folder.appending(path: "a.sql")
        try "select 1;".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(CodeFiles.match(items(writing: file.path, reply: "```sql\nselect 2;\n```")).isEmpty)
        XCTAssertTrue(CodeFiles.match(items(writing: "a.sql", reply: "```sql\nselect 1;\n```")).isEmpty)
    }

    func testShellBlocksAndTheirCommand() {
        XCTAssertTrue(CodeContent("npm run bench -- --save", info: "bash").runsInShell)
        XCTAssertTrue(CodeContent("ls", info: "console").runsInShell)
        XCTAssertFalse(CodeContent("select 1", info: "sql").runsInShell)
        XCTAssertFalse(CodeContent("ls").runsInShell, "no fence word, no Run in shell")
        XCTAssertEqual(CodeContent("$ npm test\n$ npm run build", info: "console").shellCommand, "npm test\nnpm run build")
        XCTAssertEqual(CodeContent("a\nb\nc", info: "sh").lineCount, 3)
    }

    func testTerminalTitleFromCommand() {
        XCTAssertEqual(TabStarter.title(forCommand: "npm run bench -- --save"), "npm run bench -- --save")
        XCTAssertEqual(TabStarter.title(forCommand: "cd api\nnpm test"), "cd api")
        XCTAssertEqual(TabStarter.title(forCommand: String(repeating: "x", count: 60)).count, 40)
        XCTAssertEqual(TabStarter.title(forCommand: "  "), "Terminal")
    }

    func testEditStepsOpenOnTheRight() {
        XCTAssertEqual(StepRow.openablePath(.init(kind: .edit, text: "docs/B.md", path: "/x/docs/B.md")), "/x/docs/B.md")
        XCTAssertEqual(StepRow.openablePath(.init(kind: .edit, text: "R.MARKDOWN", path: "R.MARKDOWN")), "R.MARKDOWN")
        XCTAssertNil(StepRow.openablePath(.init(kind: .read, text: "B.md", path: "/x/B.md")))
        XCTAssertEqual(StepRow.openablePath(.init(kind: .edit, text: "a.sql", path: "/x/a.sql")), "/x/a.sql")
        XCTAssertNil(StepRow.openablePath(.init(kind: .edit, text: "B.md")), "no path, nothing to open")
    }

    func testResolvePaths() {
        XCTAssertEqual(TextOpener.resolve("/a/b.md", folder: "/x"), "/a/b.md")
        XCTAssertEqual(TextOpener.resolve("docs/b.md", folder: "/x/proj"), "/x/proj/docs/b.md")
        XCTAssertEqual(TextOpener.resolve("../b.md", folder: "/x/proj"), "/x/b.md")
        XCTAssertEqual(TextOpener.resolve("b.md", folder: nil), "b.md")
    }

    func testAllCodeListsNewestFirstAndFilters() {
        let first = ChatItem(ConversationEntry(id: "1", kind: .reply, text: "```bash\nnpm test\n```"))
        let second = ChatItem(ConversationEntry(id: "2", kind: .reply,
                                                text: "```sql\nselect 1;\n```\n\nand\n\n```bash\nnpm run bench\n```"))
        let all = AllCodeEntry.list([first, second], files: [:], query: "")
        XCTAssertEqual(all.map(\.code.text), ["npm run bench", "select 1;", "npm test"])
        XCTAssertEqual(all.first?.itemID, "2")
        XCTAssertEqual(AllCodeEntry.list([first, second], files: [:], query: "NPM bench").map(\.code.text),
                       ["npm run bench"])
        XCTAssertEqual(AllCodeEntry.list([first, second], files: ["select 1;": "/m/0042.sql"], query: "0042")
                        .map(\.code.text), ["select 1;"])
        let entry = AllCodeEntry(id: "r#0", itemID: "r", code: CodeContent("\n  \nselect 1;\nfrom x", info: "sql"), at: nil)
        XCTAssertEqual(entry.firstLine, "select 1;")
    }

    func testRepliesNameFilesThatExist() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "docs"), withIntermediateDirectories: true)
        try "# Test".write(to: folder.appending(path: "docs/TEST.md"), atomically: true, encoding: .utf8)
        let reply = ChatItem(ConversationEntry(id: "r", kind: .reply, text:
            "`docs/TEST.md` has a `# Test` heading. Not here: `missing.md`, `docs/`, `echo hello`, `a b.md`."))
        let found = CodeFiles.mentions([reply], folder: folder.path)
        XCTAssertEqual(found, ["docs/TEST.md": folder.appending(path: "docs/TEST.md").path])
        XCTAssertTrue(CodeFiles.mentions([reply], folder: nil).isEmpty, "relative names need the agent's folder")
    }

    func testBlockMatchesANamedFileWithNoEditStep() throws {
        let file = folder.appending(path: "test.sql")
        try "select 1;\n".write(to: file, atomically: true, encoding: .utf8)
        let reply = ChatItem(ConversationEntry(id: "r", kind: .reply, text: "Here is `test.sql`:\n\n```sql\nselect 1;\n```"))
        let mentions = CodeFiles.mentions([reply], folder: folder.path)
        XCTAssertEqual(CodeFiles.match([reply], also: Array(mentions.values))["select 1;"], file.path)
    }

    func testReplyFileNames() {
        XCTAssertEqual(ReplyFiles.names(in: "`docs/TEST.md` and `ab.sql`, again `docs/TEST.md`."),
                       ["docs/TEST.md", "ab.sql"])
        XCTAssertEqual(CodeFiles.fileNames(in: "**docs/TEST.md**\n\n**migrations/test.sql** (the only file in `migrations/`)"),
                       ["docs/TEST.md", "migrations/test.sql", "migrations/"])
        XCTAssertEqual(CodeFiles.fileNames(in: "See https://x.com/a.md, version 2.5 and so on... or e.g. this."), [])
        XCTAssertEqual(StepRowPath.short("/Users/me/code/docs/TEST.md"), "docs/TEST.md")
        XCTAssertEqual(StepRowPath.short("test.sql"), "test.sql")
    }

    func testLongSQLColorsQuickly() {
        let table = """
        -- Runs of the search benchmark, one row per commit.
        create table if not exists bench_runs_N (
          id bigint generated always as identity primary key,
          commit_sha text not null default '',
          p95_ms numeric(6,1) not null,
          ran_at timestamptz not null default now()
        );
        create index if not exists bench_runs_N_commit on bench_runs_N (commit_sha);

        """
        let sql = (0..<1200).map { table.replacingOccurrences(of: "_N", with: "_\($0)") }.joined()
        XCTAssertGreaterThan(sql.utf8.count, 300_000)
        XCTAssertLessThan(sql.utf8.count, FileDoc.colorLimit)
        let start = Date()
        let colored = CodeSyntax.highlighted(sql, language: "sql", base: .primary, limit: FileDoc.colorLimit)
        // lint: allow duration-assert: performance budget with a wide bound
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "a long migration colors in well under 2 s")
        XCTAssertEqual(String(colored.characters), sql)
        XCTAssertGreaterThan(colored.runs.count, 1000, "colored, not one plain run")
    }

    func testLinesKeepTheirColors() {
        let colored = CodeSyntax.highlighted("select 1;\n\n-- note", language: "sql", base: .primary)
        let lines = AttributedLines.split(colored)
        XCTAssertEqual(lines.map { String($0.characters) }, ["select 1;", "", "-- note"])
        XCTAssertEqual(lines[0].runs.first?.foregroundColor, CodeSyntax.keywordColor)
    }

    func testLongBlockKeepsAFoldedCopy() {
        let sql = (1...40).map { "select \($0);" }.joined(separator: "\n")
        let code = CodeContent(sql, info: "sql")
        let folded = String(code.foldedColored?.characters ?? AttributedString().characters)
        XCTAssertEqual(folded.split(separator: "\n").count, CodeContent.foldedLines)
        XCTAssertTrue(folded.hasPrefix("select 1;"))
        XCTAssertNil(CodeContent("select 1;", info: "sql").foldedColored, "short blocks don't fold")
    }

    @MainActor
    func testLongFilesLoadQuickly() async throws {
        let sql = (0..<900).map { "create index if not exists t_\($0) on public.t (workspace_id, ran_at desc);" }
            .joined(separator: "\n")
        let md = (0..<300).map { "## Section \($0)\n\nA line with `code`.\n\n- one\n- two\n\n```sql\nselect \($0);\n```" }
            .joined(separator: "\n\n")
        for (name, text) in [("long.sql", sql), ("LONG.md", md)] {
            let file = folder.appending(path: name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            let doc = FileDoc(path: file.path, agentName: "Claude 1")
            let start = Date()
            await doc.refresh()
            // lint: allow duration-assert: performance budget with a wide bound
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, name)
            XCTAssertEqual(doc.state, .loaded)
            XCTAssertEqual(doc.lineCount, text.split(separator: "\n", omittingEmptySubsequences: false).count, name)
        }
        // A last line break doesn't add a line.
        let ended = folder.appending(path: "ended.sql")
        try "select 1;\nselect 2;\n".write(to: ended, atomically: true, encoding: .utf8)
        let doc = FileDoc(path: ended.path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertEqual(doc.lineCount, 2)
    }

    func testTerminalWordsAndLinks() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "migrations"), withIntermediateDirectories: true)
        try "select 1;".write(to: folder.appending(path: "migrations/long.sql"), atomically: true, encoding: .utf8)
        let row = "  There is also a larger migrations/long.sql (about 40 KB) next to `test.sql`."
        let column = row.distance(from: row.startIndex, to: row.range(of: "long.sql")!.lowerBound)
        let word = try XCTUnwrap(TerminalLinks.word(in: row, column: column))
        XCTAssertEqual(word.text, "migrations/long.sql")
        XCTAssertEqual(TerminalLinks.link(word.text, folder: folder.path),
                       .file(folder.appending(path: "migrations/long.sql").path))
        XCTAssertNil(TerminalLinks.link("test.sql", folder: folder.path), "doesn't exist here")
        XCTAssertNil(TerminalLinks.word(in: row, column: 0), "a space")

        let web = "Docs: https://docs.example.com/bench."
        let at = web.distance(from: web.startIndex, to: web.range(of: "example")!.lowerBound)
        let found = try XCTUnwrap(TerminalLinks.word(in: web, column: at))
        XCTAssertEqual(found.text, "https://docs.example.com/bench")
        XCTAssertEqual(TerminalLinks.link(found.text, folder: nil), .web(URL(string: "https://docs.example.com/bench")!))
        XCTAssertNil(TerminalLinks.link("javascript:alert(1)", folder: nil))
        XCTAssertNil(TerminalLinks.link("ftp://x.com/a", folder: nil))

        let all = TerminalLinks.links(in: row + " " + web, folder: folder.path)
        XCTAssertEqual(all.map(\.link.title), [folder.appending(path: "migrations/long.sql").path, "docs.example.com"])
    }

    func testBareNamesFindTheirFile() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appending(path: "migrations"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: "node_modules/x"), withIntermediateDirectories: true)
        try "a".write(to: folder.appending(path: "migrations/long.sql"), atomically: true, encoding: .utf8)
        try "b".write(to: folder.appending(path: "node_modules/x/long.sql"), atomically: true, encoding: .utf8)
        let long = folder.appending(path: "migrations/long.sql").path
        XCTAssertEqual(FileFinder.find("long.sql", in: folder.path), long, "dependencies aren't searched")
        XCTAssertEqual(TerminalLinks.link("long.sql", folder: folder.path, search: true), .file(long))
        XCTAssertNil(TerminalLinks.link("long.sql", folder: folder.path), "no search, no match")

        try fm.createDirectory(at: folder.appending(path: "other"), withIntermediateDirectories: true)
        try "c".write(to: folder.appending(path: "other/dup.sql"), atomically: true, encoding: .utf8)
        try "d".write(to: folder.appending(path: "migrations/dup.sql"), atomically: true, encoding: .utf8)
        XCTAssertNil(FileFinder.find("dup.sql", in: folder.path), "two matches: none")
        XCTAssertEqual(FileFinder.find("dup.sql", in: folder.path, hints: ["migrations"]),
                       folder.appending(path: "migrations/dup.sql").path, "the folder the text names wins")

        let reply = ChatItem(ConversationEntry(id: "r", kind: .reply, text:
            "`migrations/` has two files:\n\n| File |\n|---|\n| `dup.sql` |\n| `long.sql` |"))
        let found = CodeFiles.mentions([reply], folder: folder.path)
        XCTAssertEqual(found["dup.sql"], folder.appending(path: "migrations/dup.sql").path)
        XCTAssertEqual(found["long.sql"], long)
    }
}
