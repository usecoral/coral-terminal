import XCTest
@testable import CoralTerminal

/// Editing a file on the right (Figma FE2 to FE4): the green lines, Keep both, the file's own bytes, hidden secrets
/// and the line that tells the agent.
final class FileEditsTests: XCTestCase {
    func testAddedAndChangedLinesAreMarked() {
        let base = "a\nb\nc\n"
        XCTAssertEqual(FileEdits.changedLines(base: base, mine: "a\nb\nc\nd\ne\n"), [3, 4])
        XCTAssertEqual(FileEdits.changedLines(base: base, mine: "a\nB\nc\n"), [1])
        XCTAssertEqual(FileEdits.changedLines(base: base, mine: base), [])
    }

    func testEditsInDifferentPlacesAreKeptBoth() {
        let base = "# Database\nDATABASE_URL=x\nREDIS_URL=y\n"
        let mine = base + "STRIPE_SECRET_KEY=sk\n"
        let theirs = "# Database\nDATABASE_URL=x2\nREDIS_URL=y\n"
        XCTAssertEqual(FileEdits.merge(base: base, mine: mine, theirs: theirs),
                       "# Database\nDATABASE_URL=x2\nREDIS_URL=y\nSTRIPE_SECRET_KEY=sk\n")
    }

    func testTheSameChangeOnBothSidesIsTakenOnce() {
        let base = "a\nb\n"
        let both = "a\nb\nc\n"
        XCTAssertEqual(FileEdits.merge(base: base, mine: both, theirs: both), both)
    }

    func testClashesAreLeftToThePerson() {
        let base = "a\nb\nc\n"
        XCTAssertNil(FileEdits.merge(base: base, mine: "a\nB1\nc\n", theirs: "a\nB2\nc\n"), "the same line")
        XCTAssertNil(FileEdits.merge(base: base, mine: base + "x\n", theirs: base + "y\n"), "both added at the end")
    }

    func testOneSideUnchangedTakesTheOther() {
        XCTAssertEqual(FileEdits.merge(base: "a\n", mine: "a\n", theirs: "b\n"), "b\n")
        XCTAssertEqual(FileEdits.merge(base: "a\n", mine: "b\n", theirs: "a\n"), "b\n")
    }

    func testCRLFAndTheByteOrderMarkSurviveASave() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("A=1\r\nB=2\r\n".utf8)
        let loaded = try XCTUnwrap(FileEdits.load(data))
        XCTAssertTrue(loaded.bom)
        XCTAssertTrue(loaded.crlf)
        XCTAssertEqual(loaded.text, "A=1\r\nB=2\r\n")
        // The editor adds a line with a plain "\n".
        XCTAssertEqual(FileEdits.bytes(loaded.text + "C=3\n", like: loaded),
                       Data([0xEF, 0xBB, 0xBF]) + Data("A=1\r\nB=2\r\nC=3\r\n".utf8))
        XCTAssertEqual(FileEdits.bytes(loaded.text, like: loaded), data, "unchanged text, the same bytes")
    }

    func testCRLFFilesAreLines() {
        XCTAssertEqual(FileEdits.changedLines(base: "a\r\nb\r\nc\r\n", mine: "a\r\nB\r\nc\r\n"), [1])
        XCTAssertEqual(FileEdits.merge(base: "a\r\nb\r\nc\r\n", mine: "A\r\nb\r\nc\r\n", theirs: "a\r\nb\r\nC\r\n"),
                       "A\r\nb\r\nC\r\n")
        XCTAssertEqual(LineDiff.lines("x\r\ny\r\n"), ["x", "y"])
    }

    func testMixedLineEndingsAreLeftAsTheyAre() throws {
        let loaded = try XCTUnwrap(FileEdits.load(Data("a\r\nb\nc".utf8)))
        XCTAssertFalse(loaded.crlf)
        XCTAssertEqual(FileEdits.bytes(loaded.text, like: loaded), Data("a\r\nb\nc".utf8))
    }

    func testBinaryFilesStayReadOnly() {
        XCTAssertNil(FileEdits.load(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])))
        XCTAssertNil(FileEdits.load(Data([0xFF, 0xFE, 0x41])))
    }

    func testSecretValuesInAnEnvAreHidden() {
        XCTAssertEqual(FileEdits.masked("STRIPE_SECRET_KEY=sk_test_51QxR8bAbcdef"), "STRIPE_SECRET_KEY=sk_test_••••••••••")
        XCTAssertEqual(FileEdits.masked("export GITHUB_TOKEN=\"abcdef123456\""), "export GITHUB_TOKEN=••••••••••")
        XCTAssertNil(FileEdits.masked("DATABASE_URL=postgres://localhost/x"), "not a secret-looking key")
        XCTAssertNil(FileEdits.masked("STRIPE_SECRET_KEY="), "nothing to hide yet")
        XCTAssertNil(FileEdits.masked("# STRIPE_SECRET_KEY=sk_live_x"), "a comment")
        XCTAssertTrue(FileEdits.isEnvFile("/x/.env"))
        XCTAssertTrue(FileEdits.isEnvFile("/x/.env.local"))
        XCTAssertTrue(FileEdits.isEnvFile("/x/prod.env"))
        XCTAssertFalse(FileEdits.isEnvFile("/x/environment.ts"))
    }

    func testTheNoteNamesKeysNeverValues() throws {
        let base = "DATABASE_URL=x\n"
        let saved = base + "STRIPE_SECRET_KEY=sk_test_123\nSTRIPE_WEBHOOK_SECRET=whsec_456\n"
        let note = try XCTUnwrap(FileEdits.note(path: "/p/.env", shown: ".env", base: base, saved: saved))
        XCTAssertEqual(note, "I filled STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET in .env.")
        XCTAssertFalse(note.contains("sk_test") || note.contains("whsec"))
    }

    func testTheNoteForOtherFilesNamesTheLines() {
        XCTAssertEqual(FileEdits.note(path: "/p/a.ts", shown: "src/a.ts", base: "1\n2\n3\n4\n5\n", saved: "1\nx\ny\n4\n5\nz\n"),
                       "I edited src/a.ts, lines 2 to 3 and 6.")
        XCTAssertEqual(FileEdits.note(path: "/p/a.ts", shown: "a.ts", base: "1\n2\n", saved: "1\nb\n"), "I edited a.ts, line 2.")
        XCTAssertNil(FileEdits.note(path: "/p/a.ts", shown: "a.ts", base: "1\n", saved: "1\n"))
    }
}
