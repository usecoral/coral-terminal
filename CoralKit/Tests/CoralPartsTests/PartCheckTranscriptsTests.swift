import CoralKit
import Foundation
import Testing
@testable import CoralParts

/// K8 (docs/39 section 14): reading the project's agents' conversations needs `reads: ["transcripts"]`, their token use
/// `["usage"]` (or `transcripts`), whether through a data entry or `coral/host`.
@Suite struct PartCheckTranscriptsTests {
    private func manifest(_ reads: String?) -> String {
        let powers = reads.map { #", "powers": { "reads": \#($0) }"# } ?? ""
        return #"{ "id": "talk", "name": "Talk", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["pane"]\#(powers) }"#
    }

    private func messages(_ reads: String?, _ view: String) -> [String] {
        PartCheck(manifest: Data(manifest(reads).utf8), code: ["view.js": view]).findings().map(\.message)
    }

    private let entries = """
    import { stack, text } from "coral/primitives";
    export const data = { t: { transcript: "agents", entries: 10 }, u: { usage: "open", every: "30s" } };
    export function view({ t, u }) { return stack({}, text(JSON.stringify([t, u]))); }
    """

    @Test func aTranscriptEntryNeedsTranscriptsAndAUsageEntryUsage() {
        let none = messages(nil, entries)
        #expect(none.contains { $0.hasPrefix("a transcript entry needs \"transcripts\" under powers.reads") })
        #expect(none.contains { $0.hasPrefix("a usage entry needs \"usage\" under powers.reads") })
        let usage = messages(#"["usage"]"#, entries)
        #expect(usage.contains { $0.hasPrefix("a transcript entry needs") })
        #expect(!usage.contains { $0.hasPrefix("a usage entry needs") })
        #expect(messages(#"["transcripts"]"#, entries).isEmpty, "the conversations cover their token use")
    }

    @Test func listingReadingAndSearchingSessionsNeedTranscripts() {
        let view = """
        import { stack, text } from "coral/primitives";
        import { listSessions, searchSessions } from "coral/host";
        import * as host from "coral/host";
        export function onEvent(name, payload, state) {
          if (name === "tick") listSessions({ onResult: "listed" });
          if (name === "find") searchSessions("flaky", { onResult: "found" });
          if (name === "open") host.readSession(payload.id, { onResult: "read" });
          return state;
        }
        export function view() { return stack({}, text("Hi")); }
        """
        let none = messages(#"["usage"]"#, view)
        for name in ["listSessions", "searchSessions", "readSession"] {
            #expect(none.contains { $0.hasPrefix("\(name) needs \"transcripts\" under powers.reads") }, "\(name)")
        }
        #expect(messages(#"["transcripts"]"#, view).isEmpty)
    }

    @Test func aFunctionOfTheModsOwnNamedSoNeedsNothing() {
        let view = """
        import { stack, text } from "coral/primitives";
        function listSessions(rows) { return rows; }
        export function view() { return stack({}, text(String(listSessions([]).length))); }
        """
        #expect(messages(nil, view).isEmpty)
    }

    @Test func usageIsAReadAModMayDeclare() {
        let view = "import { stack, text } from \"coral/primitives\";\nexport const data = { u: { usage: \"agents\" } };\nexport function view() { return stack({}, text(\"Hi\")); }"
        #expect(!messages(#"["usage"]"#, view).contains { $0.contains("is not something a mod can read") })
        #expect(messages(#"["usage"]"#, "import { stack, text } from \"coral/primitives\";\nexport function view() { return stack({}, text(\"Hi\")); }")
            .contains { $0 == "reads usage is declared and never used" })
        let read = ModData.read(#"{ "t": { "transcript": "agents" }, "u": { "usage": "open" } }"#)
        #expect(read.others.map(\.kind) == ["transcript", "usage"])
    }
}
