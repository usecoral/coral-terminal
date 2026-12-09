import XCTest
@testable import CoralTerminal

/// Lines an agent asks the person to put in a file (Figma FE1): which replies ask, which rows show them, and what
/// Add puts at the end of the file.
final class FileAddsTests: XCTestCase {
    func testTheEnvAskOfAReplyIsFound() throws {
        let reply = """
        Checkout now calls Stripe. It needs two keys I can't make for you. Add these to `.env`:

        ```
        STRIPE_SECRET_KEY=
        STRIPE_WEBHOOK_SECRET=
        ```

        Get them in Stripe › Developers › API keys.
        """
        let add = try XCTUnwrap(FileAdds.adds(inReply: reply).first)
        XCTAssertEqual(add, FileAdd(file: ".env", lines: ["STRIPE_SECRET_KEY=", "STRIPE_WEBHOOK_SECRET="]))
        XCTAssertTrue(add.appends)
    }

    func testOtherWordingsAndFiles() {
        XCTAssertEqual(FileAdds.target(in: "Add the following to your .gitignore:"), ".gitignore")
        XCTAssertEqual(FileAdds.target(in: "Put this in config/.env.local"), "config/.env.local")
        XCTAssertEqual(FileAdds.target(in: "add these to `allow` in src/app.ts"), "src/app.ts")
        XCTAssertFalse(FileAdd(file: "src/app.ts", lines: ["x"]).appends, "other files only open")
    }

    func testFilesOutsideTheProjectAndClaudesSettingsAreNotAsks() {
        XCTAssertNil(FileAdds.target(in: "Add this to ~/.zshrc:"))
        XCTAssertNil(FileAdds.target(in: "Add this to /etc/hosts:"))
        XCTAssertNil(FileAdds.target(in: "Add this to ../other/.env:"))
        XCTAssertNil(FileAdds.target(in: "Add these to allow in .claude/settings.json:"), "the Allow card's")
        XCTAssertNil(FileAdds.target(in: "Here is the migration."), "no ask")
    }

    func testAShellBlockIsACommandNotLines() {
        let reply = "Add the key to .env by running:\n\n```bash\necho KEY=x >> .env\n```"
        XCTAssertEqual(FileAdds.adds(inReply: reply), [])
    }

    func testHiddenCharactersRefuseTheAsk() {
        let reply = "Add this to .env:\n```\nKEY=\u{202E}eulav\n```"
        XCTAssertEqual(FileAdds.adds(inReply: reply), [])
    }

    func testTheScreenShowsTheBlockWholeAndInOrder() throws {
        let add = FileAdd(file: ".env", lines: ["STRIPE_SECRET_KEY=", "STRIPE_WEBHOOK_SECRET="])
        let rows = ["● Add these to .env:", "", "    STRIPE_SECRET_KEY=   ", "    STRIPE_WEBHOOK_SECRET=", ""]
        let hit = try XCTUnwrap(FileAdds.blocks(in: rows, among: [add]).first)
        XCTAssertEqual(hit.row, 2)
        XCTAssertEqual(hit.columns, [4..<22, 4..<26])
        XCTAssertEqual(FileAdds.blocks(in: ["    STRIPE_SECRET_KEY="], among: [add]).count, 0, "one line of two isn't the block")
    }

    func testListingsAndShortLinesAreNotTheBlock() {
        let ignore = FileAdd(file: ".gitignore", lines: ["dist", ".env"])
        XCTAssertEqual(FileAdds.blocks(in: ["dist", ".env"], among: [ignore]).count, 0, "ls output starts at the row's start")
        XCTAssertNil(FileAdds.find(in: "  }", among: [FileAdd(file: ".env", lines: ["}"])]), "too short to mean anything")
    }

    func testTheBacktickedFileWinsAndShellFencedContentCounts() {
        XCTAssertEqual(FileAdds.target(in: "Set up the SDK in Node.js, then add these to `.env`:"), ".env")
        XCTAssertEqual(FileAdds.adds(inReply: "Add these to .env:\n```bash\nKEY=\nexport OTHER=1\n```").first?.lines,
                       ["KEY=", "export OTHER=1"])
    }

    func testAddAppendsOnALineOfItsOwnAndSkipsWhatIsThere() {
        let env = "# Database\nDATABASE_URL=x\nSTRIPE_SECRET_KEY=sk_old"
        let result = FileAdds.appended(["STRIPE_SECRET_KEY=", "STRIPE_WEBHOOK_SECRET="], to: env, envFile: true)
        XCTAssertEqual(result.text, env + "\nSTRIPE_WEBHOOK_SECRET=\n", "a key already set isn't added twice")
        XCTAssertEqual(result.added, ["STRIPE_WEBHOOK_SECRET="])
        XCTAssertEqual(FileAdds.appended(["node_modules/"], to: "dist/\r\n", envFile: false).text, "dist/\r\nnode_modules/\r\n")
        XCTAssertEqual(FileAdds.appended(["x"], to: "", envFile: false).text, "x\n")
        XCTAssertEqual(FileAdds.appended(["dist/"], to: "dist/\n", envFile: false).added, [])
    }
}

/// Saving what Add opened (FE1): only inside the project, and a new .env only its owner reads.
@MainActor
final class FileAddSaveTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("add-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("project"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testANewEnvIsMadeOnSaveForItsOwnerOnly() async throws {
        let path = dir.appendingPathComponent("project/.env").path
        let doc = FileDoc(path: path, agentName: "Claude 1")
        doc.root = dir.appendingPathComponent("project").path
        let problem = await doc.startEditing(adding: ["KEY="])
        XCTAssertNil(problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "Add writes nothing")
        let saved = await doc.save()
        XCTAssertNil(saved)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "KEY=\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
    }

    func testALinkPutThereAfterAddIsNeverWrittenThrough() async throws {
        let outside = dir.appendingPathComponent("outside.txt")
        try Data().write(to: outside)
        let path = dir.appendingPathComponent("project/.env").path
        let doc = FileDoc(path: path, agentName: "Claude 1")
        doc.root = dir.appendingPathComponent("project").path
        _ = await doc.startEditing(adding: ["KEY=secret"])
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: outside.path)
        let problem = await doc.save()
        XCTAssertNotNil(problem)
        XCTAssertEqual(try Data(contentsOf: outside), Data(), "the file outside is untouched")
    }
}
