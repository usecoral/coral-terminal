import CoralKit
import Foundation
import Testing
@testable import CoralParts

/// K14 (docs/39 section 18): asking the person's own agent needs `agents: ["ask"]`, whether `ask` is imported by name
/// or called through `import * as host`.
@Suite struct PartCheckAskTests {
    private func manifest(_ agents: String?) -> String {
        let powers = agents.map { #", "powers": { "agents": \#($0) }"# } ?? ""
        return #"{ "id": "namer", "name": "Namer", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["pane"]\#(powers) }"#
    }

    private func messages(_ agents: String?, _ view: String) -> [String] {
        PartCheck(manifest: Data(manifest(agents).utf8), code: ["view.js": view]).findings().map(\.message)
    }

    @Test func askingNeedsAskUnderAgents() {
        let named = """
        import { stack, text } from "coral/primitives";
        import { ask } from "coral/host";
        export function onEvent(name, payload, state) {
          if (name === "go") ask("Name this tab: " + payload.text, { onResult: "named" });
          return state;
        }
        export function view() { return stack({}, text("Hi")); }
        """
        #expect(messages(nil, named).contains { $0.hasPrefix("ask needs \"ask\" under powers.agents") })
        #expect(messages(#"["send"]"#, named).contains { $0.hasPrefix("ask needs \"ask\" under powers.agents") })
        #expect(messages(#"["ask"]"#, named).isEmpty)
        let spaced = """
        import { stack, text } from "coral/primitives";
        import * as host from "coral/host";
        export function onEvent(name, payload, state) { host.ask("Hi", { onResult: "a" }); return state; }
        export function view() { return stack({}, text("Hi")); }
        """
        #expect(messages(nil, spaced).contains { $0.hasPrefix("ask needs \"ask\" under powers.agents") })
        #expect(messages(#"["ask"]"#, spaced).isEmpty)
    }

    @Test func aFunctionOfTheModsOwnNamedAskNeedsNothingAndAnUnusedAskIsSaid() {
        let own = """
        import { stack, text } from "coral/primitives";
        function ask(q) { return q + "?"; }
        export function view() { return stack({}, text(ask("why"))); }
        """
        #expect(messages(nil, own).isEmpty)
        #expect(messages(#"["ask"]"#, own) == ["agents ask is declared and never used"])
    }

    @Test func askIsAKnownAgentsPowerAndTheGuideSaysHowToUseIt() throws {
        let read = try PartManifest.read(Data(manifest(#"["ask"]"#).utf8))
        #expect(!read.issues().contains { $0.message.contains("agents") })
        #expect(read.powers.asksConsent)
        #expect(PartGuide.askMarkdown.contains("`\"agents\": [\"ask\"]`"))
        #expect(PartGuide.askTypes.contains("export function ask(prompt: string"))
        #expect(!PartGuide.askMarkdown.contains("\u{2014}"))
    }
}
