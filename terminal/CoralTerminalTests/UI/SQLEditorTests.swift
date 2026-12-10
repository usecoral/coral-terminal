import XCTest
@testable import CoralTerminal

/// SQL from a reply (Figma SQ1 to SQ7): finding it, what it would lose, how it is run and what comes back.
final class SQLEditorTests: XCTestCase {
    private let ref = "abcdefghij0123456789"

    // MARK: In a reply, on the screen

    func testBlocksAreOnlyFencedSQL() {
        let reply = "Run:\n\n```sql\n\nselect 1;\n```\nand\n```bash\nselect 2\n```\n   ```Postgres\nselect 3\n   ```\n```sql\nselect 1;\n```"
        XCTAssertEqual(SQLScan.blocks(inReply: reply), ["select 1;", "select 3"])
        XCTAssertEqual(SQLScan.blocks(inReply: "```sql\nselect 1"), [], "a block still being written")
        XCTAssertEqual(SQLScan.blocks(inReply: "```sql\nselect '\u{202E}x'\n```"), [], "reordering characters")
        XCTAssertEqual(SQLScan.blocks(inReply: "````sql\nselect '```'\n````"), ["select '```'"])
    }

    func testScreenNeedsTheWholeBlockAfterAnIndent() {
        let sql = "update t\n    set a = 1\n\nwhere b = 2;"
        let hit = SQLScan.spots(in: ["● Run", "  update t", "      set a = 1", "", "  where b = 2;", "done"], among: [sql])
        XCTAssertEqual(hit.first?.rows.map(\.row), [1, 2, 4])
        XCTAssertEqual(hit.first?.rows.first?.columns, 2..<10)
        XCTAssertTrue(SQLScan.spots(in: ["  update t", "      set a = 1"], among: [sql]).isEmpty)
        XCTAssertTrue(SQLScan.spots(in: ["update t", "set a = 1", "where b = 2;"], among: [sql]).isEmpty)
    }

    func testTheLongerBlockHasItsRows() {
        let short = "update users\nset x = 1", long = "update users\nset x = 1\nwhere id = 2;"
        let hits = SQLScan.spots(in: ["  update users", "  set x = 1", "  where id = 2;"], among: [short, long])
        XCTAssertEqual(hits.map(\.sql), [long])
    }

    func testMergedColumnsAreSaid() {
        XCTAssertEqual(SQLRunner.rows("[{\"id\":1}]", order: ["id", "id"])?.merged, true)
        XCTAssertEqual(SQLRunner.rows("[{\"id\":1}]", order: ["id"])?.merged, false)
    }

    // MARK: What it would lose

    func testDanger() {
        let risky = [
            "drop table users", "DROP SCHEMA public cascade", "truncate only a.users", "delete from users;",
            "update users set a = 1", "select 1; delete from users", "with x as (delete from users returning *) select * from x where 1 = 1",
            "update users set a = (select b from c where d = 1)", "/* where */ delete from users -- where a",
            "delete from users returning 'where'", "alter table t drop column a", "alter table t drop a",
            "explain analyze delete from users", "begin; update users set a = 1; commit",
            "with a as (select 1 where true) delete from users", "select E'\\'; delete from x where '; delete from users",
            "do $$ begin delete from users; end $$", "call wipe()", "merge into a using b on true when matched then delete",
            "select 'unterminated", "/* never ends", "set standard_conforming_strings = off; select 1",
            "select $a$ where $a$; delete from users", "delete from \"where\"",
            "delete from users \u{00A0}where -- inactive", "update users set a = 1 from b \u{3164}where (c)",
            "select E'a'\n'\\'';delete from users;--'", "delete from users returning id as where",
            "update users set a = 1 from public.where", "create function f() returns void language sql as $$ delete from users $$; select f();",
            "alter table t drop constraint c, drop column email", "alter table t alter a drop not null, drop column b",
            "alter table t drop identity", "alter type t drop attribute a cascade", "alter table t disable row level security",
            "with recursive t(a) as (select 1) search depth first by a set o delete from users",
            "with a as (select 1) merge into users using a on true when matched then delete", "delete from users where true",
            "delete from users where 1=1", "delete from users where id = 1 or true", "delete from users where id = 1 or (1=1)",
            "select U&\"d\\0061\"", "select cron.schedule('x', '* * * * *', 'delete from users')", "update t set key = update",
            "alter role postgres set a = b", "vacuum full", "lock table t",
        ]
        for sql in risky { XCTAssertNotNil(SQLScan.danger(sql), sql) }
        let fine = [
            "select * from users", "update users set a = 1 where id = 2 returning a", "delete from users where id = 1",
            "insert into t values ('delete from users') on conflict (id) do update set a = 1",
            "select * from t for update", "select * from t for no key update",
            "create table a (id int references b on delete cascade on update cascade)",
            "create policy p on t for update using (true)", "grant update, delete on t to authenticated",
            "alter table t alter column a drop not null", "alter table t drop constraint c",
            "select 'drop table users'", "-- drop table users\nselect 1", "select $$ drop table users $$",
            "select \"delete\" from t", "create or replace function f() returns void language sql as $$ delete from users $$",
        ]
        for sql in fine { XCTAssertNil(SQLScan.danger(sql), sql) }
        XCTAssertEqual(SQLScan.danger("delete from public.users")?.title, "This deletes every row in users")
        XCTAssertEqual(SQLScan.danger("drop table if exists public.users")?.title, "This drops the table users")
    }

    // MARK: Columns and rows

    func testColumnOrder() {
        XCTAssertEqual(SQLScan.columns("update t set a = 1 returning slug, t.site as website, \"Name\";"), ["slug", "website", "Name"])
        XCTAssertEqual(SQLScan.columns("select z, count(x), (select 1) as a from t"), ["z", "count", "a"])
        XCTAssertNil(SQLScan.columns("select * from t"))
        XCTAssertNil(SQLScan.columns("insert into t values (1)"))
    }

    func testRows() throws {
        let array = "[{\"b\":null,\"a\":1,\"c\":{\"k\":[1]},\"d\":true,\"e\":\"9007199254740993\"}]"
        let rows = try XCTUnwrap(SQLRunner.rows(array, order: ["e", "d", "c", "b", "a"]))
        XCTAssertEqual(rows.columns, ["e", "d", "c", "b", "a"])
        XCTAssertEqual(rows.rows, [["9007199254740993", "true", "{\"k\":[1]}", nil, "1"]])
        XCTAssertEqual(SQLRunner.rows(array, order: ["other"])?.columns, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(SQLRunner.rows("{\"boundary\":\"x\",\"rows\":[{\"a\":1}],\"warning\":\"w\"}", order: nil)?.rows, [["1"]])
        XCTAssertEqual(SQLRunner.rows("[]", order: nil)?.total, 0)
        XCTAssertEqual(SQLRunner.rows("", order: nil)?.total, 0)
        XCTAssertNil(SQLRunner.rows("not json", order: nil))
        let many = "[" + Array(repeating: "{\"a\":1}", count: 1200).joined(separator: ",") + "]"
        XCTAssertEqual(SQLRunner.rows(many, order: nil)?.rows.count, 1000)
        XCTAssertEqual(SQLRunner.rows(many, order: nil)?.total, 1200)
    }

    func testCSV() {
        let rows = SQLRows(columns: ["a", "b,c"], rows: [["x\"y", nil], ["line\nbreak", "ok"]], total: 2)
        XCTAssertEqual(SQLModel.csv(rows), "a,\"b,c\"\n\"x\"\"y\",\n\"line\nbreak\",ok\n")
    }

    // MARK: The command

    func testArguments() {
        let project = SQLTarget.project(ref: ref, name: "x", production: true)
        XCTAssertEqual(SQLRunner.arguments(project, file: "/f", major: 2),
                       ["db", "query", "--file", "/f", "-o", "json", "--yes", "--linked", "--project-ref", ref])
        // As 3.4.0 ran it: the place last, its value after "=".
        XCTAssertEqual(SQLRunner.arguments(project, file: "/f", major: 3),
                       ["db", "query", "--file", "/f", "-o", "json", "--yes", "--remote=\(ref)"])
        XCTAssertEqual(SQLRunner.arguments(.local(port: 54322), file: "/f", major: 2)?.suffix(2),
                       ["--db-url", "postgresql://postgres:postgres@127.0.0.1:54322/postgres"])
        XCTAssertEqual(SQLRunner.arguments(.local(port: 54322), file: "/f", major: 3)?.last,
                       "--remote=postgresql://postgres:postgres@127.0.0.1:54322/postgres")
        XCTAssertEqual(SQLRunner.arguments(.branch(ref: ref, name: "n", parent: "p", parentName: "x"), file: "/f", major: 2)?.last, ref)
        XCTAssertNil(SQLRunner.arguments(.project(ref: "--debug", name: "x", production: true), file: "/f", major: 3))
        XCTAssertNil(SQLRunner.arguments(.local(port: 80), file: "/f", major: 2))
    }

    func testProblemFromThree() {
        let out = "Target: project x\nConfirmed by --yes: Run a SQL statement on project x\nunexpected status 400: {\"message\":\"Failed to run sql query: ERROR:  42601: syntax error\\nLINE 1: x\\n\"}\n"
        guard case .failed(let words, let line) = SQLRunner.problem(out, ran: true) else { return XCTFail() }
        XCTAssertTrue(words.hasPrefix("ERROR:  42601"), words)
        XCTAssertEqual(line, 1)
    }

    func testProblem() {
        let out = "Initialising login role...\n\u{1B}[31munexpected status 400: {\"message\":\"Failed to run sql query: ERROR:  42601: syntax error at or near \\\"selec\\\"\\nLINE 2: selec\\n ^\\n\"}\u{1B}[39m\nTry rerunning the command with --debug to troubleshoot the error."
        guard case .failed(let words, let line) = SQLRunner.problem(out) else { return XCTFail() }
        XCTAssertTrue(words.hasPrefix("ERROR:  42601: syntax error at or near \"selec\""), words)
        XCTAssertEqual(line, 2)
        XCTAssertEqual(SQLRunner.problem("Access token not provided. Supply an access token by running supabase login"), .notSignedIn)
        XCTAssertNotEqual(SQLRunner.problem("ERROR: P0001: please run supabase login"), .notSignedIn)
        guard case .unknown = SQLRunner.problem("unexpected status 504: timeout", ran: true) else { return XCTFail("504 may have run") }
        XCTAssertFalse(SQLRunner.isRef(ref + "\n"))
        XCTAssertEqual(SQLRunner.version(in: "2.115.0\nA new version of Supabase CLI is available: v3.4.0"), "2.115.0")
    }

    func testLocalPort() {
        XCTAssertEqual(SQLRunner.localPort(config: "[api]\nport = 1111\n[db] # db\nport = 54999\n"), 54999)
        XCTAssertEqual(SQLRunner.localPort(config: "[db.pooler]\nport = 5000\n"), 54322)
        XCTAssertEqual(SQLRunner.localPort(config: "[db]\nport = 22\n"), 54322)
    }

    func testBranches() {
        let json = "[{\"name\":\"main\",\"is_default\":true,\"project_ref\":\"\(ref)\"},{\"name\":\"p95\",\"is_default\":false,\"project_ref\":\"\(ref)\",\"status\":\"CREATING_PROJECT\"},{\"name\":\"bad\",\"project_ref\":\"--x\"}]"
        XCTAssertEqual(SQLRunner.branches(in: json), [SQLBranch(ref: ref, name: "p95", ready: false)])
        XCTAssertEqual(SQLRunner.branchName(from: "--yes"), "yes")
        XCTAssertEqual(SQLRunner.branchName(from: "main"), "coral-preview")
        XCTAssertEqual(SQLRunner.branchName(from: "feat/x y"), "feat/x-y")
    }

    // MARK: The editor

    @MainActor
    func testNothingRunsWithoutATargetOrPastAQuestion() {
        let model = SQLModel(sql: "delete from t", agent: "Claude 1", folder: nil, gitBranch: nil)
        XCTAssertFalse(model.canRun, "no database picked")
        model.pick(.project(ref: ref, name: "x", production: true))
        XCTAssertFalse(model.canRun, "not in this login's list yet")
        model.projects = [SQLProject(ref: ref, name: "x")]
        model.pick(.project(ref: ref, name: "x", production: true))
        XCTAssertFalse(model.canRun, "an old list")
        model.listed = true
        model.pick(.project(ref: ref, name: "x", production: true))
        XCTAssertTrue(model.canRun)
        model.run()
        guard case .danger(_, let sql, _, _) = model.ask else { return XCTFail("no question") }
        XCTAssertEqual(sql, "delete from t")
        XCTAssertFalse(model.running)
        XCTAssertFalse(model.canRun)
        model.select(NSRange(location: 3, length: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(model.ask, "a caret that moves keeps the question")
        model.select(NSRange(location: 0, length: 6))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(model.ask, "another part to run takes it away")
        model.select(NSRange(location: 0, length: 0))
        model.run()
        XCTAssertNotNil(model.ask)
        model.text = "delete from t where id = 1"
        XCTAssertNil(model.ask, "an edit takes the question away")
    }

    @MainActor
    func testSelectionRunsAloneAndCountsItsLines() {
        let model = SQLModel(sql: "select 1;\nselect 2;", agent: "Claude 1", folder: nil, gitBranch: nil)
        model.select(NSRange(location: 10, length: 9))
        XCTAssertEqual(model.runnable.sql, "select 2;")
        XCTAssertEqual(model.runnable.lineOffset, 1)
        model.select(NSRange(location: 5, length: 100))
        XCTAssertEqual(model.runnable.sql, "select 1;\nselect 2;")
    }

    @MainActor
    func testTheTargetIsKeptPerFolder() {
        let folder = "/tmp/sql-\(UUID().uuidString)"
        let target = SQLTarget.project(ref: ref, name: "x", production: true)
        SQLModel(sql: "select 1", agent: "a", folder: folder, gitBranch: nil).pick(target)
        XCTAssertEqual(SQLModel(sql: "select 2", agent: "a", folder: folder, gitBranch: nil).target, target)
        XCTAssertFalse(SQLModel(sql: "select 2", agent: "a", folder: folder, gitBranch: nil).canRun, "a saved one is only a hint")
        XCTAssertNil(SQLModel(sql: "select 2", agent: "a", folder: folder + "x", gitBranch: nil).target)
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.contains(folder) {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func testNoteHasNoRows() {
        let rows = SQLRows(columns: ["email"], rows: [["a@b.c"]], total: 1)
        XCTAssertEqual(SQLModel.note(rows, .project(ref: ref, name: "x\nrm -rf", production: true)),
                       "I ran the SQL on Production. 1 row came back.")
    }

    @MainActor
    func testSQLOpenIsThePersonsOnly() {
        XCTAssertFalse(CoralAction.Name.sqlOpen.byName)
        XCTAssertThrowsError(try CoralAction(name: "sql.open"))
        XCTAssertEqual(CoralAction.Name.sqlOpen.fromViews, .never)
        XCTAssertEqual(CommandList.entry(for: .sqlOpen)?.title, "Open SQL from the last reply")
    }

    @MainActor
    func testClearingWhatWasMarkedKeepsANewQuestion() {
        let model = SQLModel(sql: "delete from t", agent: "a", folder: nil, gitBranch: nil)
        model.projects = [SQLProject(ref: ref, name: "x")]
        model.listed = true
        model.select(NSRange(location: 0, length: 6))
        model.clearSelection()
        model.pick(.project(ref: ref, name: "x", production: true))
        model.run()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard case .danger(_, let sql, _, _) = model.ask else { return XCTFail("the question went") }
        XCTAssertEqual(sql, "delete from t")
        XCTAssertFalse(model.hasSelection)
        XCTAssertTrue(model.isOn(.project(ref: ref, name: "other", production: false)))
        XCTAssertFalse(model.isOn(.local(port: 54322)))
    }

    // MARK: The block on the terminal's screen (SB1)

    private func spot(_ widths: [CGFloat], blank: Bool = true) -> SQLBlockSpot {
        SQLBlockSpot(sql: "x", rows: widths.enumerated().map { CGRect(x: 30, y: 100 + CGFloat($0.offset) * 16, width: $0.element, height: 16) },
                     firstRow: 5, cell: CGSize(width: 8, height: 16), blankAbove: blank)
    }

    func testABlockIsTheSameWhereverItsRowsAre() {
        var moved = spot([100, 300])
        moved = SQLBlockSpot(sql: moved.sql, rows: moved.rows.map { $0.offsetBy(dx: 0, dy: -32) }, firstRow: 3,
                             cell: moved.cell, blankAbove: true)
        XCTAssertEqual(moved.key, spot([100, 300]).key)
        XCTAssertNotEqual(moved, spot([100, 300]))
    }

    @MainActor
    func testTheButtonsKeepTheirGapAndCoverNoText() throws {
        for block in [spot([100, 300, 200]), spot([600, 100, 100]), spot([100, 100, 100], blank: false), spot([50])] {
            let place = try XCTUnwrap(block.place(width: 900))
            XCTAssertEqual(place.buttons.minY - place.border.minY, 6)
            XCTAssertEqual(place.border.maxX - place.buttons.maxX, 6)
            XCTAssertTrue(place.border.contains(place.buttons))
            XCTAssertFalse(block.rows.contains { $0.intersects(place.buttons) })
            XCTAssertTrue(block.rows.allSatisfy { place.border.contains($0) })
            XCTAssertLessThanOrEqual(place.border.maxX, 900)
        }
        var cut = spot([100, 100])
        cut.buttonsFit = false
        XCTAssertNil(cut.place(width: 900), "cut off, or wide characters")
        XCTAssertNil(spot([600]).place(width: 700), "no room beside the text")
        XCTAssertNil(spot([50], blank: false).place(width: 900), "one line with nothing above")
        XCTAssertNil(spot([100], blank: false).place(width: 900)?.label)
    }
}
