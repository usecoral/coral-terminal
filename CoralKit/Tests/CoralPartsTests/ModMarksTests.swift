import CoralKit
import Foundation
import Testing
@testable import CoralParts

// I3: what `marks(data)` and `sends(data)` hand back, read strictly. Everything in them can come from text an attacker
// writes (a PR title, a check's name, a branch, a CI log), so the cases below try to get past each rule.

private func json(_ text: String) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

@Test func aMarkIsReadWithItsFixedStatesAndNullClears() {
    let read = ModMarks.marks(json(#"""
    { "t1": { "state": "failing", "label": "#42", "tip": "PR #42 · 2 of 73 checks failing", "url": "https://github.com/o/r/pull/42" },
      "t2": null,
      "t3": { "state": "amber", "label": "#1", "tip": "x" },
      "t4": { "state": "passed", "label": "", "tip": "x" },
      "t5": "failing" }
    """#))
    #expect(read.byTab["t1"]??.state == .failing)
    #expect(read.byTab["t1"]??.url == "https://github.com/o/r/pull/42")
    #expect(read.byTab.keys.contains("t2") && read.byTab["t2"]! == nil)
    #expect(read.byTab["t3"] == nil, "no state of its own, amber included")
    #expect(read.byTab["t4"] == nil, "a label is at least one character")
    #expect(read.byTab["t5"] == nil)
    #expect(read.problems.count == 3)
}

@Test func labelsAndTipsLoseHiddenCharactersAndAreCapped() {
    // A bidi override that would reverse what follows, zero-width spaces, an escape sequence, a tag character.
    let label = "\u{202E}#42\u{200B}\u{1B}[31m\u{E0041}tail-long-enough"
    let tip = String(repeating: "x", count: 500) + "\u{2066}"
    guard case .object(var entry)? = json(#"{ "state": "running", "label": "", "tip": "" }"#) else { return #expect(Bool(false)) }
    entry["label"] = .string(label)
    entry["tip"] = .string(tip)
    let read = ModMarks.marks(.object(["t": .object(entry)]))
    let mark = read.byTab["t"] ?? nil
    #expect(mark?.label.count == ModMarks.labelLength)
    #expect(mark?.label.unicodeScalars.contains { ModMarks.isHidden($0) } == false)
    #expect(mark?.label.hasPrefix("#42[31m") == true)
    #expect(mark?.tip.count == ModMarks.tipLength)
    #expect(mark?.tip.hasSuffix("…") == true)
}

@Test func aMarkOpensOnlyAWebLink() {
    for url in ["javascript:alert(1)", "file:///etc/passwd", "x-apple.systempreferences:", "ssh://h", "//github.com/x", "mailto:a@b.c"] {
        let read = ModMarks.marks(.object(["t": .object(["state": .string("passed"), "label": .string("#1"), "tip": .string("x"),
                                                         "url": .string(url)])]))
        #expect(read.byTab["t"] == nil, "\(url)")
    }
}

@Test func aTabIdIsPlainAndThereAreAtMost64() {
    var map: [String: JSONValue] = [:]
    for i in 0..<80 { map["t\(i)"] = .null }
    map["bad\u{202E}id"] = .null
    let read = ModMarks.marks(.object(map))
    #expect(read.byTab.count <= ModMarks.maxEntries)
    #expect(read.byTab["bad\u{202E}id"] == nil)
}

@Test func anOfferIsReadFieldByField() {
    let read = ModMarks.sends(json(#"""
    { "t1": { "key": "ci:build@b0c7d60", "ciFailure": { "pr": 42, "check": "build-next / build", "step": "Run tests",
              "commit": "B0C7D60", "job": "132327244236", "log": "FAIL x\nat y" } },
      "t2": { "key": "ci:a@b0c7d60", "ciFailure": { "pr": 42, "check": "a", "commit": "b0c7d60", "job": 132327244236, "log": null } },
      "t3": { "key": "ci:a@b0c7d60", "ciFailure": { "pr": 42, "check": "a", "commit": "b0c7d60", "log": null } },
      "t4": { "key": "k", "ciFailure": { "pr": 42, "check": "a", "commit": "$(rm -rf ~)", "log": "" } },
      "t5": { "key": "k", "ciFailure": { "pr": -1, "check": "a", "commit": "b0c7d60", "log": "" } },
      "t6": { "key": "k", "ciFailure": { "pr": 1, "check": "a", "commit": "b0c7d60", "log": "", "text": "free words" } },
      "t7": { "key": "k", "ciFailure": { "pr": 1, "check": "a", "commit": "b0c7d60", "job": "1 --log", "log": "" } } }
    """#))
    let first = read.byTab["t1"]??.ciFailure
    #expect(first?.commit == "b0c7d60")
    #expect(first?.job == "132327244236")
    #expect(read.byTab["t2"]??.ciFailure.job == "132327244236")
    #expect(read.byTab["t2"]??.ciFailure.log == nil, "no log yet: Coral fetches it")
    #expect(read.byTab["t3"] == nil, "no log and no job: nothing to fetch it with")
    for tab in ["t4", "t5", "t6", "t7"] { #expect(read.byTab[tab] == nil, "\(tab)") }
    #expect(read.problems.count == 5)
}

@Test func aKeyIsPlainAndAtMost256Bytes() {
    for key in [String(repeating: "k", count: 257), "", "  ", "ci:\u{200B}x", "ci:\u{1B}x"] {
        let read = ModMarks.sends(.object(["t": .object(["key": .string(key), "ciFailure": .object([
            "pr": .number(1), "check": .string("a"), "commit": .string("b0c7d60"), "log": .string("")])])]))
        #expect(read.byTab["t"] == nil, "\(key.debugDescription)")
    }
}

@Test func aLogKeepsItsLast8KBWithoutHiddenCharacters() {
    let head = "TOP SECRET START\n" + String(repeating: "noise line\n", count: 2_000)
    let tail = "\u{1B}[31mFAIL\u{1B}[0m test/search.test.ts \u{202E}\u{200B}\r\nexpected 1\rgot 2\n"
    let log = ModMarks.log(head + tail)
    #expect(log.utf8.count <= ModMarks.logBytes)
    #expect(!log.contains("TOP SECRET START"))
    #expect(log.hasSuffix("[31mFAIL[0m test/search.test.ts \nexpected 1\ngot 2\n"))
    #expect(!log.unicodeScalars.contains { $0 != "\n" && $0 != "\t" && ModMarks.isHidden($0) })
    // Cut on a line's start, never inside a character.
    let wide = ModMarks.log(String(repeating: "שלום עולם\n", count: 2_000))
    #expect(wide.hasPrefix("שלום"))
}

@Test func jobIsFilledOnlyForAnEntryThatRunsPerTab() {
    #expect(ModData.tabWords.contains("$job"))
    let read = ModData.read(#"{ "log": { "run": "gh run view --job", "parse": "text", "keep": "tail", "values": { "job": "$job" } } }"#)
    #expect(read.runs.isEmpty)
    #expect(read.problems.contains { $0.contains("$job") })
    let each = ModData.read(#"{ "log": { "run": "gh run view --job", "parse": "text", "keep": "tail", "values": { "job": "$job" }, "each": "agents" } }"#)
    #expect(each.runs.first?.keepTail == true)
}

@Test func theGuideNamesMarksAndSendsAndTheirTypes() {
    let types = PartGuide.marksTypes
    #expect(types.contains("interface Mark"))
    #expect(types.contains("interface SendOffer"))
    #expect(PartGuide.sections.contains { $0.types == types })
    #expect(!PartGuide.marksMarkdown.contains("\u{2014}"))
}
