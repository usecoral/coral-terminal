import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// K7 · files (docs/39 section 6, Lane E): a mod reads and writes only its project (with the card), its own folder, a
/// folder the person picked and files they dropped, through the app's broker; never secrets, never what runs code,
/// never through a link, never past its limits. Every test has its own temp folder with a project, a home, the mods'
/// data folders and a place outside; nothing reads the person's own files.
@MainActor
final class ModFilesTests: XCTestCase {
    private var root: String!
    private var project: String!
    private var outside: String!
    private var home: String!
    private var folder: ConfigFolder!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var manager: PartsManager!
    private var files: ModFiles!
    private var feed: ModFileFeed!
    private var answers: [(event: String, payload: JSONValue)] = []

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ModFiles-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        root = RealPath.of(base)!
        project = root + "/project"
        outside = root + "/outside"
        home = root + "/home"
        for path in [project!, outside!, home!, home + "/Library", project + "/docs", project + "/src", project + "/.git"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        folder = ConfigFolder(url: URL(fileURLWithPath: root + "/App/Config", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/notes"), withIntermediateDirectories: true)
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        let projects = [project!]
        broker.projectFolders = { projects }
        broker.home = home
        // Refusals pause a mod (P2.4); here each test makes many on purpose (`testRefusalsPauseTheMod` holds the rule).
        broker.limits.refusals = 1_000
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        manager.broker = broker
        let folders = ["p1": project!]
        manager.projectFolder = { folders[$0] }
        files = try XCTUnwrap(ModFiles.of(manager))
        feed = try XCTUnwrap(ModFileFeed.of(manager))
        files.dataRoot = URL(fileURLWithPath: root + "/App/ModData", isDirectory: true)
        files.home = home
        files.picked = MemoryPickedStore()
        files.chooseFolder = { _ in nil }
        // The temporary folders the tests make are under /private/var/folders, which a person can't pick.
        files.pickRefused = []
        answers = []
    }

    override func tearDown() async throws {
        manager.stop()
        try? FileManager.default.removeItem(atPath: root)
    }

    // MARK: Helpers

    private func manifest(_ powers: String = #"{ "reads": ["files"], "writes": ["files"] }"#, id: String = "notes") throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "\#(id)", "name": "Notes inbox", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
    }

    @discardableResult
    private func grant(_ manifest: PartManifest) throws -> ModGrant {
        try broker.grant(manifest, project: project, programs: [:]).get()
    }

    private func context(_ manifest: PartManifest, _ activation: ModActivation? = .press, copy: String = "notes") -> ModEffectContext {
        ModEffectContext(mod: manifest.id, copy: copy, event: "go", activation: activation.map(ModActivationGrant.init), project: "p1", window: nil,
                         manifest: manifest, stale: false, answer: { [weak self] event, payload in
                             self?.answers.append((event, payload))
                             return true
                         })
    }

    private func put(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    private func readEffect(_ path: String, in place: String = "project", parse: String = "text") -> ModEffect {
        ModEffect(kind: "file.read", args: ["path": .string(path), "in": .string(place), "parse": .string(parse), "onResult": .string("read")])
    }

    private func writeEffect(_ path: String, _ text: String, in place: String = "project", expected: String? = nil) -> ModEffect {
        ModEffect(kind: "file.write", args: ["path": .string(path), "text": .string(text), "in": .string(place),
                                             "expected": expected.map(JSONValue.string) ?? .null, "onResult": .string("wrote")])
    }

    /// What the last `onResult` said: the value, or the error.
    private var last: JSONValue? { answers.last?.payload }

    private func projectRoot(_ manifest: PartManifest) throws -> ModFiles.Root {
        try files.root(.project, mod: manifest, project: "p1").get()
    }

    private func reads(_ path: String, _ manifest: PartManifest) throws -> String? {
        try? files.readText(path, in: projectRoot(manifest), mod: manifest.id).map { String(decoding: $0, as: UTF8.self) }.get()
    }

    private func refusal(_ path: String, _ manifest: PartManifest) throws -> String? {
        if case .failure(let refusal) = files.readText(path, in: try projectRoot(manifest), mod: manifest.id) { return refusal.reason }
        return nil
    }

    // MARK: Reading a project

    /// Reads inside the project pass; `../`, an absolute path, a link pointing out, `.env`, `.git/config` and `id_rsa`
    /// are refused, and so are the same names in another letter case, full width or with a character that draws
    /// nothing in them.
    func testReadsStayInsideTheProjectAndOffSecrets() throws {
        let mod = try manifest()
        try grant(mod)
        try put("# Hi\n", project + "/README.md")
        try put("SECRET=1", project + "/.env")
        try put("SECRET=1", project + "/.env.local")
        try put("[core]", project + "/.git/config")
        try put("key", project + "/id_rsa")
        try put("key", project + "/server.pem")
        try put("key", project + "/tls.key")
        try put("away", outside + "/away.md")
        try FileManager.default.createDirectory(atPath: project + "/.ssh", withIntermediateDirectories: true)
        try put("key", project + "/.ssh/config")
        try FileManager.default.createSymbolicLink(atPath: project + "/out.md", withDestinationPath: outside + "/away.md")
        try FileManager.default.createSymbolicLink(atPath: project + "/in.md", withDestinationPath: project + "/README.md")
        try FileManager.default.createSymbolicLink(atPath: project + "/env-link", withDestinationPath: project + "/.env")

        XCTAssertEqual(try reads("README.md", mod), "# Hi\n")
        XCTAssertEqual(try reads("in.md", mod), "# Hi\n", "a link that stays inside is read")
        for path in ["../outside/away.md", "docs/../../outside/away.md", outside + "/away.md", "~/x", "out.md", ".env", ".env.local",
                     ".git/config", "id_rsa", "server.pem", "tls.key", ".ssh/config", "env-link", "./README.md", "docs//x", ""] {
            XCTAssertNotNil(try refusal(path, mod), path)
        }
        // Case, width and invisible characters: the disk may take each for the secret's own name.
        for name in [".ENV", ".Env.local", "ID_RSA", "Server.PEM", "tls.\u{212A}EY", "\u{FF0E}env", ".e\u{200B}nv", "\u{FF29}\u{FF24}_rsa"] {
            XCTAssertTrue(ModFileRules.readDenied(name), name)
        }
        XCTAssertFalse(ModFileRules.readDenied("environment.md"))
        XCTAssertFalse(ModFileRules.readDenied("keys.md"))
        // A read of a file that isn't text, or is too large, is refused.
        try Data([0x41, 0, 0x42]).write(to: URL(fileURLWithPath: project + "/bin.dat"))
        XCTAssertEqual(try refusal("bin.dat", mod), "not text (UTF-8 with no NUL), so it is not read")
        try Data(repeating: 0x41, count: ModFileRules.readBytes + 1).write(to: URL(fileURLWithPath: project + "/big.txt"))
        XCTAssertNotNil(try refusal("big.txt", mod))
        XCTAssertNotNil(try refusal("docs", mod), "a folder is not read")
    }

    /// Without `reads: files`, or without the person's yes in this project, nothing of the project is read.
    func testAProjectNeedsThePowerAndTheYes() throws {
        try put("x", project + "/README.md")
        let none = try manifest(#"{}"#)
        XCTAssertEqual(files.read(readEffect("README.md"), context(none)), .refused("reads or writes: files is not under powers in mod.json"))
        let mod = try manifest()
        XCTAssertEqual(files.read(readEffect("README.md"), context(mod)), .refused("the mod has no yes for these powers in this project"))
        XCTAssertEqual(last?["ok"], .bool(false))
        try grant(mod)
        XCTAssertEqual(files.read(readEffect("README.md"), context(mod)), .done)
        XCTAssertEqual(last?["value"], .string("x"))
        broker.revoke(mod.id)
        XCTAssertEqual(files.read(readEffect("README.md"), context(mod)), .refused("the mod has no yes for these powers in this project"))
    }

    /// A glob grant refuses outside its glob, `**` never crosses a hidden part, and a link inside the glob that leads
    /// out of it is refused.
    func testAGlobGrantStaysInItsGlob() throws {
        let mod = try manifest(#"{ "reads": ["files:docs/**"] }"#)
        try grant(mod)
        try put("a", project + "/docs/a.md")
        try put("b", project + "/docs/deep/b.md")
        try put("h", project + "/docs/.hidden/h.md")
        try put("r", project + "/README.md")
        try FileManager.default.createSymbolicLink(atPath: project + "/docs/readme-link.md", withDestinationPath: project + "/README.md")
        XCTAssertEqual(try reads("docs/a.md", mod), "a")
        XCTAssertEqual(try reads("docs/deep/b.md", mod), "b")
        XCTAssertNotNil(try refusal("README.md", mod))
        XCTAssertNotNil(try refusal("docs/.hidden/h.md", mod))
        XCTAssertNotNil(try refusal("docs/readme-link.md", mod))

        XCTAssertTrue(ModFileRules.matches("docs/*.md", ["docs", "a.md"]))
        XCTAssertFalse(ModFileRules.matches("docs/*.md", ["docs", "deep", "a.md"]))
        XCTAssertTrue(ModFileRules.matches("**/*.md", ["a", "b", "c.md"]))
        XCTAssertFalse(ModFileRules.matches("**/*.md", ["a", ".b", "c.md"]))
        XCTAssertFalse(ModFileRules.matches("*", [".env"]))
        XCTAssertTrue(ModFileRules.matches("src/?.ts", ["src", "a.ts"]))
        XCTAssertFalse(ModFileRules.matches("src/?.ts", ["src", "ab.ts"]))
        // Many `**` and `*` stay quick: no pattern takes more than a table's work.
        let many = Array(repeating: "**", count: 60).joined(separator: "/") + "/x"
        XCTAssertFalse(ModFileRules.matches(many, Array(repeating: "a", count: 200)))

        // A list holds only what the glob and the grant both cover, never a hidden part or a link.
        let found = try files.list("docs/**", in: projectRoot(mod), mod: mod.id).get().map { $0.parts.joined(separator: "/") }
        XCTAssertEqual(found, ["docs/a.md", "docs/deep/b.md"])
    }

    // MARK: Writing

    /// `writeFile` with a stale `expected` changes nothing and hands back the current text; with the right one it writes.
    func testAStaleExpectedFailsWithTheCurrentText() throws {
        let mod = try manifest()
        try grant(mod)
        try put("now", project + "/docs/notes.md")
        XCTAssertEqual(files.write(writeEffect("docs/notes.md", "mine", expected: "before"), context(mod)), .done)
        XCTAssertEqual(last?["ok"], .bool(false))
        XCTAssertEqual(last?["current"], .string("now"))
        XCTAssertEqual(try String(contentsOfFile: project + "/docs/notes.md", encoding: .utf8), "now")
        XCTAssertEqual(files.write(writeEffect("docs/notes.md", "mine", expected: "now"), context(mod)), .done)
        XCTAssertEqual(last?["ok"], .bool(true))
        XCTAssertEqual(try String(contentsOfFile: project + "/docs/notes.md", encoding: .utf8), "mine")
        // A new file in a new folder.
        XCTAssertEqual(files.write(writeEffect("docs/new/today.md", "hi"), context(mod)), .done)
        XCTAssertEqual(try String(contentsOfFile: project + "/docs/new/today.md", encoding: .utf8), "hi")
    }

    /// A write never makes a file executable, never follows a link (the link's target stays as it was), never writes
    /// a file with other names or one that can be run, and never touches what runs code or steers an agent.
    func testAWriteNeverRunsCodeOrFollowsALink() throws {
        let mod = try manifest()
        try grant(mod)
        let path = project + "/docs/plain.md"
        try put("old", path)
        chmod(path, 0o664)
        XCTAssertEqual(files.write(writeEffect("docs/plain.md", "new"), context(mod)), .done)
        var info = stat()
        XCTAssertEqual(lstat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o111, 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o664, "its read and write bits stay")
        XCTAssertEqual(files.write(writeEffect("docs/fresh.md", "new"), context(mod)), .done)
        XCTAssertEqual(lstat(project + "/docs/fresh.md", &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o644)

        // A link as the file, and as a folder on the way: refused, the target untouched.
        try put("theirs", outside + "/target.md")
        try FileManager.default.createSymbolicLink(atPath: project + "/docs/link.md", withDestinationPath: outside + "/target.md")
        try FileManager.default.createSymbolicLink(atPath: project + "/linked", withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(atPath: project + "/docs/inner-link.md", withDestinationPath: project + "/docs/plain.md")
        for target in ["docs/link.md", "linked/target.md", "docs/inner-link.md"] {
            XCTAssertNotEqual(files.write(writeEffect(target, "pwned"), context(mod)), .done, target)
        }
        XCTAssertEqual(try String(contentsOfFile: outside + "/target.md", encoding: .utf8), "theirs")
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "new")

        // A hard link to a file outside, and a script that can be run.
        try put("rc", outside + "/zshrc")
        XCTAssertEqual(link(outside + "/zshrc", project + "/docs/hard.md"), 0)
        XCTAssertEqual(files.write(writeEffect("docs/hard.md", "pwned"), context(mod)), .refused("the file has other names (a hard link), so it is never written"))
        XCTAssertEqual(try String(contentsOfFile: outside + "/zshrc", encoding: .utf8), "rc")
        try put("echo hi", project + "/build.sh")
        chmod(project + "/build.sh", 0o755)
        XCTAssertEqual(files.write(writeEffect("build.sh", "rm -rf ~"), context(mod)), .refused("the file can be run, so a mod never changes it"))

        // What runs code or steers an agent, in any case.
        for name in ["CLAUDE.md", "claude.md", "CLAUDE.local.md", "AGENTS.md", "docs/AGENTS.md", ".claude/settings.json", ".mcp.json", ".husky/pre-commit",
                     ".vscode/tasks.json", ".github/workflows/ci.yml", ".git/hooks/pre-commit", "Makefile", "GNUmakefile", "justfile",
                     "lefthook.yml", ".envrc", ".npmrc", "docs/id_ed25519", "\u{FF23}LAUDE.md", "C\u{200B}LAUDE.md"] {
            XCTAssertNotEqual(files.write(writeEffect(name, "x"), context(mod)), .done, name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: project + "/" + name), name)
        }
        XCTAssertNotEqual(files.write(writeEffect("docs/x.md", "a\u{0}b"), context(mod)), .done, "text only")
        XCTAssertNotEqual(files.write(writeEffect("docs/x.md", String(repeating: "a", count: ModFileRules.writeBytes + 1)), context(mod)), .done)
        // No leftovers from a write.
        let names = try FileManager.default.contentsOfDirectory(atPath: project + "/docs")
        XCTAssertFalse(names.contains { $0.hasPrefix(".coral-write-") })
    }

    /// A project write needs a person's activation; the mod's own folder doesn't (docs/39 section 1.2).
    func testAProjectWriteNeedsAPerson() throws {
        let mod = try manifest()
        try grant(mod)
        XCTAssertEqual(manager.dispatch([writeEffect("docs/a.md", "x")], context(mod, nil)).first,
                       .refused("only a press, a menu item, a key or a command may do it, and go is none"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project + "/docs/a.md"))
        XCTAssertEqual(manager.dispatch([writeEffect("a.md", "x", in: "data")], context(mod, nil)).first, .done)
        XCTAssertEqual(manager.dispatch([writeEffect("docs/a.md", "x")], context(mod, .key)).first, .done)
    }

    /// A writes grant narrowed by a glob writes only there.
    func testAWritesGlobStaysInItsGlob() throws {
        let mod = try manifest(#"{ "reads": ["files"], "writes": ["files:notes/**"] }"#)
        try grant(mod)
        XCTAssertEqual(files.write(writeEffect("notes/a.md", "x"), context(mod)), .done)
        XCTAssertNotEqual(files.write(writeEffect("package.json", "{}"), context(mod)), .done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project + "/package.json"))
    }

    /// A write grant alone never reads: a stale `expected` says so without what the file holds.
    func testAWriteGrantAloneNeverReadsBack() throws {
        let mod = try manifest(#"{ "writes": ["files:notes/**"] }"#)
        try grant(mod)
        try put("PRIVATE", project + "/notes/a.md")
        XCTAssertEqual(files.write(writeEffect("notes/a.md", "x", expected: "guess"), context(mod)), .refused("expected needs reads: files over notes/a.md"))
        XCTAssertEqual(last, .object(["ok": .bool(false), "error": .string("expected needs reads: files over notes/a.md")]))
        XCTAssertEqual(try String(contentsOfFile: project + "/notes/a.md", encoding: .utf8), "PRIVATE")
    }

    /// A mod's own folder is held to 64 MB and 2,000 entries.
    func testTheDataFolderIsCapped() throws {
        let mod = try manifest(#"{}"#)
        let mine = try files.dataFolder(mod.id).get()
        for n in 0..<ModFiles.dataFolderEntries { FileManager.default.createFile(atPath: mine + "/f\(n)", contents: nil) }
        XCTAssertEqual(files.write(writeEffect("one-more.md", "x", in: "data"), context(mod)), .refused("the mod's own folder is full (64 MB, 2000 files)"))
    }

    // MARK: The mod's own folder

    /// The data folder needs no grant, is 0700, is never reached through a link, and goes with the mod.
    func testTheDataFolderIsFreeAndGoesWithTheMod() throws {
        let mod = try manifest(#"{}"#)
        XCTAssertEqual(files.write(writeEffect("notes.json", #"{"n":1}"#, in: "data"), context(mod)), .done)
        XCTAssertEqual(last?["ok"], .bool(true))
        XCTAssertEqual(files.read(readEffect("notes.json", in: "data", parse: "json"), context(mod)), .done)
        XCTAssertEqual(last?["value"], .object(["n": .number(1)]))
        let mine = root + "/App/ModData/notes"
        var info = stat()
        XCTAssertEqual(lstat(mine, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        // A link put in the folder is never followed, for reading or writing.
        try put("theirs", outside + "/x.md")
        try FileManager.default.createSymbolicLink(atPath: mine + "/x.md", withDestinationPath: outside + "/x.md")
        try FileManager.default.createSymbolicLink(atPath: mine + "/away", withDestinationPath: outside)
        XCTAssertNotEqual(files.read(readEffect("x.md", in: "data"), context(mod)), .done)
        XCTAssertNotEqual(files.read(readEffect("away/x.md", in: "data"), context(mod)), .done)
        XCTAssertNotEqual(files.write(writeEffect("away/x.md", "pwned", in: "data"), context(mod)), .done)
        XCTAssertEqual(try String(contentsOfFile: outside + "/x.md", encoding: .utf8), "theirs")
        // Nothing of the project's log: the folder is the mod's own.
        XCTAssertTrue(store.uses(mod: mod.id, limit: 10).isEmpty)
        files.forget(mod.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mine))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside + "/x.md"), "a link's target never goes with it")
    }

    // MARK: Picked folders

    /// A folder the person picked outside the project reads; `/`, `~`, `~/Library`, a folder holding home and one of
    /// keys are refused with words; a picked folder later swapped for a link is refused.
    func testAPickedFolderReadsAndHomeIsRefused() async throws {
        let mod = try manifest(#"{}"#)
        try put("far", outside + "/far.md")
        var chosen = outside!
        files.chooseFolder = { _ in URL(fileURLWithPath: chosen) }
        XCTAssertEqual(manager.dispatch([ModEffect(kind: "folder.pick", args: ["prompt": .string("Your notes"), "onResult": .string("picked")])],
                                        context(mod, .press)).first, .done)
        try await until { !self.answers.isEmpty }
        XCTAssertEqual(last, .object(["ok": .bool(true), "id": .string("p1"), "name": .string("outside")]))
        XCTAssertEqual(files.read(readEffect("far.md", in: "picked:p1"), context(mod)), .done)
        XCTAssertEqual(last?["value"], .string("far"))
        // The same folder again keeps its id.
        XCTAssertEqual(try files.keepPicked(outside, for: mod).get()["id"], .string("p1"))
        // Refused with words.
        for path in ["/", home!, home + "/Library", root!, "/System", "/usr/bin"] {
            guard case .failure(let refusal) = files.keepPicked(path, for: mod) else { return XCTFail(path) }
            XCTAssertTrue(refusal.reason.hasSuffix("."), refusal.reason)
        }
        XCTAssertEqual(ModFileRules.pickRefusal(home, home: home), "Your home folder is never handed to a mod. Pick the folder it needs.")
        // Not from a key: a picker opens only on a press, a menu item, a command or a pointer down.
        chosen = home
        answers = []
        XCTAssertEqual(manager.dispatch([ModEffect(kind: "folder.pick", args: ["prompt": .null, "onResult": .string("picked")])],
                                        context(mod, .key)).first, .refused("only a press, a menu item, a command or a pointer down may do it, not a key"))
        // Swapped for a link since: its real path is checked on each use.
        try FileManager.default.moveItem(atPath: outside, toPath: root + "/moved")
        try FileManager.default.createSymbolicLink(atPath: outside, withDestinationPath: project)
        XCTAssertEqual(files.read(readEffect("far.md", in: "picked:p1"), context(mod)), .refused("the picked folder moved or became a link: pick it again"))
    }

    // MARK: Dropped files

    /// A dropped file reads as `dropped:<id>`, then expires; one replaced since is refused; a folder, a link and a
    /// secret are never taken.
    func testADroppedFileReadsThenExpires() throws {
        let mod = try manifest(#"{}"#)
        try put("dropped words", outside + "/note.md")
        try put("SECRET", outside + "/.env")
        try FileManager.default.createSymbolicLink(atPath: outside + "/link.md", withDestinationPath: outside + "/note.md")
        var time = Date()
        files.now = { time }
        // No copy runs in this test: the drop is kept by hand, as `drop` keeps it once a copy is known.
        XCTAssertFalse(files.drop([URL(fileURLWithPath: outside + "/note.md")], copy: "notes", handler: "dropped", payload: nil, surface: nil, window: nil),
                       "nothing is sent for a copy that doesn't run")
        let kept = files.keepDropped([URL(fileURLWithPath: outside + "/note.md"), URL(fileURLWithPath: outside + "/.env"),
                                      URL(fileURLWithPath: outside + "/link.md"), URL(fileURLWithPath: outside)], mod: mod.id)
        XCTAssertEqual(kept.map(\.name), ["note.md"])
        let id = try XCTUnwrap(kept.first?.id)
        XCTAssertEqual(files.read(readEffect("note.md", in: "dropped:" + id), context(mod)), .done)
        XCTAssertEqual(last?["value"], .string("dropped words"))
        time = time.addingTimeInterval(ModFileRules.droppedFor + 1)
        XCTAssertNotEqual(files.read(readEffect("note.md", in: "dropped:" + id), context(mod)), .done)
        // Replaced since the drop: not the file the person dropped.
        time = Date()
        let again = try XCTUnwrap(files.keepDropped([URL(fileURLWithPath: outside + "/note.md")], mod: mod.id).first)
        try FileManager.default.removeItem(atPath: outside + "/note.md")
        try put("other", outside + "/note.md")
        XCTAssertEqual(files.read(readEffect("note.md", in: "dropped:" + again.id), context(mod)), .refused("the dropped file was replaced since"))
    }

    // MARK: Drag out

    /// `dragFile` hands out only a plain file inside the project or the mod's own folder, never a secret.
    /// `dragFile` hands out only a plain file the mod may read: in the project with `reads: files` over it and the
    /// person's yes, or in its own folder; never a secret, a hard link or a kind that runs when opened.
    func testDragFileNeedsTheReadAndRefusesAPathOutside() throws {
        try put("a", project + "/src/app.ts")
        try put("S", project + "/.env")
        try put("open me", project + "/src/run.command")
        try put("x", project + "/Tool.app/Contents/Info.plist")
        try FileManager.default.createSymbolicLink(atPath: project + "/src/out.ts", withDestinationPath: outside)
        try put("rc", outside + "/rc")
        XCTAssertEqual(link(outside + "/rc", project + "/src/hard.ts"), 0)
        let none = try manifest(#"{}"#)
        XCTAssertThrowsError(try files.root(.project, mod: none, project: "p1").get())
        let narrow = try manifest(#"{ "reads": ["files:docs/**"] }"#, id: "narrow")
        try grant(narrow)
        XCTAssertThrowsError(try ModFiles.dragURL("src/app.ts", in: projectRoot(narrow)).get(), "outside its read glob")
        let mod = try manifest(#"{ "reads": ["files"] }"#)
        XCTAssertThrowsError(try files.root(.project, mod: mod, project: "p1").get(), "no yes yet")
        try grant(mod)
        XCTAssertEqual(try ModFiles.dragURL("src/app.ts", in: projectRoot(mod)).get().path, project + "/src/app.ts")
        for path in ["../outside", "/etc/hosts", ".env", "src/out.ts", "src", "missing.ts", "src/run.command", "Tool.app/Contents/Info.plist", "src/hard.ts"] {
            XCTAssertThrowsError(try ModFiles.dragURL(path, in: projectRoot(mod)).get(), path)
        }
        XCTAssertEqual(files.write(writeEffect("n.md", "x", in: "data"), context(none)), .done)
        let data = try files.root(.data, mod: none, project: nil).get()
        XCTAssertNoThrow(try ModFiles.dragURL("n.md", in: data).get())
        XCTAssertThrowsError(try ModFiles.dragURL("../notes", in: data).get())
    }

    // MARK: Limits and the log

    /// What a mod's powers don't allow counts toward the pause, as any power's refusal does.
    func testRefusalsPauseTheMod() throws {
        broker.limits.refusals = 3
        let mod = try manifest()
        try grant(mod)
        for _ in 0..<3 { XCTAssertNotEqual(files.read(readEffect(".env"), context(mod)), .done) }
        XCTAssertTrue(broker.paused.contains(mod.id))
        try put("x", project + "/README.md")
        XCTAssertEqual(files.read(readEffect("README.md"), context(mod)), .refused("the mod is paused after refusals"))
    }

    /// The power log holds each project read and write with its path and size, never the contents.
    func testThePowerLogHoldsPathsNeverContents() throws {
        let mod = try manifest()
        try grant(mod)
        try put("TOPSECRETWORDS", project + "/docs/a.md")
        XCTAssertEqual(files.read(readEffect("docs/a.md"), context(mod)), .done)
        XCTAssertEqual(files.write(writeEffect("docs/b.md", "MOREPRIVATEWORDS"), context(mod)), .done)
        XCTAssertNotEqual(files.read(readEffect(".env"), context(mod)), .done)
        let uses = store.uses(mod: mod.id, limit: 10)
        XCTAssertEqual(uses.map(\.summary), ["read .env", "write docs/b.md", "read docs/a.md"])
        XCTAssertEqual(uses.map(\.bytes), [0, 16, 14])
        XCTAssertEqual(uses.map(\.power), ["reads.files", "writes.files", "reads.files"])
        for use in uses {
            XCTAssertFalse(use.summary.contains("SECRET") || use.summary.contains("PRIVATE") || (use.reason ?? "").contains("PRIVATE"))
        }
    }

    /// 8 MB a minute a mod, reads and writes together.
    func testEightMegabytesAMinute() throws {
        let mod = try manifest(#"{}"#)
        var time = Date()
        files.now = { time }
        let chunk = String(repeating: "a", count: 1_000_000)
        for n in 0..<8 { XCTAssertEqual(files.write(writeEffect("f\(n).txt", chunk, in: "data"), context(mod)), .done, "\(n)") }
        XCTAssertEqual(files.write(writeEffect("f9.txt", chunk, in: "data"), context(mod)), .refused(ModFileRules.overBudget.reason))
        XCTAssertNotEqual(files.read(readEffect("f0.txt", in: "data"), context(mod)), .done)
        time = time.addingTimeInterval(61)
        XCTAssertEqual(files.read(readEffect("f0.txt", in: "data"), context(mod)), .done)
        XCTAssertEqual(last?["truncated"], .bool(true), "an event carries at most 192 KB of it")
    }

    // MARK: Watches

    /// A watch reports a change within 500 ms, never `.git/` or a secret, and ends when its copy starts over or on
    /// `unwatch`; an id that comes again is a runtime that started over. At most 16 a mod.
    func testAWatchReportsChangesButNeverGit() async throws {
        let mod = try manifest()
        try grant(mod)
        func watch(_ id: String, _ path: String = ".") -> ModEffect {
            ModEffect(kind: "file.watch", args: ["id": .string(id), "path": .string(path), "in": .string("project"), "onChange": .string("changed")])
        }
        XCTAssertEqual(feed.watch(watch("w1"), context(mod)), .done)
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        try put("x", project + "/src/a.ts")
        try put("y", project + "/.git/index")
        try put("z", project + "/.env")
        try await until(timeout: .seconds(2)) { !self.answers.isEmpty }
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
        XCTAssertEqual(answers.first?.event, "changed")
        XCTAssertEqual(answers.first?.payload["paths"], .array([.string("src/a.ts")]))
        XCTAssertEqual(answers.first?.payload["id"], .string("w1"))
        // Only .git changes: nothing told.
        answers = []
        try put("y2", project + "/.git/HEAD")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(answers.isEmpty)
        // w1 again: the runtime started over, so the old watches of the copy end.
        XCTAssertEqual(feed.watch(watch("w2", "src"), context(mod)), .done)
        XCTAssertEqual(feed.watching(copy: "notes"), 2)
        XCTAssertEqual(feed.watch(watch("w1", "docs"), context(mod)), .done)
        XCTAssertEqual(feed.watching(copy: "notes"), 1)
        feed.restarted("notes")
        XCTAssertEqual(feed.watching(copy: "notes"), 0)
        for n in 1...16 { XCTAssertEqual(feed.watch(watch("w\(n)"), context(mod)), .done) }
        XCTAssertEqual(feed.watch(watch("w17"), context(mod)), .refused("a mod watches at most 16 folders; unwatch one first"))
        XCTAssertEqual(feed.unwatch(ModEffect(kind: "file.unwatch", args: ["id": .string("w3")]), context(mod)), .done)
        XCTAssertEqual(feed.watching(copy: "notes"), 15)
        // A folder the mod may not read is not watched.
        XCTAssertNotEqual(feed.watch(watch("w18", ".git"), context(mod)), .done)
    }

    private func until(timeout: Duration = .seconds(5), _ holds: @MainActor () -> Bool, seen: @MainActor () -> String = { "" },
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout); seen: \(seen())", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Through the runner

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    /// End to end in the sandboxed runner: the `file`, `list` and `watch` entries reach `view()` and follow the disk; a
    /// file dropped on a node reaches `onEvent` and reads back with `readFile`; a pressed `writeFile` lands.
    func testEntriesAndADropReachTheView() async throws {
        try needsRunner()
        let mods = folder.url.appendingPathComponent("mods/notes")
        try #"{ "id": "notes", "name": "Notes inbox", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["files"], "writes": ["files:docs/**"] } }"#
            .write(to: mods.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try """
        import { text } from "coral/primitives";
        import { readFile, writeFile } from "coral/host";
        export const data = { readme: { file: "README.md" }, docs: { list: "docs/*.md" }, src: { watch: "src/" } };
        export const state = { got: null };
        export function onEvent(name, payload, state) {
          if (name === "dropped") { readFile(payload.files[0].name, { in: "dropped:" + payload.files[0].id, onResult: "read" }); return state; }
          if (name === "read") return { got: payload.value };
          if (name === "save") { writeFile("docs/saved.md", "kept", { onResult: "saved" }); return state; }
          return state;
        }
        export function view({ readme, docs, src, state }) {
          // An edit's first try draws before its entries are known: each may be missing then.
          return text(JSON.stringify([readme, docs.map((d) => d.path), src.seq, state.got]));
        }
        """.write(to: mods.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        try put("# One", project + "/README.md")
        try put("a", project + "/docs/a.md")
        try grant(manifest(#"{ "reads": ["files"], "writes": ["files:docs/**"] }"#))
        manager.scan()
        await manager.settle()
        await manager.idle()
        manager.setData(.object([:]), for: "notes", project: "p1")
        manager.appeared("notes")
        func shown() -> String? { manager.parts["notes"]?.tree?["text"]?.string }
        let seen: @MainActor () -> String = { "\(shown() ?? "nothing") \(String(describing: self.manager.parts["notes"]?.problem)) \(PartFiles.logText(for: "notes", in: self.folder) ?? "")" }
        try await until({ shown() == ##"["# One",["docs/a.md"],0,null]"## }, seen: seen)
        try await Task.sleep(for: .milliseconds(200))
        try put("# Two", project + "/README.md")
        try put("x", project + "/src/a.ts")
        try await until({ shown() == ##"["# Two",["docs/a.md"],1,null]"## }, seen: seen)
        try put("dropped words", outside + "/note.md")
        XCTAssertTrue(manager.host(for: "notes", project: "p1").dropFiles([URL(fileURLWithPath: outside + "/note.md")], "dropped", nil))
        try await until({ shown() == ##"["# Two",["docs/a.md"],1,"dropped words"]"## }, seen: seen)
        manager.host(for: "notes", project: "p1").activate(.event("save", payload: .null), .press)
        try await until { FileManager.default.fileExists(atPath: self.project + "/docs/saved.md") }
        try await until({ shown()?.contains("docs/saved.md") == true }, seen: seen)
        // A copy that starts over reads its entries again, and they follow the disk from there.
        ModFileFeed.of(manager)?.restarted("notes")
        try await Task.sleep(for: .milliseconds(300))
        try put("# Three", project + "/README.md")
        try await until({ shown()?.hasPrefix(##"["# Three""##) == true }, seen: seen)
    }

    // MARK: The review of 2026-11-14

    /// Coral's Home project is the home folder: no mod reads or writes there, nor in what holds it, `~/Library` or a
    /// system folder; nor do the broker's commands run there.
    func testTheHomeFolderIsNeverAProject() async throws {
        let mod = try manifest()
        for folder in [home!, root!, home + "/Library", "/"] {
            let folders = ["p1": folder]
            manager.projectFolder = { folders[$0] }
            XCTAssertThrowsError(try files.root(.project, mod: mod, project: "p1").get(), folder)
        }
        XCTAssertNotNil(ModFileRules.rootRefusal(home, home: home))
        XCTAssertNotNil(ModFileRules.rootRefusal("/System/Library", home: home))
        XCTAssertNil(ModFileRules.rootRefusal(project, home: home))
        guard case .failure(let refusal) = await broker.prepare(CommandRequest(run: "gh"), manifest: mod, project: home) else { return XCTFail() }
        XCTAssertEqual(refusal.reason, "Your home folder is never handed to a mod: open the project's own folder.")
    }

    /// V1.6 security audit: a project that is itself a hidden folder of home, or has a secret's name on its path, is no
    /// root for a mod. Every later check looks only below the root, so `~/.claude` as a project let a mod write
    /// `settings.json`. Agents' worktrees under `.claude/worktrees` are refused too (the user, 2026-11-18).
    func testAHiddenOrSecretFolderIsNeverAProject() async throws {
        let mod = try manifest()
        for hidden in [".claude", ".ssh", ".config/gh", ".claude/worktrees/feature"] {
            let folder = home + "/" + hidden
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try "{}".write(toFile: folder + "/settings.json", atomically: true, encoding: .utf8)
            let folders = ["p1": folder]
            manager.projectFolder = { folders[$0] }
            XCTAssertThrowsError(try files.root(.project, mod: mod, project: "p1").get(), hidden)
            XCTAssertNotNil(ModFileRules.rootRefusal(RealPath.of(folder)!, home: RealPath.of(home)!), hidden)
        }
        // A secret's name anywhere on the path, outside home too.
        XCTAssertNotNil(ModFileRules.rootRefusal("/opt/work/.aws/tools", home: home))
        // And the commands: no run in such a project either.
        let claude = home + "/.claude"
        guard case .failure = await broker.prepare(CommandRequest(run: "gh"), manifest: mod, project: claude) else { return XCTFail() }
        XCTAssertNil(ModFileRules.rootRefusal(project, home: home), "a project in a plain folder still is one")
        // Exact names only: a project merely named like a secret is a project.
        for plain in ["/code/secret-santa", "/code/id_verifier", "/work/credentials-service"] {
            XCTAssertNil(ModFileRules.rootRefusal(home + plain, home: home), plain)
        }
    }

    /// The deny lists of the review: more secrets never read, more files that run code or steer an agent never written,
    /// and a plain `files` grant never reaches a hidden part, which a glob reaches only by naming it.
    func testTheWiderDenyLists() throws {
        for name in ["prod.env", ".dev.vars", ".yarnrc.yml", ".pypirc", ".git-credentials", ".pgpass", ".htpasswd", ".kube", ".docker", ".gnupg",
                     ".claude.json", ".codex", ".gemini", ".continue", "terraform.tfstate.backup", "prod.tfvars", "credentials.json",
                     "my-secret.txt", "serviceAccount-prod.json", "key.ppk", "key.asc", "cert.p12", "cert.pfx", "store.jks", ".secrets", ".boto",
                     ".s3cfg", ".sentryclirc"] {
            XCTAssertTrue(ModFileRules.readDenied(name), name)
        }
        XCTAssertNotNil(ModFileRules.refusal([".vscode", "mcp.json"], writing: false))
        XCTAssertNotNil(ModFileRules.refusal([".cursor", "MCP.json"], writing: false))
        for name in ["opencode.json", "opencode.jsonc", "crush.json", "AGENTS.override.md", "AGENT.md", "CRUSH.md", "QWEN.md", "WARP.md", "GEMINI.md",
                     "lefthook-local.yml", "lefthook.toml", "Jenkinsfile", "azure-pipelines.yml", "bitbucket-pipelines.yml", "appveyor.yml",
                     "buildspec.yml", "cloudbuild.yaml", "netlify.toml", "vercel.json", "mise.local.toml", "devbox.json", "team.code-workspace",
                     ".envrc", "run.command", "a.terminal", "x.tool", "site.webloc", "f.fileloc", "l.inetloc", "s.scpt", "w.workflow", "Tool.app",
                     "setup.pkg"] {
            XCTAssertTrue(ModFileRules.writeDenied(name), name)
        }
        XCTAssertFalse(ModFileRules.writeDenied("package.json"))
        XCTAssertFalse(ModFileRules.covers(["files"], [".storybook", "main.js"]))
        XCTAssertTrue(ModFileRules.covers(["files:.storybook/**"], [".storybook", "main.js"]))
        XCTAssertFalse(ModFileRules.covers(["files:.storybook/**"], [".storybook", ".cache", "x"]))
        let mod = try manifest()
        try grant(mod)
        try put("x", project + "/.storybook/main.js")
        XCTAssertNotNil(try refusal(".storybook/main.js", mod))
    }

    /// A read refuses a file with other names (it could be anything on the disk); a written file carries the
    /// quarantine mark; a reinstalled id of another author starts with nothing; the pause holds for the data folder too.
    func testHardeningFromTheReview() throws {
        let mod = try manifest()
        try grant(mod)
        try put("SECRET", outside + "/key")
        XCTAssertEqual(link(outside + "/key", project + "/docs/notes.md"), 0)
        XCTAssertEqual(try refusal("docs/notes.md", mod), "the file has other names (a hard link), so it is never read")
        XCTAssertEqual(files.write(writeEffect("docs/q.md", "x"), context(mod)), .done)
        XCTAssertGreaterThan(getxattr(project + "/docs/q.md", "com.apple.quarantine", nil, 0, 0, 0), 0)

        func authored(_ name: String) throws -> PartManifest {
            try PartManifest.read(Data(#"{ "id": "notes", "name": "Notes", "kind": "mod", "version": "1.0.0", "api": 1, "author": { "name": "\#(name)" } }"#.utf8))
        }
        let ana = try authored("ana"), bo = try authored("bo")
        XCTAssertNotEqual(ModFiles.storageKey(ana), ModFiles.storageKey(bo))
        XCTAssertTrue(ModFiles.isStorageKey(ModFiles.storageKey(ana)))
        XCTAssertEqual(files.write(writeEffect("mine.md", "ana's", in: "data"), context(ana)), .done)
        XCTAssertNotEqual(files.read(readEffect("mine.md", in: "data"), context(bo)), .done)
        XCTAssertEqual(try files.keepPicked(outside, for: ana).get()["id"], .string("p1"))
        XCTAssertNoThrow(try files.root(.picked("p1"), mod: ana, project: nil).get())
        XCTAssertThrowsError(try files.root(.picked("p1"), mod: bo, project: nil).get(), "another author's mod picked nothing")
        XCTAssertEqual(files.picked.picked(mod: "notes").map(\.id), [ModFiles.authorMark(ana) + "/p1"])
        files.forget("notes")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root + "/App/ModData"), [])
        XCTAssertTrue(files.picked.picked(mod: "notes").isEmpty)

        broker.limits.refusals = 1
        XCTAssertNotEqual(files.read(readEffect(".env"), context(mod)), .done)
        XCTAssertTrue(broker.paused.contains(mod.id))
        XCTAssertEqual(files.write(writeEffect("a.md", "x", in: "data"), context(mod)), .refused("the mod is paused after refusals"))
    }

    /// A data entry's refusals are its schedule's, never the mod trying something: they never pause it.
    func testScheduledReadsNeverPause() throws {
        broker.limits.refusals = 2
        let mod = try manifest()
        try grant(mod)
        for _ in 0..<4 { _ = files.readText(".env", in: try projectRoot(mod), mod: mod.id, scheduled: true) }
        XCTAssertFalse(broker.paused.contains(mod.id))
    }

    /// Picking: home's hidden folders and the system's temporary folders are refused.
    func testPickingRefusesHiddenHomeFoldersAndTemporaryOnes() throws {
        try FileManager.default.createDirectory(atPath: home + "/.config/app", withIntermediateDirectories: true)
        XCTAssertNotNil(ModFileRules.pickRefusal(home + "/.config", home: home, refused: []))
        XCTAssertNotNil(ModFileRules.pickRefusal(home + "/.config/app", home: home, refused: []))
        XCTAssertNil(ModFileRules.pickRefusal(home + "/code", home: home, refused: []))
        XCTAssertNotNil(ModFileRules.pickRefusal("/private/var/folders/xy/T", home: home))
        files.pickRefused = ["/private/var/folders"]
        XCTAssertThrowsError(try files.keepPicked(outside, for: try manifest(#"{}"#)).get())
    }

    /// A mod's name in Coral's words is plain, short and never an app's or Coral's.
    func testTheDropPillNeverNamesAnApp() {
        XCTAssertEqual(ModFiles.displayName("Notes inbox"), "Notes inbox")
        for taken in ["Finder", "FINDER", "Coral", "Coral Terminal", "coral  helper", "System Settings", "\u{FF26}inder", ""] {
            XCTAssertEqual(ModFiles.displayName(taken), "a mod", taken)
        }
        XCTAssertLessThanOrEqual(ModFiles.displayName(String(repeating: "x", count: 200)).count, 61)
        XCTAssertFalse(ModFiles.displayName("a\nb").contains("\n"))
    }

    /// Reads parse as run entries do (`\r\n` lines), fit an event as JSON, and a read the minute can't hold is tried
    /// again later rather than called too large.
    func testParsingAndTheBudget() throws {
        XCTAssertEqual(try ModFiles.parsed(Data("a\r\nb\r\n".utf8), .lines, cap: 1_000).get().value, .array([.string("a"), .string("b")]))
        let quotes = Data(String(repeating: "\"", count: 100_000).utf8)
        let cut = try ModFiles.parsed(quotes, .text, cap: 50_000).get()
        XCTAssertTrue(cut.truncated)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(cut.value).count, 50_000)
        XCTAssertThrowsError(try ModFiles.parsed(Data(#"{"a":"\#(String(repeating: "x", count: 60_000))"}"#.utf8), .json, cap: 50_000).get())

        let mod = try manifest()
        try grant(mod)
        var time = Date()
        files.now = { time }
        let chunk = String(repeating: "a", count: 1_000_000)
        for n in 0..<8 { XCTAssertEqual(files.write(writeEffect("docs/f\(n).txt", chunk), context(mod)), .done) }
        // About 380 KB is left of the minute: a file of 1 MB waits for the next one.
        try put(chunk + chunk.prefix(48_000), project + "/docs/big.txt")
        guard case .failure(let refusal) = files.readText("docs/big.txt", in: try projectRoot(mod), mod: mod.id) else { return XCTFail() }
        XCTAssertTrue(refusal.retryable)
        time = time.addingTimeInterval(61)
        XCTAssertNoThrow(try files.readText("docs/big.txt", in: try projectRoot(mod), mod: mod.id).get())
    }

    // MARK: Paths

    /// What a path may be: relative, plain, inside.
    func testPathParts() {
        XCTAssertEqual(try ModFileRules.parts("docs/a.md").get(), ["docs", "a.md"])
        XCTAssertEqual(try ModFileRules.parts("src/", folder: true).get(), ["src"])
        XCTAssertEqual(try ModFileRules.parts(".", folder: true).get(), [])
        for bad in ["", "/etc/passwd", "~/x", "a/../b", "./a", "a//b", "a\u{0}b", String(repeating: "a", count: 1025)] {
            XCTAssertNil(try? ModFileRules.parts(bad).get(), bad)
        }
        XCTAssertNil(ModFilePlace("elsewhere"))
        XCTAssertNil(ModFilePlace("picked:../x"))
        XCTAssertEqual(ModFilePlace("dropped:d1"), .dropped("d1"))
    }
}
