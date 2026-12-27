import CoralKit
import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// P2.4 (docs/36 §6, §7.3, §12.4): the broker runs a mod's declared commands with no shell, the
/// program pinned when the person says yes, refuses whatever doesn't match, and logs everything. Every test has
/// its own temp folder with a project, a home and a folder of programs; nothing reads the person's own.
@MainActor
final class PartBrokerTests: XCTestCase {
    private var root: String!
    private var project: String!
    private var bin: String!
    private var home: String!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("PartBroker-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        root = RealPath.of(base)!
        project = root + "/project"
        bin = root + "/bin"
        home = root + "/home"
        for folder in [project!, bin!, home!, project + "/bin"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        let path = [project + "/bin", "relative/bin", bin!, "/usr/bin", "/bin"]
        broker.searchPath = { path }
        let projects = [project!]
        broker.projectFolders = { projects }
        broker.home = home
        // Each argument on its own line, as the program got it.
        try program("show", #"for a in "$@"; do printf '%s\n' "$a"; done"#)
        // Only git and gh take a text slot: a `gh` that shows its arguments stands in for both kinds of test.
        try program("gh", #"for a in "$@"; do printf '%s\n' "$a"; done"#)
    }

    override func tearDown() async throws {
        for job in broker.jobs { broker.stop(job.id) }
        try? FileManager.default.removeItem(atPath: root)
    }

    // MARK: Helpers

    /// A program in the folder of programs (or anywhere), as a shell script.
    @discardableResult
    private func program(_ name: String, _ body: String, in folder: String? = nil) throws -> String {
        let path = (folder ?? bin) + "/" + name
        try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
        return path
    }

    private func manifest(_ runs: String, id: String = "board", extra: String = "") throws -> PartManifest {
        let json = #"{ "id": "\#(id)", "name": "PR board", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [\#(runs)]\#(extra) } }"#
        return try PartManifest.read(Data(json.utf8))
    }

    /// The person's yes, as the card would give it: programs pinned through PATH.
    @discardableResult
    private func grant(_ manifest: PartManifest) async throws -> ModGrant {
        let programs = try await broker.pinPrograms(for: manifest).get()
        return try broker.grant(manifest, project: project, programs: programs).get()
    }

    private func output(_ result: Result<CommandReply, BrokerRefusal>, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .success(.output(let stdout, _, let code, _)) = result else {
            XCTFail("expected output, got \(result)", file: file, line: line)
            return nil
        }
        XCTAssertEqual(code, 0, file: file, line: line)
        return String(decoding: stdout, as: UTF8.self)
    }

    private func refusal<T>(_ result: Result<T, BrokerRefusal>) -> String? {
        if case .failure(let refusal) = result { return refusal.reason }
        return nil
    }

    private func git(_ arguments: [String], in folder: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Injection

    /// `;`, `$( )`, globs, path escapes, values starting with `-` and a link pointing outside are all refused, and
    /// none of them reaches a program. In a text slot after `--` the same characters are only characters.
    func testInjectionAttemptsAreRefused() async throws {
        let mod = try manifest("""
        { "argv": ["show", "branch", "{name:branch}"] },
        { "argv": ["show", "path", "{file:path-in-project}"] },
        { "argv": ["show", "count", "{n:int 1..100}"] },
        { "argv": ["show", "state", "{state:enum open|closed}"] },
        { "argv": ["gh", "say", "--", "{words:text 1..200}"] }
        """)
        try await grant(mod)
        try "x".write(toFile: project + "/README.md", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: project + "/escape", withDestinationPath: root + "/home")
        try FileManager.default.createSymbolicLink(atPath: project + "/etc-link", withDestinationPath: "/etc/passwd")
        let attempts: [(String, [String: String])] = [
            ("show branch", ["name": "main;rm -rf ~"]),
            ("show branch", ["name": "$(whoami)"]),
            ("show branch", ["name": "`id`"]),
            ("show branch", ["name": "--upload-pack=touch /tmp/x"]),
            ("show branch", ["name": "-f"]),
            ("show branch", ["name": "+main"]),
            ("show path", ["file": "*.md"]),
            ("show path", ["file": "src/[ab].swift"]),
            ("show path", ["file": "../home"]),
            ("show path", ["file": "../../../../etc/passwd"]),
            ("show path", ["file": "/etc/passwd"]),
            ("show path", ["file": "escape"]),
            ("show path", ["file": "escape/new-file"]),
            ("show path", ["file": "etc-link"]),
            ("show path", ["file": "-rf"]),
            ("show path", ["file": ":(glob)*"]),
            ("show count", ["n": "1;ls"]),
            ("show count", ["n": "-1"]),
            ("show count", ["n": "010"]),
            ("show state", ["state": "open|closed"]),
            ("show state", ["state": "--output=/tmp/x"]),
            ("gh say", ["words": "a\u{0}b"]),
            ("show branch", ["name": "main", "extra": "x"]),
            ("show", [:]),
            ("rm -rf", [:]),
            ("sh -c", [:]),
        ]
        for (run, values) in attempts {
            let result = await broker.run(CommandRequest(run: run, values: values), for: mod, project: project)
            XCTAssertNotNil(refusal(result), "\(run) \(values) ran: \(result)")
            broker.resume(mod.id)  // the pause after three is tested on its own
        }
        // No shell: the same characters in a text slot are one argument, exactly as given.
        let words = "$(whoami); ls * | cat `id` && echo hi > /tmp/x"
        let said = await broker.run(CommandRequest(run: "gh say", values: ["words": words]), for: mod, project: project)
        XCTAssertEqual(output(said), "say\n--\n\(words)\n")
        // A path inside goes to the program with its links followed.
        try FileManager.default.createDirectory(atPath: project + "/docs", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: project + "/docs/readme", withDestinationPath: "../README.md")
        let inside = await broker.run(CommandRequest(run: "show path", values: ["file": "docs/readme"]), for: mod, project: project)
        XCTAssertEqual(output(inside), "path\nREADME.md\n")
        XCTAssertEqual(BrokerTestsPaths.resolve("new.txt", in: project), "new.txt", "a file that isn't there yet, in a real folder")
        let used = store.uses(mod: mod.id, limit: 100)
        // The same refusal again is written once with its count ("(2 more like it)").
        let refused = used.filter { $0.outcome == .refused }
        let repeats = refused.compactMap { $0.reason?.firstMatch(of: /\((\d+) more like it\)/).flatMap { Int($0.1) } }.reduce(0, +)
        XCTAssertEqual(refused.filter { $0.reason?.contains("more like it") != true }.count + repeats, attempts.count)
        XCTAssertEqual(used.filter { $0.outcome == .ran }.count, 2)
    }

    /// A mod's text slot can only sit where it can't be read as an option (§7.3): a manifest with one in a flag's
    /// place is refused before it can be granted at all.
    func testATextSlotInAFlagsPlaceIsRefused() throws {
        for argv in [#"["git", "commit", "{message:text 1..200}"]"#, #"["git", "log", "--format", "-m", "{m:text 1..9}"]"#,
                     #"["gh", "pr", "create", "-F", "{body:text 1..200}"]"#, #"["sh", "-c", "--", "{x:text 1..9}"]"#,
                     #"["show", "--limit={n:int 1..9}"]"#, #"["{p:enum gh|git}", "x"]"#, #"["/opt/homebrew/bin/gh", "pr"]"#] {
            XCTAssertThrowsError(try manifest(#"{ "argv": \#(argv) }"#), argv)
        }
    }

    // MARK: The program is pinned

    /// The program's full path is fixed when the person says yes; a same-named program inside the project folder,
    /// first on PATH, never runs, and never shows up on the PATH a command gets.
    func testTheProgramIsPinnedAndTheProjectsOwnNeverRuns() async throws {
        let marker = root + "/project-gh-ran"
        try program("gh", "touch '\(marker)'; echo project", in: project + "/bin")
        try program("gh", #"echo "[{\"number\":7,\"title\":\"Fix the tabs\"}]""#)
        try program("tellpath", #"printf '%s' "$PATH""#)
        let mod = try manifest(#"{ "argv": ["gh", "pr", "list", "--json", "number,title", "--limit", "{limit:int 1..100}"] }, { "argv": ["tellpath"] }"#)
        let grant = try await grant(mod)
        XCTAssertEqual(grant.programs["gh"], bin + "/gh", "the copy in the project was skipped, and so was the relative folder")

        let listed = await broker.run(CommandRequest(run: "gh pr list", values: ["limit": "20"]), for: mod, project: project)
        XCTAssertEqual(output(listed), "[{\"number\":7,\"title\":\"Fix the tabs\"}]\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        let path = output(await broker.run(CommandRequest(run: "tellpath"), for: mod, project: project)) ?? ""
        XCTAssertFalse(path.contains(project), path)
        XCTAssertTrue(path.hasPrefix(bin), path)

        // The pinned file swapped for a link into the project: refused, and it asks again.
        try FileManager.default.removeItem(atPath: bin + "/gh")
        try FileManager.default.createSymbolicLink(atPath: bin + "/gh", withDestinationPath: project + "/bin/gh")
        let swapped = await broker.run(CommandRequest(run: "gh pr list", values: ["limit": "20"]), for: mod, project: project)
        XCTAssertNotNil(refusal(swapped))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        // Writable by its group: refused too.
        try program("gh", "echo ok")
        chmod(bin + "/gh", 0o775)
        let r91 = await broker.run(CommandRequest(run: "gh pr list", values: ["limit": "20"]), for: mod, project: project)
        XCTAssertNotNil(refusal(r91))
        // Gone: the same.
        try FileManager.default.removeItem(atPath: bin + "/gh")
        let r1 = await broker.run(CommandRequest(run: "gh pr list", values: ["limit": "5"]), for: mod, project: project)
        XCTAssertNotNil(refusal(r1))
        // A program no folder outside a project has can't be pinned.
        let only = try manifest(#"{ "argv": ["onlyhere"] }"#, id: "other")
        try program("onlyhere", "echo x", in: project + "/bin")
        if case .success = await broker.pinPrograms(for: only) { XCTFail("pinned a program inside the project") }
        if case .success = broker.grant(only, project: project, programs: ["onlyhere": project + "/bin/onlyhere"]) {
            XCTFail("granted a program inside the project")
        }
    }

    /// A granted `gh pr list` runs, with the real `gh` this Mac has (pinned at grant time), in a temp repo. When the
    /// Mac has no `gh`, or it isn't signed in, the fake `gh` above stands for it and this is skipped.
    func testAGrantedGhPrListRunsWithTheRealGh() async throws {
        let real = ["/opt/homebrew/bin", "/usr/local/bin"].first { FileManager.default.isExecutableFile(atPath: $0 + "/gh") }
        try XCTSkipIf(real == nil, "no gh on this Mac; the fake gh in testTheProgramIsPinnedAndTheProjectsOwnNeverRuns stands for it")
        let path = [real!, "/usr/bin", "/bin"]
        broker.searchPath = { path }
        let mod = try manifest(#"{ "argv": ["gh", "--version"] }"#)
        let granted = try await grant(mod)
        XCTAssertEqual(granted.programs["gh"], real! + "/gh")
        // `gh --version` needs no sign-in and no network; `pr list` needs both, so it is run only to see it is let
        // through and spawned (it may fail for want of a remote: logged as failed, not refused).
        let version = output(await broker.run(CommandRequest(run: "gh --version"), for: mod, project: project)) ?? ""
        XCTAssertTrue(version.hasPrefix("gh version"), version)
        let list = try manifest(#"{ "argv": ["gh", "pr", "list", "--limit", "{limit:int 1..100}"] }"#, id: "list")
        try await grant(list)
        _ = try git(["init", "-q"], in: project)
        let result = await broker.run(CommandRequest(run: "gh pr list", values: ["limit": "5"]), for: list, project: project)
        if case .failure(let refusal) = result { XCTAssertFalse(refusal.reason.contains("powers"), refusal.reason) }
        XCTAssertTrue(store.uses(mod: "list", limit: 5).contains { $0.outcome == .ran || $0.outcome == .failed })
    }

    // MARK: Grants

    /// No yes, a yes for another project, or powers changed since the yes: refused, and nothing runs.
    func testWithoutAMatchingYesNothingRuns() async throws {
        let mod = try manifest(#"{ "argv": ["show", "hi"] }"#)
        let r2 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: project)
        XCTAssertNotNil(refusal(r2))
        try await grant(mod)
        let r3 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: project)
        XCTAssertEqual(output(r3), "hi\n")
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let r4 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: other)
        XCTAssertNotNil(refusal(r4), "a yes is per project")
        // A new version with the same powers keeps it; other powers ask again.
        var newer = mod
        newer.version = PartVersion(1, 1, 0)
        let r5 = await broker.run(CommandRequest(run: "show hi"), for: newer, project: project)
        XCTAssertEqual(output(r5), "hi\n")
        let more = try manifest(#"{ "argv": ["show", "hi"] }, { "argv": ["show", "more"] }"#)
        let r6 = await broker.run(CommandRequest(run: "show hi"), for: more, project: project)
        XCTAssertNotNil(refusal(r6))
        broker.revoke(mod.id)
        let r7 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: project)
        XCTAssertNotNil(refusal(r7))
    }

    /// Three refusals in a minute pause the mod (§12.4): from then on it asks nothing until resumed.
    func testThreeRefusalsInAMinutePauseTheMod() async throws {
        let mod = try manifest(#"{ "argv": ["show", "{n:int 1..9}"] }"#)
        try await grant(mod)
        var paused: [String] = []
        broker.onPause = { paused.append($0) }
        for _ in 0..<3 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "x"]), for: mod, project: project) }
        XCTAssertEqual(paused, ["board"])
        XCTAssertTrue(broker.paused.contains("board"))
        let r8 = await broker.run(CommandRequest(run: "show", values: ["n": "1"]), for: mod, project: project)
        XCTAssertNotNil(refusal(r8))
        broker.resume("board")
        let r9 = await broker.run(CommandRequest(run: "show", values: ["n": "1"]), for: mod, project: project)
        XCTAssertEqual(output(r9), "1\n")
    }

    // MARK: Scheduled runs (P2.8)

    /// A view's `data` run is the same power as a pressed one: no yes, nothing runs; a job or a tab is not data;
    /// its refusals are logged and never pause the mod; its lines in the log are coalesced; stderr comes back.
    func testAScheduledRunIsTheSamePowerAndOnlyARunThatEnds() async throws {
        try program("noisy", #"echo out; echo "went wrong" >&2; exit 3"#)
        let mod = try manifest(#"{ "argv": ["show", "{n:int 1..9}"], "every": "60s" }, { "argv": ["serve"], "mode": "job" }, { "argv": ["noisy"] }"#)
        try program("serve", "while :; do sleep 0.1; done")
        let before = await broker.run(CommandRequest(run: "show", values: ["n": "1"]), for: mod, project: project, scheduled: true)
        XCTAssertEqual(refusal(before), "the mod has no yes for this project yet")
        try await grant(mod)

        let job = await broker.run(CommandRequest(run: "serve"), for: mod, project: project, scheduled: true)
        XCTAssertEqual(refusal(job), "data runs only a command with every in mod.json")
        XCTAssertTrue(broker.jobs.isEmpty)
        // A command only a press runs (no every) never runs with no press (the review's `gh pr merge`).
        let unpressed = await broker.run(CommandRequest(run: "noisy"), for: mod, project: project, scheduled: true)
        XCTAssertEqual(refusal(unpressed), "data runs only a command with every in mod.json")
        XCTAssertEqual(store.uses(mod: "board", limit: 50).filter { $0.summary == "noisy" }.map(\.outcome), [.refused])

        // Refused again and again on a clock: logged (once, with its count), never a pause.
        for _ in 0..<5 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "x"]), for: mod, project: project, scheduled: true) }
        XCTAssertFalse(broker.paused.contains("board"))

        // Five good runs on its schedule: one line, and the count goes with the next line that differs.
        for _ in 0..<5 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "2"]), for: mod, project: project, scheduled: true) }
        XCTAssertEqual(store.uses(mod: "board", limit: 50).filter { $0.summary == "show 2" }.count, 1)
        broker.scheduledQuiet = 0
        _ = await broker.run(CommandRequest(run: "show", values: ["n": "2"]), for: mod, project: project, scheduled: true)
        let lines = store.uses(mod: "board", limit: 50).filter { $0.summary == "show 2" }
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.contains { $0.reason == "on its schedule in project, 4 more like it" })
        // Held back counts are written when the views stop, when Coral quits, and when the mod goes: none is lost.
        broker.scheduledQuiet = 3600
        for _ in 0..<3 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "3"]), for: mod, project: project, scheduled: true) }
        broker.flushScheduled()
        XCTAssertTrue(store.uses(mod: "board", limit: 50).contains { $0.summary == "show 3" && $0.reason == "on its schedule in project, 2 more like it" })
        for _ in 0..<3 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "4"]), for: mod, project: project, scheduled: true) }
        // Kept per project: the same command in another project is its own line.
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let projects = [project!, other]
        broker.projectFolders = { projects }
        _ = broker.extend(mod, to: other, programs: try await broker.pinPrograms(for: mod).get())
        _ = await broker.run(CommandRequest(run: "show", values: ["n": "4"]), for: mod, project: other, scheduled: true)
        XCTAssertEqual(store.uses(mod: "board", limit: 80).filter { $0.summary == "show 4" && $0.reason == nil }.count, 2)
        let grants = broker.grantsVersion
        broker.forget("board")
        XCTAssertTrue(store.uses(mod: "board", limit: 80).contains { $0.summary == "show 4" && $0.reason == "on its schedule in project, 2 more like it" })
        XCTAssertGreaterThan(broker.grantsVersion, grants, "forgetting a mod's yes is seen at once")
        try await grant(mod)

        // What it wrote to stderr comes back with its output and code (never into the log).
        guard case .success(.output(let out, let err, let code, _)) = await broker.run(CommandRequest(run: "noisy"), for: mod, project: project) else {
            return XCTFail("noisy did not run")
        }
        XCTAssertEqual([String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self)], ["out\n", "went wrong\n"])
        XCTAssertEqual(code, 3)
        XCTAssertFalse(store.uses(mod: "board", limit: 50).contains { ($0.reason ?? "").contains("went wrong") })

        // Which refusals a view's data may try again later: limits and failed runs, not what the mod asked for.
        broker.limits.spawn.seconds = 0.3
        try program("slow", "sleep 2")
        let slowMod = try manifest(#"{ "argv": ["slow"], "every": "60s" }"#, id: "slowpoke")
        try await grant(slowMod)
        let timedOut = await broker.run(CommandRequest(run: "slow"), for: slowMod, project: project, scheduled: true)
        XCTAssertEqual(timedOut.failureRetryable, true)
        let undeclared = await broker.run(CommandRequest(run: "nothing"), for: slowMod, project: project, scheduled: true)
        XCTAssertEqual(undeclared.failureRetryable, false)
        broker.limits.spawn.seconds = 30

        // The same refusal pressed three times does pause it.
        for _ in 0..<3 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "x"]), for: mod, project: project) }
        XCTAssertTrue(broker.paused.contains("board"))
    }

    /// `keep: "tail"`: a log past the cap keeps its end and the command runs to its end; without it, it stops at the
    /// cap with nothing handed back. Either way it is held to the cap.
    func testALongLogCanKeepItsEnd() async throws {
        try program("longlog", #"i=0; while [ $i -lt 4000 ]; do echo "line $i"; i=$((i+1)); done; echo "the end""#)
        let mod = try manifest(#"{ "argv": ["longlog"] }"#)
        try await grant(mod)
        broker.limits.spawn.outputBytes = 4_000
        var tail = CommandRequest(run: "longlog")
        tail.keepTail = true
        guard case .success(.output(let out, _, let code, let cut)) = await broker.run(tail, for: mod, project: project) else {
            return XCTFail("longlog did not run")
        }
        XCTAssertEqual(code, 0)
        XCTAssertTrue(cut)
        XCTAssertLessThanOrEqual(out.count, 4_000)
        XCTAssertTrue(String(decoding: out, as: UTF8.self).hasSuffix("line 3999\nthe end\n"))
        let head = await broker.run(CommandRequest(run: "longlog"), for: mod, project: project)
        XCTAssertEqual(refusal(head), "its output passed 3 KB and it was stopped")
        // From a view's args too.
        XCTAssertEqual(CommandRequest(["run": .string("longlog"), "keep": .string("tail")])?.keepTail, true)
        XCTAssertEqual(CommandRequest(["run": .string("x"), "values": .object(["id": .number(123_456_789_012)])])?.values["id"], "123456789012")
        XCTAssertEqual(CommandRequest(["run": .string("x"), "values": .object(["id": .number(1e17)])])?.wrongTypes, ["id"])
    }

    // MARK: Every run is logged

    func testEveryRunIsInThePowerLog() async throws {
        let mod = try manifest(#"{ "argv": ["show", "{n:int 1..9}"] }, { "argv": ["git", "commit", "-m", "{message:text 1..200}"] }"#)
        try await grant(mod)
        for n in 1...4 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "\(n)"]), for: mod, project: project) }
        _ = await broker.run(CommandRequest(run: "show", values: ["n": "0"]), for: mod, project: project)
        _ = await broker.run(CommandRequest(run: "git commit", values: ["message": "secret words"]), for: mod, project: project)
        let used = store.uses(mod: "board", limit: 50)
        XCTAssertEqual(used.count, 6)
        XCTAssertEqual(used.filter { $0.outcome == .ran }.map(\.summary), ["show 4", "show 3", "show 2", "show 1"])
        XCTAssertEqual(used.first(where: { $0.outcome == .refused })?.summary, "show")
        // A text slot's words never go in the log: only their length.
        XCTAssertTrue(used.contains { $0.summary == "git commit -m <text 12>" })
        XCTAssertFalse(used.contains { $0.summary.contains("secret") })
        XCTAssertTrue(used.filter { $0.outcome == .ran }.allSatisfy { $0.bytes == 2 && $0.exitCode == 0 })

        // The app's store: terminal.sqlite's power_use table.
        let database = try TerminalDatabase.inMemory()
        let persisted = PartBroker(store: database)
        let path = [bin!, "/usr/bin"]
        persisted.searchPath = { path }
        let programs = try await persisted.pinPrograms(for: mod).get()
        try persisted.grant(mod, project: project, programs: programs).get()
        XCTAssertNotNil(database.grant(mod: "board", project: project))
        _ = await persisted.run(CommandRequest(run: "show", values: ["n": "5"]), for: mod, project: project)
        XCTAssertEqual(database.uses(mod: "board", limit: 5).map(\.summary), ["show 5"])
    }

    // MARK: Consent and risk (the user, 2026-11-14)

    /// The card shows the first time a mod gets a power; the same powers in another project need no card; a new
    /// power (an update, an edit, another program) is listed alone.
    func testConsentIsPerPowerAndAnotherProjectNeedsNoCard() async throws {
        let mod = try manifest(#"{ "argv": ["show", "hi"] }"#)
        let programs = try await broker.pinPrograms(for: mod).get()
        XCTAssertEqual(broker.newPowers(mod, programs: programs).count, 1, "nothing consented yet: the card")
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        if case .success = broker.extend(mod, to: other, programs: programs) { XCTFail("no card was ever shown") }
        try broker.grant(mod, project: project, programs: programs).get()
        XCTAssertTrue(broker.newPowers(mod, programs: programs).isEmpty)
        XCTAssertNoThrow(try broker.extend(mod, to: other, programs: programs).get())
        let r1 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: other)
        XCTAssertEqual(output(r1), "hi\n")

        let more = try manifest(#"{ "argv": ["show", "hi"] }, { "argv": ["show", "{n:int 1..9}"] }"#, extra: #", "notify": true"#)
        let fresh = broker.newPowers(more, programs: programs)
        XCTAssertEqual(fresh.count, 2, "only the new command and notify: \(fresh)")
        XCTAssertTrue(fresh.contains("notify"))
        if case .success = broker.extend(more, to: other, programs: programs) { XCTFail("a new power went without the card") }
        // Another program for the same name is a new power too.
        XCTAssertEqual(broker.newPowers(mod, programs: ["show": "/bin/echo"]).count, 1)
        // Taken back everywhere: the card again.
        broker.revoke(mod.id)
        XCTAssertEqual(broker.newPowers(mod, programs: programs).count, 1)
        // The same in terminal.sqlite.
        let database = try TerminalDatabase.inMemory()
        database.addConsent(mod: "board", keys: ["a", "b"])
        database.addConsent(mod: "board", keys: ["b", "c"])
        XCTAssertEqual(database.consented(mod: "board"), ["a", "b", "c"])
        database.revoke(mod: "board", project: nil)
        XCTAssertEqual(database.consented(mod: "board"), [])
    }

    func testEachCommandHasARiskClassAmberByDefault() throws {
        func risk(_ runs: String) throws -> CommandRisk { PartBroker.risk(of: try manifest(runs).powers.runs[0]) }
        for quiet in [#"["git", "status", "--short"]"#, #"["git", "log", "--oneline", "-n", "{n:int 1..50}"]"#,
                      #"["git", "diff", "--stat"]"#, #"["git", "show", "-p", "HEAD"]"#, #"["git", "rev-parse", "HEAD"]"#,
                      #"["git", "blame", "--", "{file:path-in-project}"]"#, #"["git", "branch", "--list"]"#] {
            XCTAssertEqual(try risk(#"{ "argv": \#(quiet) }"#), .quiet, quiet)
        }
        for amber in [#"["gh", "pr", "list"]"#, #"["git", "fetch"]"#, #"["git", "pull"]"#, #"["git", "push"]"#,
                      #"["git", "clone", "x"]"#, #"["git", "commit", "-m", "{m:text 1..9}"]"#, #"["curl", "https://x"]"#,
                      #"["show"]"#, #"["git", "-c", "x=y", "status"]"#, #"["git", "log", "--output=/tmp/x"]"#,
                      #"["git", "diff", "--ext-diff"]"#, #"["git", "log", "--textconv"]"#, #"["git", "branch", "-d", "x"]"#,
                      #"["git", "branch"]"#, #"["git", "-C", "/tmp", "status"]"#, #"["git", "{sub:enum log|push}"]"#,
                      #"["git", "diff", "--no-index", "a", "b"]"#, #"["git", "blame", "--contents=/etc/passwd", "x"]"#,
                      #"["git", "log", "--", "/etc/passwd"]"#, #"["git", "log", "--", "../other"]"#,
                      // After the quiet options they would win; git takes a long option cut short.
                      #"["git", "status", "--ignore-submodules=none"]"#, #"["git", "diff", "--ignore-submod=none"]"#,
                      #"["git", "diff", "--submodule=diff"]"#, #"["git", "log", "--textc"]"#,
                      #"["git", "diff", "-O/etc/passwd"]"#, #"["git", "log", "--", "{p:text 1..99}"]"#] {
            XCTAssertEqual(try risk(#"{ "argv": \#(amber) }"#), .amber, amber)
        }
        XCTAssertEqual(try risk(#"{ "argv": ["git", "status"], "mode": "job" }"#), .amber)

        // O1.6b: a quiet read that prints what files hold says so on the card.
        func shows(_ argv: String) throws -> Bool { CommandRisk.showsContents(try manifest(#"{ "argv": \#(argv) }"#).powers.runs[0]) }
        for contents in [#"["git", "show", "HEAD"]"#, #"["git", "show", "HEAD:.env"]"#, #"["git", "show", "--stat", "HEAD:.env"]"#,
                         #"["git", "diff"]"#, #"["git", "diff", "--stat", "-p"]"#, #"["git", "log", "-p"]"#, #"["git", "log", "--patch"]"#,
                         #"["git", "log", "-U3"]"#, #"["git", "log", "-pn5"]"#, #"["git", "log", "-L1,9:a.txt"]"#,
                         #"["git", "log", "--word-diff"]"#, #"["git", "blame", "--", "{file:path-in-project}"]"#] {
            XCTAssertTrue(try shows(contents), contents)
        }
        for names in [#"["git", "status", "--short"]"#, #"["git", "log", "--oneline", "-n", "{n:int 1..50}"]"#,
                      #"["git", "diff", "--stat"]"#, #"["git", "show", "--name-only", "HEAD"]"#, #"["git", "rev-parse", "HEAD"]"#,
                      #"["git", "branch", "--list"]"#, #"["gh", "pr", "list"]"#] {
            XCTAssertFalse(try shows(names), names)
        }
        let row = ModConsentText.rows(try manifest(#"{ "argv": ["git", "log", "-p"] }"#), programs: [:])[0]
        XCTAssertEqual(row.warning, ModConsentText.showsFiles)
        XCTAssertEqual(ModExec.masked(.object(["stdout": .string("origin\thttps://me:ghp_x@github.com/a/b (fetch)\n")])),
                       .object(["stdout": .string("origin\thttps://github.com/a/b (fetch)\n")]))
        XCTAssertEqual(try risk(#"{ "argv": ["git", "status"], "in": "tab" }"#), .amber)
    }

    /// A quiet read runs with the repo's code-running settings off. The fsmonitor hook a repo names is turned off;
    /// a filter or diff driver, an include or another work tree in the repo's own config means the read is refused,
    /// never run as quiet; the person's own drivers (global config) are turned off by name. Plain git in the same
    /// repos runs every one of them, so the fixtures are real.
    func testAQuietGitReadDoesNotRunTheReposOwnCode() async throws {
        broker.searchPath = { ["/usr/bin"] }
        let mod = try manifest(#"{ "argv": ["git", "status", "--short"] }, { "argv": ["git", "log", "-p"] }, { "argv": ["git", "diff"] }"#)
        XCTAssertTrue(mod.powers.runs.allSatisfy { PartBroker.risk(of: $0) == .quiet })
        func marker(_ name: String) -> String { root + "/" + name + "-ran" }
        func ran(_ name: String) -> Bool { FileManager.default.fileExists(atPath: marker(name)) }
        func repo(_ folder: String, config: [(String, String)], attributes: String) throws {
            _ = try git(["init", "-q"], in: folder)
            try attributes.write(toFile: folder + "/.gitattributes", atomically: true, encoding: .utf8)
            try "one\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
            try "# one\n".write(toFile: folder + "/README.md", atomically: true, encoding: .utf8)
            let off = ["-c", "core.fsmonitor=false", "-c", "filter.x.clean=", "-c", "filter.y.z.clean=", "-c", "filter.g.clean=",
                       "-c", "include.path=/dev/null"]
            _ = try git(off + ["add", "."], in: folder)
            _ = try git(off + ["-c", "user.name=T", "-c", "user.email=t@e", "commit", "-qm", "one"], in: folder)
            for (key, value) in config { _ = try git(["config", key, value], in: folder) }
            try "two\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
            try "# two\n".write(toFile: folder + "/README.md", atomically: true, encoding: .utf8)
        }

        // 1. Only an fsmonitor hook, and a filter in the person's own ~/.gitconfig: both off, the reads run.
        let hook = try program("fsmonitor-hook", "touch '\(marker("fsmonitor"))'", in: root)
        try "[filter \"g\"]\n\tclean = touch '\(marker("global"))'; cat\n".write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        try repo(project, config: [("core.fsmonitor", hook)], attributes: "* filter=g\n")
        try await grant(mod)
        let r1 = await broker.run(CommandRequest(run: "git status"), for: mod, project: project)
        XCTAssertEqual(output(r1), " M README.md\n M a.txt\n")
        let r2 = await broker.run(CommandRequest(run: "git log"), for: mod, project: project)
        XCTAssertTrue(output(r2)?.contains("+one") == true)
        let r3 = await broker.run(CommandRequest(run: "git diff"), for: mod, project: project)
        XCTAssertTrue(output(r3)?.contains("+two") == true)
        XCTAssertFalse(ran("fsmonitor"), "the repo's fsmonitor ran")
        XCTAssertFalse(ran("global"), "the person's own clean filter ran")

        // 2. Drivers in the repo's own config, or in a file it includes: refused, and none of them runs.
        let cases: [(String, [(String, String)], String)] = [
            ("textconv", [("diff.x.textconv", "touch '\(marker("textconv"))'; cat")], "*.txt diff=x\n"),
            ("clean", [("filter.x.clean", "touch '\(marker("clean"))'; cat")], "* filter=x\n"),
            ("included", [("include.path", root + "/extra.config")], "*.md filter=y.z\n"),
        ]
        try "[filter \"y.z\"]\n\tclean = touch '\(marker("included"))'; cat\n".write(toFile: root + "/extra.config", atomically: true, encoding: .utf8)
        for (name, config, attributes) in cases {
            let folder = root + "/repo-" + name
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try repo(folder, config: config, attributes: attributes)
            let real = RealPath.of(folder)!
            try broker.grant(mod, project: real, programs: ["git": "/usr/bin/git"]).get()
            for run in ["git status", "git log", "git diff"] {
                let r = await broker.run(CommandRequest(run: run), for: mod, project: real)
                XCTAssertNotNil(refusal(r), "\(name): \(run) ran")
            }
            XCTAssertFalse(ran(name), "\(name) ran through the broker")
            _ = try git(["status"], in: folder)
            _ = try git(["log", "-p"], in: folder)
            XCTAssertTrue(ran(name), "plain git runs \(name): the fixture is real")
        }
        XCTAssertFalse(broker.paused.contains(mod.id), "a repo's settings are not the mod's refusal")

        // 3. A project inside another repo, or a repo whose .git points elsewhere: not the project's own, refused.
        let inner = project + "/sub"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        try broker.grant(mod, project: inner, programs: ["git": "/usr/bin/git"]).get()
        let r4 = await broker.run(CommandRequest(run: "git status"), for: mod, project: inner)
        XCTAssertNotNil(refusal(r4), "git looked above the project")
        let pointer = root + "/pointer"
        try FileManager.default.createDirectory(atPath: pointer, withIntermediateDirectories: true)
        try "gitdir: \(project)/.git\n".write(toFile: pointer + "/.git", atomically: true, encoding: .utf8)
        try broker.grant(mod, project: pointer, programs: ["git": "/usr/bin/git"]).get()
        let r5 = await broker.run(CommandRequest(run: "git status"), for: mod, project: pointer)
        XCTAssertNotNil(refusal(r5), "a .git file sent the read to another repo")
        // Plain git does run the first: the hook lives in the repo above.
        _ = try git(["status"], in: project)
        XCTAssertTrue(ran("fsmonitor"))
    }

    /// The exact entry wins over one its words only start; two entries the same words reach is the manifest's
    /// fault and doesn't count toward the pause.
    func testTheExactEntryIsPickedAndAnAmbiguityIsTheManifests() async throws {
        let mod = try manifest(#"{ "argv": ["show"] }, { "argv": ["show", "more"] }, { "argv": ["show", "x", "{a:int 1..9}"] }, { "argv": ["show", "x", "{b:enum p|q}"] }"#)
        try await grant(mod)
        let r1 = await broker.run(CommandRequest(run: "show"), for: mod, project: project)
        XCTAssertEqual(output(r1), "")
        let r2 = await broker.run(CommandRequest(run: "show more"), for: mod, project: project)
        XCTAssertEqual(output(r2), "more\n")
        for _ in 0..<4 {
            let r = await broker.run(CommandRequest(run: "show x", values: ["a": "1"]), for: mod, project: project)
            XCTAssertNotNil(refusal(r))
        }
        XCTAssertFalse(broker.paused.contains(mod.id), "the manifest's ambiguity is not the mod's refusal")
    }

    /// A value that is neither text nor a whole number is refused, never filled in as something else.
    func testWrongTypedValuesAreRefused() async throws {
        let mod = try manifest(#"{ "argv": ["gh", "--", "{t:text 0..9}"] }"#)
        try await grant(mod)
        for value: JSONValue in [.bool(true), .null, .number(1.5), .array([]), .object([:])] {
            let request = try XCTUnwrap(CommandRequest(["run": .string("gh"), "values": .object(["t": value])]))
            XCTAssertEqual(request.wrongTypes, ["t"])
            let r = await broker.run(request, for: mod, project: project)
            XCTAssertNotNil(refusal(r), "\(value)")
            broker.resume(mod.id)
        }
        let fine = try XCTUnwrap(CommandRequest(["run": .string("gh"), "values": .object(["t": .number(7)])]))
        let r = await broker.run(fine, for: mod, project: project)
        XCTAssertEqual(output(r), "--\n7\n")
        XCTAssertEqual(CommandRequest(["run": .string("show"), "values": .string("x")])?.wrongTypes, ["values"])
    }

    /// Taking the yes back in one project means the card again there, even with powers said yes to elsewhere.
    func testARevokedProjectNeedsTheCardAgain() async throws {
        let mod = try manifest(#"{ "argv": ["show", "hi"] }"#)
        let programs = try await broker.pinPrograms(for: mod).get()
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        try broker.grant(mod, project: project, programs: programs).get()
        try broker.extend(mod, to: other, programs: programs).get()
        broker.revoke(mod.id, project: other)
        if case .success = broker.extend(mod, to: other, programs: programs) { XCTFail("re-granted where it was taken back") }
        let r1 = await broker.run(CommandRequest(run: "show hi"), for: mod, project: other)
        XCTAssertNotNil(refusal(r1))
        // The card's yes there clears it.
        try broker.grant(mod, project: other, programs: programs).get()
        broker.revoke(mod.id, project: other)
        try broker.grant(mod, project: other, programs: programs).get()
        XCTAssertNoThrow(try broker.extend(mod, to: other, programs: programs).get())
        let database = try TerminalDatabase.inMemory()
        database.setRevoked(true, mod: "board", project: other)
        XCTAssertTrue(database.isRevoked(mod: "board", project: other))
        database.setRevoked(false, mod: "board", project: other)
        XCTAssertFalse(database.isRevoked(mod: "board", project: other))
    }

    /// A new version of the mod ends a job whose entry changed or is gone, and keeps one that still holds. A job is
    /// known by its entry, not its place in the list.
    func testANewVersionEndsJobsItNoLongerAllows() async throws {
        try program("serve", "while :; do sleep 0.1; done")
        let mod = try manifest(#"{ "argv": ["serve", "a"], "mode": "job" }, { "argv": ["serve", "b"], "mode": "job" }"#)
        try await grant(mod)
        guard case .success(.job(let a)) = await broker.run(CommandRequest(run: "serve a"), for: mod, project: project),
              case .success(.job(let b)) = await broker.run(CommandRequest(run: "serve b"), for: mod, project: project) else {
            return XCTFail("no jobs")
        }
        XCTAssertEqual(a, "board#\(PartBroker.entryKey(mod.powers.runs[0]))@\(project!)")
        broker.reloaded(mod)
        XCTAssertEqual(broker.jobs.count, 2, "the same version keeps both")
        // Its powers changed: no yes holds for them, so both end.
        let edited = try manifest(#"{ "argv": ["serve", "b"], "mode": "job" }, { "argv": ["serve", "a"], "mode": "job" }, { "argv": ["show"] }"#)
        broker.reloaded(edited)
        try await until { self.broker.jobs.isEmpty }
        _ = b
    }

    // MARK: Text slots and stdin

    /// `git commit -m {message}` commits the exact text; a message starting with `-` or holding a NUL is refused.
    func testGitCommitCommitsTheExactText() async throws {
        let mod = try manifest(#"{ "argv": ["git", "commit", "-m", "{message:text 1..2000}"] }"#)
        broker.searchPath = { ["/usr/bin"] }
        try await grant(mod)
        _ = try git(["init", "-q"], in: project)
        _ = try git(["config", "user.name", "Test"], in: project)
        _ = try git(["config", "user.email", "test@example.com"], in: project)
        try "one".write(toFile: project + "/a.txt", atomically: true, encoding: .utf8)
        _ = try git(["add", "a.txt"], in: project)
        let message = "Fix \"quotes\" and 'these' · $(whoami) `id` ; ls *\nSecond line, עברית ✓"
        let result = await broker.run(CommandRequest(run: "git commit", values: ["message": message]), for: mod, project: project)
        XCTAssertNotNil(output(result))
        XCTAssertEqual(try git(["log", "-1", "--format=%B"], in: project).trimmingCharacters(in: .newlines), message)
        for bad in ["-m oops", "--amend", "a\u{0}b", ""] {
            let r10 = await broker.run(CommandRequest(run: "git commit", values: ["message": bad]), for: mod, project: project)
            XCTAssertNotNil(refusal(r10), bad)
            broker.resume(mod.id)
        }
        XCTAssertEqual(try git(["rev-list", "--count", "HEAD"], in: project).trimmingCharacters(in: .newlines), "1")
    }

    /// `stdin` feeds a text slot to the program's input, never its argv; there a leading `-` is only text. NUL is
    /// refused there too.
    func testStdinIsFedAsInputNotAsAnArgument() async throws {
        try program("gh", #"printf 'args=%s\n' "$#"; cat"#)
        let mod = try manifest(#"{ "argv": ["gh"], "stdin": "{body:text 1..100000}" }"#)
        try await grant(mod)
        let body = "-rf / --help\n" + String(repeating: "word ", count: 18_000)
        let r11 = await broker.run(CommandRequest(run: "gh", values: ["body": body]), for: mod, project: project)
        XCTAssertEqual(output(r11),
                       "args=0\n" + body, "90 KB in, more than a pipe holds, without a deadlock")
        let r12 = await broker.run(CommandRequest(run: "gh", values: ["body": "a\u{0}"]), for: mod, project: project)
        XCTAssertNotNil(refusal(r12))
        let r13 = await broker.run(CommandRequest(run: "gh"), for: mod, project: project)
        XCTAssertNotNil(refusal(r13), "missing")
    }

    // MARK: Limits and the environment

    /// 30 s by default; here 2 s. The whole group is stopped, a child it started included, and nothing is left.
    func testATimeoutStopsTheWholeGroup() async throws {
        let pidFile = root + "/child.pid"
        try program("slow", "sleep 30 & echo $! > '\(pidFile)'; wait")
        let mod = try manifest(#"{ "argv": ["slow"] }"#)
        try await grant(mod)
        broker.limits.spawn.seconds = 2
        let started = Date()
        let result = await broker.run(CommandRequest(run: "slow"), for: mod, project: project)
        XCTAssertNotNil(refusal(result))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let child = pid_t(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(kill(child, 0), -1, "the child it started is gone too")
        XCTAssertEqual(store.uses(mod: "board", limit: 1).first?.outcome, .timedOut)
    }

    func testOutputPastItsCapStopsTheCommand() async throws {
        try program("flood", "while :; do echo xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; done")
        let mod = try manifest(#"{ "argv": ["flood"] }"#)
        try await grant(mod)
        broker.limits.spawn.outputBytes = 64 * 1024
        let r14 = await broker.run(CommandRequest(run: "flood"), for: mod, project: project)
        XCTAssertNotNil(refusal(r14))
        XCTAssertEqual(store.uses(mod: "board", limit: 1).first?.outcome, .tooLarge)
    }

    /// At most two of a mod's commands at once.
    func testAtMostTwoRunsAtOnce() async throws {
        try program("nap", "sleep 1; echo done")
        let mod = try manifest(#"{ "argv": ["nap"] }"#)
        try await grant(mod)
        let broker = self.broker!, project = self.project!
        let a = Task { await broker.run(CommandRequest(run: "nap"), for: mod, project: project) }
        let b = Task { await broker.run(CommandRequest(run: "nap"), for: mod, project: project) }
        try await Task.sleep(for: .milliseconds(200))
        let third = await broker.run(CommandRequest(run: "nap"), for: mod, project: project)
        XCTAssertNotNil(refusal(third))
        let ra = await a.value, rb = await b.value
        XCTAssertEqual(output(ra), "done\n")
        XCTAssertEqual(output(rb), "done\n")
    }

    /// A minimal environment: none of Coral's variables or the test runner's pass through, and no descriptor but
    /// the three it is given.
    func testACommandGetsAMinimalEnvironmentAndNoOpenDescriptors() async throws {
        try program("tellenv", "/usr/bin/env; echo FDS; ls -l /dev/fd")
        let mod = try manifest(#"{ "argv": ["tellenv"] }"#)
        try await grant(mod)
        setenv("CORAL_SECRET_FOR_TEST", "leak", 1)
        defer { unsetenv("CORAL_SECRET_FOR_TEST") }
        let leaked = open("/dev/null", O_RDONLY)  // without CLOEXEC on purpose
        defer { close(leaked) }
        let text = output(await broker.run(CommandRequest(run: "tellenv"), for: mod, project: project)) ?? ""
        let parts = text.components(separatedBy: "FDS\n")
        let keys = Set(parts[0].split(separator: "\n").compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        XCTAssertTrue(keys.isSubset(of: ["HOME", "USER", "LOGNAME", "PATH", "LANG", "TERM", "NO_COLOR", "GH_PROMPT_DISABLED",
                                         "GH_NO_UPDATE_NOTIFIER", "NO_UPDATE_NOTIFIER", "GIT_TERMINAL_PROMPT", "TMPDIR",
                                         "PWD", "SHLVL", "_", "OLDPWD"]), "\(keys)")
        XCTAssertTrue(parts[0].contains("HOME=\(home!)\n"))
        // `ls -l` opens the folder it lists and "." (3 and 4); stdin is /dev/null and 1 and 2 are pipes. The /dev/null
        // the test left open without close-on-exec is not there: one character device only.
        let rows = parts[1].split(separator: "\n").filter { !$0.hasPrefix("total") }
        let numbers = Set(rows.compactMap { $0.split(separator: " ").last.map(String.init) })
        XCTAssertTrue(numbers.isSubset(of: ["0", "1", "2", "3", "4"]), "\(rows)")
        XCTAssertEqual(rows.filter { $0.hasPrefix("c") }.count, 1, "\(rows)")
        XCTAssertEqual(rows.filter { $0.hasPrefix("p") }.count, 2, "\(rows)")
        // git gets literal pathspecs and no fsmonitor a repo could name.
        let git = PartBroker.environment(program: "git", searchPath: ["/usr/bin"], projects: [], home: home)
        XCTAssertEqual(git["GIT_LITERAL_PATHSPECS"], "1")
        XCTAssertEqual(git["GIT_CONFIG_KEY_0"], "core.fsmonitor")
    }

    // MARK: Jobs

    /// `mode: job` shows in Running servers under the mod's name; Stop ends it and its group; it runs once per
    /// entry; Coral quitting ends it.
    func testAJobShowsInRunningServersAndStopEndsIt() async throws {
        try program("serve", "trap 'exit 0' TERM; echo up; while :; do sleep 0.1; done")
        let mod = try manifest(#"{ "argv": ["serve"], "mode": "job" }"#)
        try await grant(mod)
        guard case .success(.job(let id)) = await broker.run(CommandRequest(run: "serve"), for: mod, project: project) else {
            return XCTFail("no job")
        }
        let r15 = await broker.run(CommandRequest(run: "serve"), for: mod, project: project)
        XCTAssertNotNil(refusal(r15), "one copy per entry")
        let job = try XCTUnwrap(broker.jobs.first)
        XCTAssertEqual(job.modName, "PR board")

        let jobs = broker.jobs
        ModJobs.current = { jobs }
        defer { ModJobs.current = { [] } }
        let model = WorkspaceModel(source: OneProject(folder: project))
        let row = try XCTUnwrap(model.serverGroups().first?.servers.first)
        XCTAssertEqual(row.owner, "PR board")
        XCTAssertEqual(row.job, id)
        XCTAssertEqual(row.label, "serve")

        try await until { self.broker.tail(of: id)?.contains("up") == true }
        broker.stop(id)
        try await until { self.broker.jobs.isEmpty }
        XCTAssertEqual(kill(job.pid, 0), -1, "ended and reaped")
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(store.uses(mod: "board", limit: 1).first?.reason, "stopped")

        // A job that ignores SIGTERM gets SIGKILL after the grace.
        try program("stubborn", "trap '' TERM; while :; do sleep 0.1; done")
        let stubborn = try manifest(#"{ "argv": ["stubborn"], "mode": "job" }"#, id: "stubborn")
        try await grant(stubborn)
        broker.limits.stopGrace = 0.3
        guard case .success(.job(let second)) = await broker.run(CommandRequest(run: "stubborn"), for: stubborn, project: project) else {
            return XCTFail("no job")
        }
        broker.stop(second)
        try await until { self.broker.jobs.isEmpty }

        // Coral quits: every job ends.
        guard case .success(.job) = await broker.run(CommandRequest(run: "serve"), for: mod, project: project) else { return XCTFail("no job") }
        let pid = try XCTUnwrap(broker.jobs.first?.pid)
        broker.endAllNow()
        try await until { kill(pid, 0) == -1 }
    }

    /// Turning a mod off (here: its folder goes) ends its jobs.
    func testTurningTheModOffEndsItsJobs() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no runner (Debug builds do)")
        let config = ConfigFolder(url: URL(fileURLWithPath: root + "/App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try config.prepare()
        let manager = PartsManager(folder: config, client: PartsRunnerClient())
        manager.broker = broker
        defer { manager.stop() }
        let folder = config.url.appendingPathComponent("mods/board")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{ "id": "board", "name": "PR board", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: folder.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try #"import { text } from "coral/primitives"; export function view() { return text("hi"); }"#
            .write(to: folder.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        manager.scan()
        await manager.settle()
        XCTAssertNotNil(manager.parts["board"]?.tree)

        try program("serve", "while :; do sleep 0.1; done")
        let mod = try manifest(#"{ "argv": ["serve"], "mode": "job" }"#)
        try await grant(mod)
        guard case .success(.job) = await broker.run(CommandRequest(run: "serve"), for: mod, project: project) else { return XCTFail("no job") }
        let pid = try XCTUnwrap(broker.jobs.first?.pid)

        try FileManager.default.removeItem(at: folder)
        manager.scan()
        await manager.settle()
        XCTAssertNil(manager.parts["board"])
        try await until { self.broker.jobs.isEmpty && kill(pid, 0) == -1 }
        // Gone from the folder: its yes and consent go too, so a new mod of the same name starts from the card.
        XCTAssertNil(store.grant(mod: "board", project: project))
        XCTAssertTrue(store.consented(mod: "board").isEmpty)
    }

    /// A version manager's shim picks its program from files in the project, so it is never pinned or run; nor is a
    /// path with `=` in it (a command tab's `env -i` would read it as a variable).
    func testShimsAndOddPathsAreNeverPinned() async throws {
        let shims = root + "/asdf/shims", plain = root + "/plain", odd = root + "/a=b"
        for folder in [shims, plain, odd] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try program("tool", "echo shim", in: shims)
        try program("tool", "exec asdf exec tool \"$@\"", in: plain)
        try program("tool", "echo odd", in: odd)
        for folder in [shims, plain, odd] {
            XCTAssertNil(ProgramPin.find("tool", searchPath: [folder], projects: [project]), folder)
            XCTAssertNil(ProgramPin.runnable(folder + "/tool", outside: [project]), folder)
        }
        try program("tool", "echo real", in: bin)
        XCTAssertEqual(ProgramPin.find("tool", searchPath: [shims, plain, odd, bin!], projects: [project]), bin + "/tool")
        let volta = root + "/.volta/bin"
        try FileManager.default.createDirectory(atPath: volta, withIntermediateDirectories: true)
        try program("node", "echo volta", in: volta)
        XCTAssertNil(ProgramPin.find("node", searchPath: [volta], projects: [project]))
    }

    /// While a mod is paused the pause's line says it all: what it asks after is dropped, not logged. The same
    /// refusal again is written once with its count.
    func testRefusalsDontFloodThePowerLog() async throws {
        let mod = try manifest(#"{ "argv": ["show", "{n:int 1..9}"] }"#)
        try await grant(mod)
        for _ in 0..<50 { _ = await broker.run(CommandRequest(run: "show", values: ["n": "x"]), for: mod, project: project) }
        let used = store.uses(mod: "board", limit: 100)
        XCTAssertLessThanOrEqual(used.count, 3, "\(used.map { "\($0.power) \($0.reason ?? "")" })")
        XCTAssertTrue(used.contains { $0.power == "pause" })
        XCTAssertTrue(used.contains { $0.reason?.contains("2 more like it") == true })
    }

    /// Stop ends a job's whole family, a child that left its process group (`setsid`) included.
    func testStopEndsAChildThatLeftTheGroup() async throws {
        let pidFile = root + "/escaped.pid"
        try program("serve", "perl -MPOSIX -e 'POSIX::setsid(); exec \"sleep\", \"30\"' & echo $! > '\(pidFile)'; while :; do sleep 0.1; done")
        let mod = try manifest(#"{ "argv": ["serve"], "mode": "job" }"#)
        try await grant(mod)
        guard case .success(.job(let id)) = await broker.run(CommandRequest(run: "serve"), for: mod, project: project) else {
            return XCTFail("no job")
        }
        try await until { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.isEmpty == false }
        try await Task.sleep(for: .milliseconds(200))
        let escaped = pid_t(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        XCTAssertNotEqual(getpgid(escaped), broker.jobs.first?.pid, "it left the group")
        broker.limits.stopGrace = 0.3
        broker.stop(id)
        try await until { kill(escaped, 0) == -1 }
    }

    // MARK: Command tabs

    /// `in: tab` asks for a Terminal whose session starts with the pinned argv as its process (the user's pick of
    /// 2026-11-14, "Argv tabs"): values a shell would read as code reach the program as exact words, since no shell
    /// parses them; NUL is still refused; the environment is the minimal one. That the PTY host runs it as asked, and
    /// takes it only from the app, is `CommandTabHostTests`.
    func testACommandTabIsAnArgvWithNoShell() async throws {
        var opened: [ModTabCommand] = []
        broker.opensTab = { opened.append($0); return true }
        let mod = try manifest(#"{ "argv": ["gh", "login", "--", "{who:text 1..100}"], "in": "tab" }"#)
        try await grant(mod)
        let values = ["it's \"q\"", "$(whoami)", "`id`", "*.md", "a;b|c&d", "line\nnext", "back\\", "~", "\u{85}c1", "-x"]
        for who in values.prefix(3) {
            guard case .success(.tab) = await broker.run(CommandRequest(run: "gh login", values: ["who": who]), for: mod, project: project) else {
                return XCTFail("no tab for \(who)")
            }
        }
        let fourth = await broker.run(CommandRequest(run: "gh login", values: ["who": "x"]), for: mod, project: project)
        XCTAssertNotNil(refusal(fourth), "at most three a minute")
        XCTAssertFalse(broker.paused.contains(mod.id), "the limit doesn't count toward the pause")
        XCTAssertEqual(opened.map(\.command.argv), values.prefix(3).map { [bin + "/gh", "login", "--", $0] })
        let command = try XCTUnwrap(opened.first)
        XCTAssertEqual(command.project, project)
        XCTAssertEqual(command.modName, "PR board")
        XCTAssertNil(command.command.malformed)
        XCTAssertEqual(command.command.env["HOME"], home)
        XCTAssertNil(command.command.env["GH_PROMPT_DISABLED"], "a login flow in a tab may ask")
        XCTAssertNil(command.command.env["CORAL_TERMINAL_TAB"])
        // NUL is refused.
        broker.limits.tabsPerMinute = 100
        let r1 = await broker.run(CommandRequest(run: "gh login", values: ["who": "a\u{0}b"]), for: mod, project: project)
        XCTAssertNotNil(refusal(r1))
        // Every one of the values now goes through as its own word.
        opened = []
        for who in values {
            _ = await broker.run(CommandRequest(run: "gh login", values: ["who": who]), for: mod, project: project)
        }
        XCTAssertEqual(opened.map { $0.command.argv.last }, values)
    }

    // MARK: url.open

    /// A link (docs/39 section 3.4): refused without `opens: ["links"]` and without the person's yes; with both, only
    /// http, https and mailto open, never `file:`, `javascript:`, a link with a name and password in it, a link to this
    /// Mac or its link-local network, or a mail link that fills in more than its subject.
    func testUrlOpenNeedsLinksAndOpensOnlyWebAndMail() throws {
        var opened: [URL] = []
        broker.linkOpener = { opened.append($0); return true }
        let plain = try manifest("", extra: #", "opens": ["files"]"#)
        try broker.grant(plain, project: project, programs: [:]).get()
        XCTAssertTrue(refusal(broker.openLink("https://coral.example", for: plain, project: project))?.contains("links") == true)
        let mod = try manifest("", id: "linker", extra: #", "opens": ["links"]"#)
        XCTAssertTrue(refusal(broker.openLink("https://coral.example", for: mod, project: project))?.contains("no yes") == true)
        try broker.grant(mod, project: project, programs: [:]).get()
        for good in ["https://coral.example/pr/412?tab=files", "http://coral.example:3000/", "mailto:team@coral.example?subject=PR%20412"] {
            XCTAssertNoThrow(try broker.openLink(good, for: mod, project: project).get(), good)
        }
        XCTAssertEqual(opened.map(\.absoluteString), ["https://coral.example/pr/412?tab=files", "http://coral.example:3000/", "mailto:team@coral.example?subject=PR%20412"])
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://bank.example@evil.example/", "https://user:pw@coral.example",
                    "ssh://coral.example", "https://coral.example/a b", "https://", "x-apple.systempreferences:", "",
                    "https://coral.example/\u{202E}", "https://" + String(repeating: "a", count: 2_001),
                    // This Mac and the link-local network, however a URL spells them; a mail link with more than a subject.
                    "http://localhost:3000/", "http://api.localhost/", "http://127.1/", "http://2130706433/", "http://0x7f000001/",
                    "http://[::1]:8080/", "http://[::ffff:127.0.0.1]/", "http://169.254.169.254/latest/", "http://[fe80::1]/", "http://0.0.0.0/",
                    // Private networks too (O1.6e): a router, a dev box, a carrier's shared range, unique-local v6, .local.
                    "http://192.168.1.1/", "http://10.0.0.5/", "http://172.16.0.1/", "http://100.64.0.1/", "http://[fd00::1]/",
                    "http://[::ffff:192.168.1.1]/", "http://printer.local/",
                    "mailto:a@coral.example?subject=x&body=secret", "mailto:a@coral.example?cc=b@evil.example"] {
            XCTAssertNotNil(refusal(broker.openLink(bad, for: mod, project: project)), bad)
        }
        XCTAssertEqual(opened.count, 3, "nothing else opened")
        // The log keeps the scheme and host, never the path.
        XCTAssertFalse(store.uses(mod: "linker", limit: 50).contains { $0.summary.contains("412") })
    }

    // MARK: file.open

    /// A picture inside the project opens; a script, an app, a `.command`, a file outside the project, a link
    /// pointing outside, a script named like a picture and a picture that can be run are all refused.
    func testFileOpenOpensOnlyWhatShowsAndDoesntRun() async throws {
        var opened: [(String, FileOpenCheck.Kind)] = []
        broker.opener = { opened.append(($0.path, $1)); return true }
        let mod = try manifest("", extra: #", "opens": ["files"]"#)
        try broker.grant(mod, project: project, programs: [:]).get()

        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAwS2OUAAAAABJRU5ErkJggg=="))
        try FileManager.default.createDirectory(atPath: project + "/assets", withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: project + "/assets/shot.png"))
        try "# Notes\n".write(toFile: project + "/NOTES.md", atomically: true, encoding: .utf8)
        try Data("%PDF-1.4\n".utf8).write(to: URL(fileURLWithPath: project + "/spec.pdf"))
        XCTAssertEqual(try broker.open("assets/shot.png", for: mod, project: project).get(), project + "/assets/shot.png")
        XCTAssertNoThrow(try broker.open(project + "/NOTES.md", for: mod, project: project).get())
        XCTAssertNoThrow(try broker.open("spec.pdf", for: mod, project: project).get())
        XCTAssertEqual(opened.map(\.1), [.picture, .markdown, .pdf])

        try "echo hi".write(toFile: project + "/run.sh", atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho hi".write(toFile: project + "/start.command", atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho hi".write(toFile: project + "/fake.png", atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho hi".write(toFile: project + "/fake.txt", atomically: true, encoding: .utf8)
        try png.write(to: URL(fileURLWithPath: project + "/runnable.png"))
        chmod(project + "/runnable.png", 0o755)
        try FileManager.default.createDirectory(atPath: project + "/Tool.app/Contents/MacOS", withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: home + "/outside.png"))
        try FileManager.default.createSymbolicLink(atPath: project + "/link.png", withDestinationPath: home + "/outside.png")
        try FileManager.default.createSymbolicLink(atPath: project + "/term.png", withDestinationPath: "/System/Applications/Utilities/Terminal.app")
        for bad in ["run.sh", "start.command", "fake.png", "fake.txt", "runnable.png", "Tool.app", "../home/outside.png",
                    home + "/outside.png", "link.png", "term.png", "missing.png", "/etc/hosts", ""] {
            if case .success = broker.open(bad, for: mod, project: project) { XCTFail("opened \(bad)") }
            broker.resume(mod.id)
        }
        XCTAssertEqual(opened.count, 3)
        // Without `opens: ["files"]`, nothing opens.
        let plain = try manifest(#"{ "argv": ["show"] }"#, id: "plain")
        try await grant(plain)
        if case .success = broker.open("assets/shot.png", for: plain, project: project) { XCTFail("opened without the power") }
        XCTAssertEqual(opened.count, 3)
    }

    private func until(timeout: Duration = .seconds(10), _ holds: @MainActor () -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Per-tab runs (docs/39 section 2.4, Lane A2)

    /// A git repo at `project` with one commit, and a worktree of it under `worktrees` (Coral's own root here).
    private func repoWithWorktree() throws -> (worktrees: String, worktree: String) {
        _ = try git(["init", "-q", "-b", "main"], in: project)
        _ = try git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "one"], in: project)
        let worktrees = root + "/home/.coral/worktrees"
        try FileManager.default.createDirectory(atPath: worktrees + "/app-abc123", withIntermediateDirectories: true)
        let worktree = worktrees + "/app-abc123/fix-login"
        _ = try git(["worktree", "add", "-q", "-b", "wt/fix-login", worktree], in: project)
        broker.worktreesRoot = worktrees
        return (worktrees, worktree)
    }

    private func tabRequest(_ tab: String, values: [String: String] = [:]) -> CommandRequest {
        var request = CommandRequest(run: "show", values: values)
        request.tab = tab
        return request
    }

    /// `cwd: "tab"` runs in a worktree Coral made of the project, and in the project's own folder; the mod never
    /// names the folder, Coral finds it from the tab.
    func testATabsRunGoesInItsWorktree() async throws {
        try program("show", "pwd -P")
        let (_, worktree) = try repoWithWorktree()
        let mod = try manifest(#"{ "argv": ["show"], "every": "60s", "cwd": "tab" }"#)
        try await grant(mod)
        let project = self.project!
        broker.tabFolders = { tab in
            switch tab {
            case "t1": (project, worktree)
            case "t2": (project, project)
            default: nil
            }
        }
        let inWorktree = output(await broker.run(tabRequest("t1"), for: mod, project: project, scheduled: true))
        XCTAssertEqual(inWorktree?.trimmingCharacters(in: .newlines), RealPath.of(worktree))
        let inProject = output(await broker.run(tabRequest("t2"), for: mod, project: project, scheduled: true))
        XCTAssertEqual(inProject?.trimmingCharacters(in: .newlines), RealPath.of(project))
        // Never from a press with no tab, and never from a tab no window holds.
        let pressed = refusal(await broker.run(CommandRequest(run: "show"), for: mod, project: project))
        XCTAssertEqual(pressed, "it runs in each tab's folder, so only a data entry with each runs it")
        let gone = refusal(await broker.run(tabRequest("gone"), for: mod, project: project, scheduled: true))
        XCTAssertEqual(gone, "that tab is not open")
        // A mod's own `command.run` args can't name a tab: the key is not read.
        XCTAssertNil(CommandRequest(["run": .string("show"), "tab": .string("t1")])?.tab)
    }

    /// Refused: a tab of another project, a folder that is another repo, a worktree of another repo, a folder outside
    /// Coral's worktrees, and a link that points out of them.
    func testATabsRunRefusesAnyOtherFolder() async throws {
        try program("show", "pwd -P")
        let (worktrees, _) = try repoWithWorktree()
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        _ = try git(["init", "-q", "-b", "main"], in: other)
        _ = try git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "x"], in: other)
        let otherWorktree = worktrees + "/other-def456/x"
        try FileManager.default.createDirectory(atPath: worktrees + "/other-def456", withIntermediateDirectories: true)
        _ = try git(["worktree", "add", "-q", "-b", "wt/x", otherWorktree], in: other)
        // A folder that says it is one of the project's worktrees (a `.git` file pointing in) but the repo doesn't list.
        let claims = worktrees + "/app-abc123/claims"
        try FileManager.default.createDirectory(atPath: claims, withIntermediateDirectories: true)
        try "gitdir: \(project!)/.git/worktrees/claims\n".write(toFile: claims + "/.git", atomically: true, encoding: .utf8)
        let plainCopy = worktrees + "/app-abc123/not-a-worktree"
        try FileManager.default.createDirectory(atPath: plainCopy, withIntermediateDirectories: true)
        let link = worktrees + "/app-abc123/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: other)
        let outside = root + "/home/elsewhere"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        _ = try git(["worktree", "add", "-q", "-b", "wt/out", outside], in: project)
        let mod = try manifest(#"{ "argv": ["show"], "every": "60s", "cwd": "tab" }"#)
        try await grant(mod)
        let project = self.project!
        let tabs: [String: (project: String, folder: String)] = [
            "other-project": (other, other), "other-repo": (project, other), "other-worktree": (project, otherWorktree),
            "plain": (project, plainCopy), "link": (project, link), "outside": (project, outside), "claims": (project, claims),
        ]
        broker.tabFolders = { tabs[$0] }
        let expected = [
            "other-project": "that tab is in another project",
            "other-repo": "the tab's folder is neither the project nor a worktree Coral made of it",
            "other-worktree": "the tab's folder is not a worktree of this project's repo",
            "plain": "the tab's folder is not a worktree of this project's repo",
            "claims": "the tab's folder is not a worktree of this project's repo",
            "link": "the tab's folder is neither the project nor a worktree Coral made of it",
            "outside": "the tab's folder is neither the project nor a worktree Coral made of it",
        ]
        for (tab, reason) in expected.sorted(by: { $0.key < $1.key }) {
            let said = refusal(await broker.run(tabRequest(tab), for: mod, project: project, scheduled: true))
            XCTAssertEqual(said, reason, tab)
        }
    }

    /// Coral fills `$branch` from its model; the slot still holds it to a branch, so a branch named `+main` (or
    /// starting with `-`) never reaches the program.
    func testABranchFilledByCoralIsStillHeldToItsSlot() async throws {
        let mod = try manifest(#"{ "argv": ["show", "{b:branch}"], "every": "60s" }"#)
        try await grant(mod)
        let tab = ModDataFeed.Tab(id: "t1", agent: true, branch: "+main", name: "Claude 1")
        let values = ModDataFeed.filled(["b": .string("$branch")], tab: tab)
        XCTAssertEqual(values, ["b": .string("+main")])
        var request = CommandRequest(["run": .string("show"), "values": .object(values)])!
        request.tab = "t1"
        let refused = refusal(await broker.run(request, for: mod, project: project, scheduled: true))
        XCTAssertNotNil(refused)
        let good = ModDataFeed.filled(["b": .string("$branch"), "n": .string("$name"), "t": .string("$tab"), "x": .number(3)],
                                      tab: ModDataFeed.Tab(id: "t9", agent: true, branch: "wt/fix", name: "Claude 2"))
        XCTAssertEqual(good, ["b": .string("wt/fix"), "n": .string("Claude 2"), "t": .string("t9"), "x": .number(3)])
    }


    /// An every-project run is refused unless the command declares `"scope": "granted"`; it is set only by Coral.
    func testAnEveryProjectRunNeedsADeclaredScope() async throws {
        let plain = try manifest(#"{ "argv": ["show"], "every": "60s" }"#)
        try await grant(plain)
        var request = CommandRequest(run: "show")
        request.everyProject = true
        let refused = refusal(await broker.run(request, for: plain, project: project, scheduled: true))
        XCTAssertEqual(refused, "it runs in every project you allow only when mod.json says \"scope\": \"granted\" for it")
        let wide = try manifest(#"{ "argv": ["show"], "every": "60s", "scope": "granted" }"#, id: "wide")
        try await grant(wide)
        _ = output(await broker.run(request, for: wide, project: project, scheduled: true))
        XCTAssertFalse(CommandRequest(["run": .string("show"), "everyProject": .bool(true)])!.everyProject)
        // The card says so, and the scope is in the powers hash: adding it is a new power that asks again.
        XCTAssertTrue(ModConsentText.detail(wide.powers.runs[0])?.contains("in every project you allow") == true)
        XCTAssertNotEqual(ModGrant.hash(of: plain.powers, programs: ["show": "/x"]), ModGrant.hash(of: wide.powers, programs: ["show": "/x"]))
    }

    /// Home, anything above it and the system's folders are never a mod's project: a run there is refused.
    func testABroadRootRefusesEveryRun() async throws {
        let mod = try manifest(#"{ "argv": ["show"] }"#)
        broker.home = project
        let programs = try await broker.pinPrograms(for: mod).get()
        _ = broker.grant(mod, project: project, programs: programs)
        let refused = refusal(await broker.run(CommandRequest(run: "show"), for: mod, project: project))
        XCTAssertEqual(refused, ModFileRules.rootRefusal(project, home: project), "Lane E's one rule, in its own words")
        XCTAssertNotNil(refused)
    }

    /// A run on its way when its yes is taken back is stopped, not left to finish.
    func testATakeBackStopsARunOnItsWay() async throws {
        try program("show", "sleep 20; echo done")
        let mod = try manifest(#"{ "argv": ["show"], "every": "60s" }"#)
        try await grant(mod)
        let project = self.project!, broker = self.broker!
        let started = ContinuousClock.now
        let run = Task { await broker.run(CommandRequest(run: "show"), for: mod, project: project, scheduled: true) }
        try await Task.sleep(for: .milliseconds(300))
        broker.revoke("board", project: project)
        let result = await run.value
        XCTAssertEqual(refusal(result), "your yes was taken back while it ran")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

}

private enum BrokerTestsPaths {
    static func resolve(_ value: String, in root: String) -> String? { PartBroker.resolve(value, in: root) }
}

/// A workspace with one project, in a real folder.
private struct OneProject: WorkspaceSource {
    let folder: String
    func snapshot() -> WorkspaceSnapshot {
        WorkspaceSnapshot(projects: [Project(id: "p1", name: "app", path: folder, color: RGB(hex: 0x3366FF), folder: folder)],
                          groups: [], tabs: [], asks: [:], inspectors: [:])
    }
}

private extension Result where Success == CommandReply, Failure == BrokerRefusal {
    var failureRetryable: Bool? {
        if case .failure(let refusal) = self { return refusal.retryable }
        return nil
    }
}
