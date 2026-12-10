import XCTest
@testable import CoralTerminal

/// Environment variables (Figma EV1 to EV9): reading .env files, the keys code reads, which file an app loads, and
/// setting keys safely.
final class EnvVarsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "env-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func path(_ p: String) -> String { root.appending(path: p).standardizedFileURL.path }

    // MARK: Reading

    func testEntriesTakeQuotesAndCommentsOff() {
        let text = "# db\nexport A=1\nB=\"two words\"\nC='x # y'\nD=plain # note\nE=\nnot a line\nF=\"a\\nb\"\n"
        let entries = EnvVars.entries(text)
        XCTAssertEqual(entries.map(\.key), ["A", "B", "C", "D", "E", "F"])
        XCTAssertEqual(entries.map(\.value), ["1", "two words", "x # y", "plain", "", "a\nb"])
        XCTAssertEqual(entries.first?.line, 2)
    }

    func testTemplatesAndKeyNames() {
        XCTAssertTrue(EnvVars.isTemplate(".env.example"))
        XCTAssertTrue(EnvVars.isTemplate(".env.sample"))
        XCTAssertFalse(EnvVars.isTemplate(".env.local"))
        XCTAssertTrue(EnvVars.isKeyName("STRIPE_SECRET_KEY"))
        XCTAssertTrue(EnvVars.isKeyName("_x1"))
        XCTAssertFalse(EnvVars.isKeyName("1ABC"))
        XCTAssertFalse(EnvVars.isKeyName("A-B"))
        XCTAssertFalse(EnvVars.isKeyName("A B"))
        XCTAssertFalse(EnvVars.isKeyName(""))
    }

    func testPastedLinesLastWins() throws {
        let pairs = try XCTUnwrap(EnvVars.pasted("A=1\n# c\nB='two'\nA=3\nbad line"))
        XCTAssertEqual(pairs.map(\.key), ["B", "A"])
        XCTAssertEqual(pairs.map(\.value), ["two", "3"])
        XCTAssertNil(EnvVars.pasted("just words"))
    }

    // MARK: Writing

    func testValuesQuotedOnlyWhenNeeded() {
        XCTAssertEqual(EnvVars.formatted("sk_test_51Q"), "sk_test_51Q")
        XCTAssertEqual(EnvVars.formatted("postgres://u:p@localhost:5432/db"), "postgres://u:p@localhost:5432/db")
        XCTAssertEqual(EnvVars.formatted("two words"), "'two words'")
        XCTAssertEqual(EnvVars.formatted("a#b"), "'a#b'")
        XCTAssertEqual(EnvVars.formatted("it's"), "\"it's\"")
        XCTAssertEqual(EnvVars.formatted("l1\nl2"), "\"l1\\nl2\"")
        XCTAssertEqual(EnvVars.formatted(""), "")
        // What is written reads back the same.
        for value in ["two words", "it's \"q\"", "l1\nl2", "a\\b", "x#y", "$HOME"] {
            XCTAssertEqual(EnvVars.entries("K=\(EnvVars.formatted(value))").first?.value, value, value)
        }
    }

    func testSettingReplacesInPlaceAndAppends() {
        let text = "# keys\nexport A=old\nB=keep\n"
        let result = EnvVars.setting([("A", "new"), ("C", "added")], in: text)
        XCTAssertEqual(result.text, "# keys\nexport A=new\nB=keep\nC=added\n")
        XCTAssertEqual(result.added, ["C"])
        XCTAssertEqual(result.changed, ["A"])
        XCTAssertEqual(EnvVars.setting([("A", "1")], in: "").text, "A=1\n")
        XCTAssertEqual(EnvVars.setting([("A", "1")], in: "B=2").text, "B=2\nA=1\n")
        let same = EnvVars.setting([("B", "keep")], in: text)
        XCTAssertTrue(same.added.isEmpty && same.changed.isEmpty)
    }

    func testSaveMakesAPrivateFileAndKeepsAnOldOnesPermissions() throws {
        let fresh = path(".env.local")
        XCTAssertEqual(EnvWrites.save([("A", "1")], to: fresh, root: root.path), .saved(added: ["A"], changed: []))
        XCTAssertEqual(try String(contentsOfFile: fresh, encoding: .utf8), "A=1\n")
        let mode = try FileManager.default.attributesOfItem(atPath: fresh)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)

        try write("B=2\r\nC=3\r\n", ".env")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: path(".env"))
        XCTAssertEqual(EnvWrites.save([("C", "4"), ("D", "5")], to: path(".env"), root: root.path),
                       .saved(added: ["D"], changed: ["C"]))
        XCTAssertEqual(try String(contentsOfFile: path(".env"), encoding: .utf8), "B=2\r\nC=4\r\nD=5\r\n")
        let kept = try FileManager.default.attributesOfItem(atPath: path(".env"))[.posixPermissions] as? NSNumber
        XCTAssertEqual(kept?.intValue, 0o640)
    }

    func testSaveRefusesOutsideTheProjectAndBadKeys() throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "env-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        // A link inside the project that leads out of it.
        try FileManager.default.createSymbolicLink(atPath: path(".env"), withDestinationPath: outside.appending(path: "x.env").path)
        guard case .failed = EnvWrites.save([("A", "1")], to: path(".env"), root: root.path) else {
            return XCTFail("wrote through a link out of the project")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appending(path: "x.env").path))
        try FileManager.default.createSymbolicLink(atPath: path("linked"), withDestinationPath: outside.path)
        guard case .failed = EnvWrites.save([("A", "1")], to: path("linked/.env"), root: root.path) else {
            return XCTFail("wrote into a linked folder out of the project")
        }
        guard case .failed = EnvWrites.save([("A B", "1")], to: path(".env.local"), root: root.path) else {
            return XCTFail("wrote a bad key")
        }
        guard case .failed = EnvWrites.save([("A", "1")], to: path("nope/.env"), root: root.path) else {
            return XCTFail("made a folder")
        }
    }

    // MARK: Keys code reads

    func testKeysReadAcrossLanguages() {
        let source = """
        const a = process.env.STRIPE_SECRET_KEY; const b = process.env["WEBHOOK_SECRET"]
        const c = import.meta.env.VITE_API_URL; if (process.env.NODE_ENV) {}
        key = os.environ["OPENAI_API_KEY"]; os.getenv('DB_URL'); os.environ.get("REDIS_URL")
        x := os.Getenv("GO_TOKEN"); ENV.fetch("RAILS_KEY"); Deno.env.get("DENO_KEY"); env::var("RUST_KEY")
        process.env.PORT; process.env.npm_package_version; process.env.VERCEL_URL
        """
        XCTAssertEqual(EnvVars.keysRead(source), ["STRIPE_SECRET_KEY", "WEBHOOK_SECRET", "VITE_API_URL", "OPENAI_API_KEY",
                                                  "DB_URL", "REDIS_URL", "GO_TOKEN", "RAILS_KEY", "DENO_KEY", "RUST_KEY"])
    }

    // MARK: What loads an app's files (EV8)

    func testNextLoadsEnvLocalFirst() {
        let found = EnvVars.loads(packageJSON: #"{"dependencies":{"next":"15.0.0","react":"19"}}"#, gemfile: nil,
                                  compose: nil, sources: [])
        XCTAssertEqual(found.loader, "Next.js")
        XCTAssertEqual(found.files.first?.file, ".env.local")
        XCTAssertEqual(found.files.first?.reason, "Next.js loads it")
        XCTAssertTrue(found.files.contains { $0.file == ".env" })
    }

    func testNamedFilesWinOverPlainDotenv() {
        let script = EnvVars.loads(packageJSON: #"{"scripts":{"dev":"node --env-file=.env.dev server.js"}}"#,
                                   gemfile: nil, compose: nil, sources: [])
        XCTAssertEqual(script.files.map(\.file), [".env.dev"])
        XCTAssertEqual(script.loader, "node --env-file")
        let plain = EnvVars.loads(packageJSON: #"{"dependencies":{"dotenv":"16"}}"#, gemfile: nil, compose: nil,
                                  sources: ["require('dotenv').config()"])
        XCTAssertEqual(plain.files.map(\.file), [".env"])
        XCTAssertEqual(plain.files.first?.reason, "dotenv reads it")
        let named = EnvVars.loads(packageJSON: nil, gemfile: nil, compose: nil,
                                  sources: ["dotenv.config({ path: './config/.env.local' })", "import 'dotenv/config'"])
        XCTAssertEqual(named.files.map(\.file), ["config/.env.local", ".env"])
        let python = EnvVars.loads(packageJSON: nil, gemfile: nil, compose: nil, sources: ["load_dotenv(\".env.prod\")"])
        XCTAssertEqual(python.files.map(\.file), [".env.prod"])
        let newline = EnvVars.loads(packageJSON: nil, gemfile: nil, compose: nil, sources: ["config({ path: '.env.local\nsrc' })"])
        XCTAssertTrue(newline.files.isEmpty, "never a name with a control character")
    }

    func testComposeEnvFiles() {
        let one = EnvVars.loads(packageJSON: nil, gemfile: nil, compose: "services:\n  web:\n    env_file: .env.web\n", sources: [])
        XCTAssertEqual(one.files.map(\.file), [".env.web"])
        let list = EnvVars.loads(packageJSON: nil, gemfile: nil,
                                 compose: "services:\n  web:\n    env_file:\n      - .env\n      - ./.env.local\n", sources: [])
        XCTAssertEqual(list.files.map(\.file), [".env", ".env.local"])
    }

    func testNothingTellsMeansNoLoader() {
        let found = EnvVars.loads(packageJSON: #"{"dependencies":{"express":"4"}}"#, gemfile: nil, compose: nil, sources: [])
        XCTAssertNil(found.loader)
        XCTAssertTrue(found.files.isEmpty)
    }

    // MARK: Scanning a project

    func testScanFindsFilesNeededKeysAndTargets() throws {
        try write("DATABASE_URL=postgres://localhost/db\nSESSION_SECRET=abc\n", ".env.local")
        try write("STRIPE_KEY=\nDATABASE_URL=\n", ".env.example")
        try write("console.log(process.env.DATABASE_URL, process.env.API_TOKEN)", "index.js")
        try write(#"{"dependencies":{"next":"15"}}"#, "dashboard/package.json")
        try write("export const send = () => [process.env.GMAIL_USER, process.env.GMAIL_APP_PASSWORD]",
                  "dashboard/app/actions.ts")
        try write("process.env.FROM_A_DEPENDENCY", "node_modules/x/index.js")
        try write("process.env.FROM_GIT", ".git/hooks/x.js")
        try write("A=1\n", "worker/.env")
        try write(#"{"name":"worker"}"#, "worker/package.json")

        let scan = EnvVars.scan(root.path)
        XCTAssertEqual(scan.ownFiles.map(\.shown), [".env.local", "worker/.env"])
        XCTAssertEqual(scan.files.filter(\.template).map(\.shown), [".env.example"])
        let needed = Dictionary(uniqueKeysWithValues: scan.needed.map { ($0.key, $0) })
        XCTAssertEqual(Set(needed.keys), ["API_TOKEN", "STRIPE_KEY", "GMAIL_USER", "GMAIL_APP_PASSWORD"])
        XCTAssertEqual(needed["GMAIL_USER"]?.app, path("dashboard"))
        XCTAssertEqual(needed["GMAIL_USER"]?.seenIn, "dashboard/app/actions.ts")
        XCTAssertEqual(needed["STRIPE_KEY"]?.seenIn, ".env.example")
        XCTAssertEqual(needed["API_TOKEN"]?.app, root.path)

        let dashboard = try XCTUnwrap(scan.apps.first { $0.folder == path("dashboard") })
        XCTAssertEqual(dashboard.loader, "Next.js")
        XCTAssertEqual(dashboard.shown, "dashboard/")
        let targets = EnvVars.targets(for: dashboard, in: scan)
        let pick = try XCTUnwrap(EnvVars.defaultTarget(targets))
        XCTAssertEqual(pick.shown, "dashboard/.env.local")
        XCTAssertEqual(pick.reason, "Next.js loads it")
        XCTAssertFalse(pick.exists)
        let worker = try XCTUnwrap(targets.first { $0.shown == "worker/.env" })
        XCTAssertFalse(worker.read)
        XCTAssertEqual(worker.reason, "another app (worker/)")

        // The root app: nothing tells what loads it, so its own files, and Coral says so.
        let rootApp = try XCTUnwrap(scan.apps.first { $0.folder == root.path })
        let rootPick = try XCTUnwrap(EnvVars.defaultTarget(EnvVars.targets(for: rootApp, in: scan)))
        XCTAssertEqual(rootPick.shown, ".env.local")
        XCTAssertEqual(rootPick.reason, "Coral couldn't tell what reads it")
    }

    func testAFileAboveTheProjectIsNeverRead() throws {
        try write("load_dotenv('../secret.env')\nos.getenv('X')", "main.py")
        let scan = EnvVars.scan(root.path)
        XCTAssertTrue(scan.apps.allSatisfy { $0.reads.isEmpty })
    }

    func testAKeyInAFileTheAppLoadsIsntNeeded() throws {
        try write("DB_URL=x\n", "config/.env")
        try write("require('dotenv').config({ path: 'config/.env' }); process.env.DB_URL", "index.js")
        XCTAssertTrue(EnvVars.scan(root.path).needed.isEmpty)
    }

    func testMultiLineValues() {
        let text = "A=1\nKEY=\"-----BEGIN\nabc\n-----END\"\nB=2\n"
        XCTAssertEqual(EnvVars.entries(text).map(\.key), ["A", "KEY", "B"])
        XCTAssertEqual(EnvVars.entries(text)[1].value, "-----BEGIN\nabc\n-----END")
        XCTAssertEqual(EnvVars.setting([("KEY", "new")], in: text).text, "A=1\nKEY=new\nB=2\n")
    }

    func testSaveRefusesLinksInsideTheProject() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "public"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path("pub"), withDestinationPath: path("public"))
        guard case .failed = EnvWrites.save([("A", "1")], to: path("pub/.env"), root: root.path) else {
            return XCTFail("wrote through a linked folder")
        }
        try write("var x = 1\n", "public/config.js")
        try FileManager.default.createSymbolicLink(atPath: path(".env.local"), withDestinationPath: path("public/config.js"))
        guard case .failed = EnvWrites.save([("A", "1")], to: path(".env.local"), root: root.path) else {
            return XCTFail("wrote through a linked file")
        }
        XCTAssertEqual(try String(contentsOfFile: path("public/config.js"), encoding: .utf8), "var x = 1\n")
        guard case .failed = EnvWrites.save([("A", "1")], to: path("a\nb/.env"), root: root.path) else {
            return XCTFail("took a control character")
        }
    }

    func testAKeySetAboveTheAppIsntNeeded() throws {
        try write("SHARED=1\n", ".env")
        try write(#"{"name":"api"}"#, "api/package.json")
        try write("process.env.SHARED; process.env.OWN", "api/index.js")
        let scan = EnvVars.scan(root.path)
        XCTAssertEqual(scan.needed.map(\.key), ["OWN"])
    }

    // MARK: Git (EV3)

    private func git(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/git")
        p.arguments = ["-C", root.path] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
    }

    func testGitStatesAndIgnore() async throws {
        guard await GitChanges.available.value else { throw XCTSkip("git isn't installed") }
        var state: EnvGitState
        state = await EnvWrites.gitState(path(".env")); XCTAssertEqual(state, .noRepo)
        try git(["init", "-q"])
        try write(".env.local\n", ".gitignore")
        state = await EnvWrites.gitState(path(".env.local")); XCTAssertEqual(state, .ignored)
        state = await EnvWrites.gitState(path(".env")); XCTAssertEqual(state, .notIgnored)
        try write("A=1\n", "app/.env")
        try git(["add", "-f", "app/.env"])
        state = await EnvWrites.gitState(path("app/.env")); XCTAssertEqual(state, .tracked)

        let problem = await EnvWrites.ignore(path(".env"), root: root.path)
        XCTAssertNil(problem)
        state = await EnvWrites.gitState(path(".env")); XCTAssertEqual(state, .ignored)
        XCTAssertEqual(try String(contentsOfFile: path(".gitignore"), encoding: .utf8), ".env.local\n/.env\n")
        // Twice adds nothing.
        _ = await EnvWrites.ignore(path(".env"), root: root.path)
        XCTAssertEqual(try String(contentsOfFile: path(".gitignore"), encoding: .utf8), ".env.local\n/.env\n")

        // A repository that starts above the project: the .gitignore written is the project's own.
        let project = root.appending(path: "sub").path
        try write("", "sub/keep")
        let problem2 = await EnvWrites.ignore(project + "/.env", root: project)
        XCTAssertNil(problem2)
        XCTAssertEqual(try String(contentsOfFile: path("sub/.gitignore"), encoding: .utf8), "/.env\n")
        XCTAssertEqual(try String(contentsOfFile: path(".gitignore"), encoding: .utf8), ".env.local\n/.env\n")
    }

    // MARK: The action (EV4)

    @MainActor
    func testProjectEnvAction() throws {
        // Never by name (the CLI, an agent's shell): only the person's click, key or menu.
        XCTAssertFalse(CoralAction.Name.projectEnv.byName)
        XCTAssertThrowsError(try CoralAction(name: "project.env"))
        XCTAssertEqual(CoralAction.Name.projectEnv.fromViews, .never)
        XCTAssertEqual(CommandList.entry(for: .projectEnv)?.title, "Environment variables")
    }
}
