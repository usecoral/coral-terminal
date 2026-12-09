import CoralKit
import Foundation
import Testing
@testable import CoralParts

// P2.8 (docs/36 §5, §8.2): a view's `data` export read strictly, a command's output turned into data
// (never code), and the check's rules for it.

@Test func aDataExportReadsRunAndSubscribeEntriesSideBySide() {
    let read = ModData.read("""
    { "prs": { "run": "gh pr list", "parse": "json", "values": { "limit": 30 }, "sample": [1] },
      "log": { "run": "git log", "parse": "lines" },
      "readme": { "run": "cat-ish" },
      "agents": { "subscribe": "agents" } }
    """)
    #expect(read.problems == [])
    #expect(read.runs.map(\.key) == ["log", "prs", "readme"])
    #expect(read.runs.first { $0.key == "prs" } == ModData.Run(key: "prs", run: "gh pr list", parse: .json, values: ["limit": 30], sample: [1]))
    #expect(read.runs.first { $0.key == "readme" }?.parse == .text)
    #expect(read.subscribes == ["agents": "agents"])
}

@Test func whatADataExportCantHaveIsDroppedWithAReason() {
    let read = ModData.read("""
    { "project": { "run": "gh pr list" }, "runs": { "run": "gh pr list" }, "bad-key": { "run": "gh pr list" },
      "odd": { "run": "gh pr list", "every": "1s" }, "xml": { "run": "gh pr list", "parse": "xml" },
      "vals": { "run": "gh pr list", "values": [1] }, "nothing": {}, "plain": 3 }
    """)
    #expect(read.runs.isEmpty)
    #expect(read.problems.count == 8)
    #expect(read.problems.contains { $0.contains("project is Coral's own") })
    #expect(read.problems.contains { $0.contains("runs is Coral's own") })
    #expect(read.problems.contains { $0.contains("every is not a key") }, "every belongs to the command in mod.json, not here")
    #expect(read.problems.contains { $0.contains("parse is") })
    #expect(ModData.read("[1, 2]").problems.count == 1)
    #expect(ModData.read(nil) == ModData.Read())
    // At most eight run entries.
    let many = "{" + (0..<10).map { "\"k\($0)\": { \"run\": \"gh pr list\" }" }.joined(separator: ",") + "}"
    #expect(ModData.read(many).runs.count == ModData.maxRuns)
}

@Test func outputBecomesDataNeverCode() throws {
    // JSON is parsed into values; a string that looks like code stays a string.
    let json = Data(#"[{ "title": "\"); globalThis.owned = 1; //", "n": 412 }]"#.utf8)
    #expect(try ModData.value(of: json, as: .json).get() == [["title": "\"); globalThis.owned = 1; //", "n": 412]])
    #expect(throws: ModData.Failure.self) { try ModData.value(of: Data("not json".utf8), as: .json).get() }
    #expect(throws: ModData.Failure.self) { try ModData.value(of: Data("export function view() {}".utf8), as: .json).get() }
    #expect(try ModData.value(of: Data("a\r\nb\n\nc\n".utf8), as: .lines).get() == ["a", "b", "", "c"])
    #expect(try ModData.value(of: Data("".utf8), as: .lines).get() == [])
    #expect(try ModData.value(of: Data("hi\n".utf8), as: .text).get() == "hi\n")
    // Held to its size as data.
    let big = Data(repeating: UInt8(ascii: "a"), count: ModData.valueBytes + 10)
    #expect(throws: ModData.Failure.self) { try ModData.value(of: big, as: .text).get() }
}

@Test func placeholdersSamplesAndTheMergeKeepCoralsKeys() {
    let read = ModData.read(#"{ "prs": { "run": "gh pr list", "parse": "json", "sample": [1, 2] }, "log": { "run": "git log", "parse": "lines" } }"#)
    let empty = ModData.placeholders(read)
    #expect(empty["prs"] == .null && empty["log"] == [])
    #expect(empty["runs"]?["prs"] == ["loading": false, "error": .null, "updatedAt": .null, "code": .null, "stderr": "", "truncated": false])
    let samples = ModData.samples(read, at: Date(timeIntervalSince1970: 0))
    #expect(samples["prs"] == [1, 2])
    #expect(samples["runs"]?["log"]?["updatedAt"] == "1970-01-01T00:00:00Z")
    // The pane's keys win; `runs` is Coral's and always the feed's.
    let merged = ModData.merge(["project": ["name": "core-api"], "runs": "theirs"], ["project": "x", "prs": [3], "runs": [:]])
    #expect(merged == ["project": ["name": "core-api"], "prs": [3], "runs": [:]])
}

private func check(_ manifest: String, _ view: String) -> [String] {
    PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.description)
}

private let boardManifest = """
{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
  { "argv": ["gh", "pr", "list", "--limit", "{limit:int 1..100}"], "every": "60s" },
  { "argv": ["gh", "pr", "view", "{n:int 1..99999}"] },
  { "argv": ["gh", "pr", "merge", "{n:int 1..99999}"] } ] } }
"""

@Test func theCheckHoldsDataEntriesToTheManifest() {
    let fine = """
    import { text } from "coral/primitives";
    export const data = { prs: { run: "gh pr list", parse: "json" } };
    export function view({ prs }) { return text(String((prs ?? []).length), { label: "x" }); }
    const merge = { action: "command.run", args: { run: "gh pr merge" } };
    const view2 = { action: "command.run", args: { run: "gh pr view" } };
    const again = { action: "data.refresh" };
    """
    #expect(check(boardManifest, fine).filter { $0.contains("error") } == [])

    // A run that names no declared command, one that names two, and a parse Coral doesn't know.
    let wrong = """
    import { text } from "coral/primitives";
    export const data = { a: { run: "gh issue list" }, b: { run: "gh pr" }, c: { run: "gh pr list", parse: "yaml" } };
    export function view() { return text("x"); }
    """
    let found = check(boardManifest, wrong)
    #expect(found.contains { $0.contains("\"gh issue list\" is not a command under powers.runs") })
    #expect(found.contains { $0.contains("\"gh pr\" names 3 commands") })
    #expect(found.contains { $0.contains("parse is \"json\", \"lines\" or \"text\"") })

    // data.refresh needs a command under powers.runs.
    let none = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1 }"#
    #expect(check(none, "import { text } from \"coral/primitives\"; export function view() { return text(\"x\"); } const a = { action: \"data.refresh\" };")
        .contains { $0.contains("data.refresh needs a command under powers.runs") })
}

@Test func everyHasAFloor() throws {
    let fast = try PartManifest.read(Data(#"{ "id": "b", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [ { "argv": ["gh", "pr", "list"], "every": "5s" } ] } }"#.utf8))
    #expect(fast.issues().contains { $0.level == .error && $0.message.contains("every can't be under 10s") })
    let fine = try PartManifest.read(Data(#"{ "id": "b", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [ { "argv": ["gh", "pr", "list"], "every": "10s" } ] } }"#.utf8))
    #expect(fine.isValid)
}

@Test func aLongOutputCanKeepItsEnd() throws {
    let read = ModData.read(#"{ "log": { "run": "gh run view", "parse": "lines", "keep": "tail" }, "j": { "run": "gh run view", "parse": "json", "keep": "tail" }, "k": { "run": "x", "keep": "end" } }"#)
    #expect(read.runs.map(\.key) == ["log"])
    #expect(read.runs.first?.keepTail == true)
    #expect(read.problems.count == 2)
    let lines = (0..<60_000).map { "line \($0)" }.joined(separator: "\n") + "\nthe end\n"
    let kept = try ModData.value(of: Data(lines.utf8), as: .lines, keepTail: true).get()
    #expect(kept.array?.last == "the end")
    #expect(kept.array?.first?.string?.hasPrefix("line ") == true, "it starts at a line's start")
    #expect(throws: ModData.Failure.self) { try ModData.value(of: Data(lines.utf8), as: .lines).get() }
}

@Test func anIntSlotTakesIdsAsLargeAsJavaScriptHoldsExactly() throws {
    let t = try ArgvTemplate(["gh", "run", "view", "{id:int 1..9007199254740991}"])
    #expect(try t.filled(with: ["id": "123456789012"]).get() == ["gh", "run", "view", "123456789012"])
    #expect(try t.filled(with: ["id": "9007199254740991"]).get().last == "9007199254740991")
    #expect(throws: ArgvTemplate.Malformed.self) { try t.filled(with: ["id": "9007199254740992"]).get() }
    #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "{id:int 1..9007199254740992}"]) }
    #expect(throws: ArgvTemplate.Malformed.self) { try t.filled(with: ["id": "-1"]).get() }
}

@Test func aViewTickIsATimeOfAtLeastASecond() {
    #expect(ModData.tick(nil) == nil)
    #expect(ModData.tick(#""1s""#) == .success(1))
    #expect(ModData.tick(#""5m""#) == .success(300))
    #expect(ModData.tick("2") == .success(2))
    #expect(ModData.tick("0.5") != .success(0))
    #expect(ModData.tick("0") != .success(0))
    #expect(ModData.tick(#""soon""#) == .failure(ModData.Failure("every is a time, as \"1s\", \"30s\" or \"5m\"")))
    #expect(ModData.tick("[1]") == .failure(ModData.Failure("every is a time, as \"1s\", \"30s\" or \"5m\"")))
}

@Test func oneLookupNamesTheCommandForTheBrokerTheFeedAndTheCheck() throws {
    let m = try PartManifest.read(Data(boardManifest.utf8))
    #expect(m.powers.entry(named: "gh pr list") == .one(0))
    #expect(m.powers.entry(named: "gh pr merge") == .one(2))
    #expect(m.powers.entry(named: "gh pr") == .several(3))
    #expect(m.powers.entry(named: "gh issue") == .none)
    #expect(m.powers.entry(named: "  ") == .none)
    #expect(m.powers.runs[0].argv.fixedStart == ["gh", "pr", "list", "--limit"])
    // Only a command that repeats on its own, ends and is no tab feeds data.
    #expect(PartPowers.dataRefusal(m.powers.runs[0]) == nil)
    #expect(PartPowers.dataRefusal(m.powers.runs[2]) == "data runs only a command with every in mod.json")
}

@Test func aDataEntryMayNotRunACommandThatOnlyAPressRuns() {
    // `gh pr merge` from data would run on showing with no press: refused. The same words in a button's
    // command.run are fine, and so is a `parse` key of the mod's own outside data (a warning at most).
    let view = """
    import { text } from "coral/primitives";
    const parser = { parse: "csv" };
    export const data = { prs: { run: "gh pr list", parse: "json" }, merge: { run: "gh pr merge" }, odd: { run: "gh pr view", parse: "xml" } };
    export function view() { return text("x"); }
    const press = { action: "command.run", args: { run: "gh pr merge" } };
    """
    let found = check(boardManifest, view)
    #expect(found.filter { $0.contains("data runs only a command with every") }.count == 2, "merge and view, both from data")
    #expect(found.contains { $0.contains("warning: powers: parse is") && $0.contains("\"csv\"") })
    #expect(found.contains { $0.contains("error: powers: parse is") && $0.contains("\"xml\"") })
}

// G2 (2026-11-15, Pull Requests): a fixed word with a space (`-H "X-Prs: mine"`) was named by the words as written
// and matched no command, so the entry was dropped at every load while the check passed the final files.
private let headerManifest = """
{ "id": "prs", "name": "PRs", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
  { "argv": ["gh", "api", "graphql", "-H", "X-Prs: mine", "-f", "query=query { viewer { login } }"], "every": "90s" },
  { "argv": ["gh", "api", "graphql", "-H", "X-Prs: review", "-f", "query=query { viewer { login } }"], "every": "90s" },
  { "argv": ["gh", "pr", "view", "--json", "title", "--", "{url:text 1..300}"] } ] } }
"""

@Test func aRunNamesAFixedWordThatHoldsASpaceAsWritten() throws {
    let powers = try PartManifest.read(Data(headerManifest.utf8)).powers
    #expect(powers.entry(named: "gh api graphql -H X-Prs: mine") == .one(0))
    #expect(powers.entry(named: "gh api graphql -H X-Prs: review -f") == .one(1))
    #expect(powers.entry(named: "gh api graphql -H") == .several(2))
    // Half a word is not a word: "X-Prs:" alone starts both.
    #expect(powers.entry(named: "gh api graphql -H X-Prs:") == .several(2))
    #expect(powers.entry(named: "gh api graphql -H X-Prs:mine") == .none)
    #expect(powers.entry(named: "gh pr view") == .one(2))
}

@Test func checkAndLoadHoldADataEntryToOneRule() throws {
    let powers = try PartManifest.read(Data("""
    { "id": "b", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
      { "argv": ["gh", "pr", "list"], "every": "60s" },
      { "argv": ["git", "status"], "every": "60s", "cwd": "tab" },
      { "argv": ["gh", "run", "view", "--log", "{id:int 1..999999999999}"], "every": "60s" },
      { "argv": ["gh", "run", "view", "--", "{id:text 1..40}"], "every": "60s" },
      { "argv": ["gh", "pr", "view", "{n:int 1..9}"] } ] } }
    """.utf8)).powers
    func dropped(_ run: ModData.Run) -> String? {
        if case .failure(let why) = ModData.entry(run, in: powers) { return why.message }
        return nil
    }
    #expect(try ModData.entry(ModData.Run(key: "prs", run: "gh pr list"), in: powers).get() == 0)
    // The `.log` and `mods check` say the same line, with what mod.json declares.
    #expect(dropped(ModData.Run(key: "a", run: "gh issue list")) == "data.a: \"gh issue list\" is not a command under powers.runs"
        + "; it declares \"gh pr list\", \"git status\", \"gh run view --log\", \"gh run view --\", \"gh pr view\"")
    #expect(dropped(ModData.Run(key: "b", run: "gh run view")) == "data.b: \"gh run view\" names 2 commands under powers.runs")
    #expect(dropped(ModData.Run(key: "c", run: "gh pr view")) == "data.c: \"gh pr view\": data runs only a command with every in mod.json")
    #expect(dropped(ModData.Run(key: "d", run: "gh pr list", scope: .granted))?.hasPrefix("data.d: \"gh pr list\" runs in every project you allow only when") == true)
    #expect(dropped(ModData.Run(key: "e", run: "git status"))?.contains("cwd \"tab\"") == true)
    #expect(dropped(ModData.Run(key: "e", run: "git status", each: .tabs)) == nil)
    #expect(dropped(ModData.Run(key: "f", run: "gh run view --log", values: ["id": "$job"]))?.contains("fills $job") == true)
    #expect(dropped(ModData.Run(key: "f", run: "gh run view --log", values: ["id": "$job"], each: .agents)) == nil)
    #expect(dropped(ModData.Run(key: "g", run: "gh run view --", values: ["id": "$job"], each: .agents)) == "data.g: $job fills only an int slot, and id is not one in \"gh run view --\"")
}

@Test func aRunThatNamesNoCommandIsFoundWithWhatTheManifestDeclares() {
    let view = """
    import { text } from "coral/primitives";
    export const data = { a: { run: "gh issue list" } };
    export function view() { return text("x"); }
    """
    let found = check(boardManifest, view)
    #expect(found.contains { $0.contains("view.js:2") && $0.contains("\"gh issue list\" is not a command under powers.runs in mod.json; it declares \"gh pr list --limit\", \"gh pr view\", \"gh pr merge\"") }, "\(found)")
}

/// The G2 Pull Requests mod as it was handed in: its two data entries name one command each, by the check's text and
/// by the rule the load holds them to.
@Test func theG2PullRequestsModsDataEntriesNameTheirCommands() throws {
    // A copy of the pull-requests mod an agent made in the G2 gallery proof run, as handed in.
    let made = try #require(Bundle.module.url(forResource: "g2-prs", withExtension: nil, subdirectory: "Fixtures"))
    let manifest = try Data(contentsOf: made.appendingPathComponent("mod.json"))
    let view = try String(contentsOf: made.appendingPathComponent("view.tsx"), encoding: .utf8)
    let powers = try PartManifest.read(manifest).powers
    for (key, run) in [("mine", "gh api graphql -H X-Prs:mine"), ("review", "gh api graphql -H X-Prs:review")] {
        #expect(view.contains("run: \"\(run)\""))
        #expect(try ModData.entry(ModData.Run(key: key, run: run, parse: .json), in: powers).get() == (key == "mine" ? 0 : 1))
    }
    let found = PartCheck(manifest: manifest, code: ["view.tsx": view]).findings().filter { $0.rule == .powers && $0.level == .error }
    #expect(found.isEmpty, "\(found.map(\.description))")
}

/// Security review, 2026-11-15: the split names are tried only when the words name nothing as written, so every run
/// that named a command before names the same one; and two words that split the same can't be declared.
@Test func splitNamesNeverChangeWhatARunNamedBefore() throws {
    func powers(_ argvs: [[String]]) throws -> PartPowers {
        let runs = argvs.map { "{ \"argv\": [" + $0.map { "\"\($0)\"" }.joined(separator: ", ") + "] }" }.joined(separator: ", ")
        return try PartManifest.read(Data("{ \"id\": \"b\", \"name\": \"B\", \"kind\": \"mod\", \"version\": \"1.0.0\", \"api\": 1, \"powers\": { \"runs\": [\(runs)] } }".utf8)).powers
    }
    #expect(try powers([["gh", "a", "b", "c"], ["gh", "a b"]]).entry(named: "gh a b") == .one(0))
    #expect(try powers([["gh", "a b"], ["gh", "a", "a b", "c"]]).entry(named: "gh a") == .one(1))
    #expect(try powers([["gh", "api", "-H", "X: m"], ["gh", "api", "-H", "X:", "m", "--paginate"]]).entry(named: "gh api -H X: m") == .one(1))
    // Two entries that split to the same words: several, and nothing runs.
    #expect(try powers([["gh", "a b", "c"], ["gh", "a", "b c"]]).entry(named: "gh a b c") == .several(2))
    // A word with spaces anywhere still declares (an indented query, a jq filter, a format).
    #expect(try powers([["gh", "api", "graphql", "-f", "query=query {   viewer { login } } "], ["git", "log", "--format=%h  %s"]]).entry(named: "git log") == .one(1))
}

@Test func twoJobEntriesAreDroppedTogetherWithOneLine() {
    let a = ModData.Run(key: "a", run: "gh run view", values: ["id": "$job"], each: .agents)
    let b = ModData.Run(key: "b", run: "gh run view", values: ["id": "$job"], each: .tabs)
    let c = ModData.Run(key: "c", run: "gh pr list")
    let both = ModData.withoutJobClash([b, c, a])
    #expect(both.runs == [c])
    #expect(both.problem == "data: a and b both fill $job: keep one")
    #expect(ModData.withoutJobClash([a, c]).runs == [a, c])
    #expect(ModData.withoutJobClash([a, c]).problem == nil)
}
