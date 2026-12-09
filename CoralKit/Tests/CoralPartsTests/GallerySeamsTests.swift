import CoralKit
import Foundation
import Testing
@testable import CoralParts

// Lane 0 · Seams (docs/39 section 10.2): what the manifest, the data export, the check and the guide know before the
// gallery lanes land. Behavior comes with each lane; these hold the shapes they build on.

private func manifest(_ powers: String) throws -> PartManifest {
    try PartManifest.read(Data(#"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
}

private func messages(_ powers: String) throws -> [String] { try manifest(powers).issues().map(\.description) }

private let seamsHost = PartGuide.Host(folder: "/tmp/Config", show: "Open it from the menu.", command: "/tmp/coral-terminal",
                                       callMs: 50, loadMs: 500, memoryMB: 32, files: 64, sourceKB: 512, stateKB: 256, pictures: 32,
                                       pictureMB: 2)

@Suite struct GallerySeamsTests {
    // MARK: mod.json

    @Test func theNewPowersAreReadAndChecked() throws {
        #expect(try messages(#"{ "reads": ["workspace", "screens", "files", "files:docs/**", "files:src/*.ts"] }"#).isEmpty)
        #expect(try messages(#"{ "writes": ["files", "files:notes/**"], "opens": ["files", "links"] }"#).isEmpty)
        #expect(try messages(#"{ "opens": ["web"] }"#) == [#"error: opens: "web" is not something a mod can open"#])
        // A glob stays inside the project, in plain characters, and never names a secret or git's own folder.
        for glob in ["../x", "/etc/*", "docs/../..", ".env", "src/.git/**", "a//b", "", "a b", "~/x", String(repeating: "a", count: 201)] {
            #expect(try messages(#"{ "reads": ["files:\#(glob)"] }"#).count == 1, "\(glob)")
            #expect(try messages(#"{ "writes": ["files:\#(glob)"] }"#).count == 1, "\(glob)")
        }
        // A hidden folder is reached only when written out in full (Lane E's review).
        #expect(try messages(#"{ "reads": ["files:.storybook/**"] }"#).isEmpty)
        #expect(try messages(#"{ "reads": ["files:.*/**"] }"#).count == 1)
        #expect(try messages(#"{ "reads": ["filesx"] }"#) == [#"error: reads: "filesx" is not something a mod can read"#])
        #expect(try messages(#"{ "writes": ["notes"] }"#) == [#"error: writes: "notes" is not something a mod can write"#])
    }

    @Test func cwdTabIsForARunThatEndsInTheBackground() throws {
        let ok = #"{ "runs": [{ "argv": ["gh", "pr", "view", "{b:branch}"], "every": "60s", "cwd": "tab" }] }"#
        #expect(try messages(ok).isEmpty)
        #expect(try manifest(ok).powers.runs[0].cwd == "tab")
        #expect(try messages(#"{ "runs": [{ "argv": ["npm", "run", "dev"], "mode": "job", "cwd": "tab" }] }"#)
            == [#"error: npm: cwd "tab" is for a run that ends, in the background"#])
        #expect(try messages(#"{ "runs": [{ "argv": ["gh"], "cwd": "~" }] }"#) == [#"error: gh: cwd is "project" or "tab""#])
    }

    @Test func readingProjectsAndTabsAloneAsksNothing() throws {
        #expect(try manifest(#"{ "reads": ["workspace"] }"#).powers.asksConsent == false)
        #expect(try manifest(#"{ "reads": ["workspace"] }"#).powers.isEmpty == false)
        #expect(try manifest(#"{ "reads": ["workspace", "git"] }"#).powers.asksConsent)
        #expect(try manifest(#"{ "opens": ["links"] }"#).powers.asksConsent)
        #expect(PartPowers().asksConsent == false)
        #expect(PartPowers.filesGlob("files") == .some(nil))
        #expect(PartPowers.filesGlob("files:docs/**") == .some("docs/**"))
        #expect(PartPowers.filesGlob("git") == nil)
    }

    // MARK: data

    @Test func theProvidedKeysAreCoralsOwn() {
        #expect(ModData.providedKeys == ["size", "here", "stored", "shared", "channels", "workspace", "focus", "app"])
        // A run entry from before keeps its name and is told why Coral's value won't reach it; a new kind can't take one.
        let read = ModData.read(#"{ "workspace": { "run": "gh pr list" }, "stored": { "file": "a.md" } }"#)
        #expect(read.runs.map(\.key) == ["workspace"])
        #expect(read.others.isEmpty)
        #expect(read.problems == ["data.stored: stored is Coral's own; name it something else",
                                  "data.workspace: Coral fills workspace for a mod that asks for it; this entry keeps the name, so Coral's workspace never reaches this mod. Rename it (workspaceData) to get both"])
    }

    @Test func theLanesEntriesAreReadForTheirFeeds() throws {
        let read = ModData.read(#"""
        { "readme": { "file": "README.md", "parse": "text" }, "docs": { "list": "docs/*.md" }, "src": { "watch": "src/" },
          "screens": { "screen": "agents", "lines": 40, "every": "2s" }, "ws": { "subscribe": "workspace" }, "x": { "nothing": 1 } }
        """#)
        #expect(read.others.map(\.key) == ["docs", "readme", "screens", "src"])
        #expect(read.others.map(\.kind) == ["list", "file", "screen", "watch"])
        #expect(read.others.first { $0.key == "screens" }?.fields["lines"] == .number(40))
        #expect(read.subscribes == ["ws": "workspace"])
        #expect(read.problems == ["data.x has no run, subscribe, file, list, watch, screen, fetch, transcript or usage"])
    }

    // MARK: The check

    private func findings(_ powers: String?, view: String) -> [String] {
        let powersLine = powers.map { #", "powers": \#($0)"# } ?? ""
        let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1\#(powersLine) }"#
        return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().filter { $0.level == .error }.map(\.message)
    }

    @Test func theCheckKnowsTheLanesEntries() {
        func view(_ data: String) -> String {
            """
            import { text } from "coral/primitives";
            import { run, localStorage } from "coral/host";
            export const data = {
              \(data)
            };
            export function view() { return text("hi"); }
            """
        }
        // Projects and tabs: free, and declared.
        #expect(findings(nil, view: view(#"ws: { subscribe: "workspace" }"#)) == [#"reading workspace needs "workspace" under powers.reads in mod.json"#])
        #expect(findings(#"{ "reads": ["workspace"] }"#, view: view(#"ws: { subscribe: "workspace" }"#)).isEmpty)
        #expect(findings(nil, view: view(#"f: { subscribe: "focus" }, a: { subscribe: "app" }"#)).isEmpty)
        // Screens.
        #expect(findings(nil, view: view(#"s: { screen: "agents", lines: 40 }"#)) == [#"a screen entry needs "screens" under powers.reads in mod.json"#])
        #expect(findings(#"{ "reads": ["screens"] }"#, view: view(#"s: { screen: "agents" }"#)).isEmpty)
        // A project's files; the mod's own data folder needs nothing.
        for entry in [#"r: { file: "README.md" }"#, #"l: { list: "docs/*.md" }"#, #"w: { watch: "src/" }"#] {
            #expect(findings(nil, view: view(entry)).count == 1, "\(entry)")
            #expect(findings(#"{ "reads": ["files"] }"#, view: view(entry)).isEmpty, "\(entry)")
            #expect(findings(#"{ "reads": ["files:docs/**"] }"#, view: view(entry)).isEmpty, "\(entry)")
        }
        #expect(findings(nil, view: view(#"n: { file: "notes.json", in: "data", parse: "json" }"#)).isEmpty)
        // coral/host is one of Coral's modules.
        #expect(findings(nil, view: view(#"x: { subscribe: "agents" }"#)).isEmpty)
    }

    @Test func aNarrowedFileGrantIsNotCalledUnused() {
        let view = """
        import { text } from "coral/primitives";
        export const data = { r: { file: "docs/a.md" } };
        export function view() { return text("hi"); }
        """
        let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["files:docs/**"] } }"#
        #expect(PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().isEmpty)
    }

    @Test func linksAndNarrowedGrantsAreNotCalledUnusedTwice() {
        let view = """
        import { text } from "coral/primitives";
        export function view() { return text("hi"); }
        """
        func warnings(_ powers: String) -> [String] {
            let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#
            return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.message)
        }
        #expect(warnings(#"{ "opens": ["links"] }"#).isEmpty)
        #expect(warnings(#"{ "opens": ["files"] }"#) == ["opens files is declared and never used"])
        #expect(warnings(#"{ "reads": ["files:a/*", "files:b/*"] }"#) == ["reads files is declared and never used"])
    }

    /// K9: a view that calls `notify(…)` uses `"notify": true`; a method of its own named so (`x.notify(…)`) doesn't.
    @Test func aNotifyCallUsesTheNotifyPower() {
        func warnings(_ body: String) -> [String] {
            let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "notify": true } }"#
            let view = """
            import { text } from "coral/primitives";
            import { notify } from "coral/host";
            export function onEvent(name) { \(body) }
            export function view() { return text("hi"); }
            """
            return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.message)
        }
        #expect(warnings(#"if (name === "tick") notify({ title: "CI failed" });"#).isEmpty)
        #expect(warnings(#"cx.notify({ title: "x" });"#) == ["notify is declared and never used"])
        #expect(warnings(#"const s = "notify(";"#) == ["notify is declared and never used"], "a string is no call")
        #expect(warnings(#"} function notify(x) { return x; } function g() { notify(1);"#) == ["notify is declared and never used"],
                "a function of its own named notify")
    }

    /// K7 (G2, md-preview): `writeFile`, `readFile` and `watchFolder` in the project use `writes` and `reads: files`; in
    /// the mod's own data folder or a picked one they need neither, so the grant stays unused.
    @Test func aFileCallInTheProjectUsesItsPower() {
        func warnings(_ powers: String, _ body: String, imports: String = #"import { readFile, writeFile, watchFolder } from "coral/host";"#) -> [String] {
            let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#
            let view = """
            import { text } from "coral/primitives";
            \(imports)
            export function onEvent(name, payload, s) { \(body) }
            export function view() { return text("hi"); }
            """
            return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.message)
        }
        let writes = #"{ "writes": ["files:**/*.md"] }"#, reads = #"{ "reads": ["files"] }"#
        #expect(warnings(writes, #"writeFile(s.file, s.draft, { in: "project", expected: s.text, onResult: "saved" });"#).isEmpty)
        #expect(warnings(writes, #"writeFile("a.md", s.draft);"#).isEmpty, "the project is the default place")
        #expect(warnings(writes, #"writeFile("a.md", s.draft, { in: s.place });"#).isEmpty, "a place worked out in code may be the project")
        #expect(warnings(writes, #"host.writeFile("a.md", s.draft);"#, imports: #"import * as host from "coral/host";"#).isEmpty)
        #expect(warnings(writes, #"writeFile("note.txt", s.draft, { in: "data" });"#) == ["writes files is declared and never used"])
        #expect(warnings(writes, #"cx.writeFile("a.md", s.draft);"#) == ["writes files is declared and never used"], "another object's method")
        #expect(warnings(reads, #"readFile("a.md", { onResult: "read" });"#).isEmpty)
        #expect(warnings(reads, #"watchFolder("src/", { in: "picked:" + s.id, onChange: "changed" });"#) == ["reads files is declared and never used"],
                "a picked folder, its id added in code")
        #expect(warnings(reads, #"watchFolder("src/", { in: "picked:abc", onChange: "changed" });"#) == ["reads files is declared and never used"])
        #expect(warnings(reads, #"writeFile("a.md", s.draft);"#) == ["reads files is declared and never used"], "a write isn't a read")
        #expect(warnings(reads, "watchFolder(\"src/\", { in: `picked:${s.id}`, onChange: \"changed\" });") == ["reads files is declared and never used"],
                "a template's place is told by its start")
        #expect(warnings(reads, "readFile(\"a.md\", { in: `${s.place}` });").isEmpty, "a template worked out whole may be the project")
        #expect(warnings(reads, #"readFile("a.md", { in: "" });"#).isEmpty, "the same place rule as a data entry")
        #expect(warnings("{}", #"writeFile("a.md", s.draft);"#).isEmpty, "only counted as used: no new error")
        // Only coral/host's own: not a function of the file's own named so, nor a name never imported from it.
        #expect(warnings(writes, #"} function writeFile(p, t) { return p; } function g(s) { writeFile("a.md", s.draft);"#,
                         imports: "") == ["writes files is declared and never used"])
        #expect(warnings(writes, #"writeFile("a.md", s.draft);"#, imports: #"import { writeFile } from "./files";"#)
                .contains("writes files is declared and never used"), "imported from another module")
        #expect(warnings(writes, #"} const writeFile = (p, t) => p; function g(s) { writeFile("a.md", s.draft);"#)
                == ["writes files is declared and never used"], "imported, then shadowed by its own")
    }

    @Test func aNamespacedNotifyCallUsesTheNotifyPower() {
        let manifest = #"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "notify": true } }"#
        let view = """
        import { text } from "coral/primitives";
        import * as host from "coral/host";
        export function onEvent(name) { host.notify({ title: "CI failed" }); }
        export function view() { return text("hi"); }
        """
        #expect(PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().isEmpty)
    }

    @Test func theTypesDeclareCoralHost() {
        let types = PartGuide.types()
        #expect(types.contains("declare module \"coral/host\" {"))
        #expect(types.contains("export function run(name: string"))
        #expect(types.contains("declare var localStorage: Coral.Storage;"))
        #expect(types.contains("type OnEvent<S = unknown> = (name: string, payload: unknown, state: S, data:"))
    }

    // MARK: The guide (docs/39 section 9) and its extension point

    @Test func aRecipeIsTheWholeAsk() {
        let guide = PartGuide.agentsMarkdown(seamsHost)
        let skill = PartGuide.skill(folder: seamsHost.folder, command: seamsHost.command)
        #expect(guide.contains("Make only what was asked. Leave every other folder here as it is.\n\n" + PartGuide.recipeLine))
        #expect(guide.contains("never leaving one out in silence"))
        #expect(!guide.contains("Keep changes small"))
        #expect(guide.contains("There is no undo for your edits yet. When you change a mod that already works, change what was asked and leave the rest as it is."))
        #expect(skill.contains("Leave every other folder there as it is. **A recipe or a picture is the whole ask.**"))
    }

    @Test func theGuideSaysOnEventGetsData() {
        #expect(PartGuide.agentsMarkdown(seamsHost).contains("`onEvent(name, payload, state, data)` returns the next state."))
    }

    /// Lane C (K4): the guide says how to keep, share and publish, with each limit, and the types name what view() reads.
    @Test func theGuideSaysHowStateIsKeptAndShared() {
        let guide = PartGuide.agentsMarkdown(seamsHost)
        #expect(guide.contains("## Kept and shared state"))
        for words in ["localStorage.setItem(key, value)", "64 KB a value, 1 MB a mod", "data.shared[key]", "256 KB a mod",
                      "data.channels[\"pr-board/selected\"]", "10 a second, the latest wins", "give each block an `id`", "amber line on the card",
                      "never keep a secret there", "in the same project", "16 channels each way"] {
            #expect(guide.contains(words), "\(words)")
        }
        #expect(!guide.contains("keeps nothing yet"))
        let types = PartGuide.types()
        #expect(types.contains("stored?: Record<string, string>;"))
        #expect(types.contains("shared?: Record<string, unknown>;"))
        #expect(types.contains("channels?: Record<string, unknown>;"))
    }

    /// A channel is `<publisher id>/<name>`, only its publisher may publish on it, and 16 at most each way.
    @Test func aChannelIsItsPublishers() throws {
        func issues(_ id: String, _ channels: String) throws -> [String] {
            let json = #"{ "id": "\#(id)", "name": "C", "kind": "mod", "version": "1.0.0", "api": 1, "channels": \#(channels) }"#
            return try PartManifest.read(Data(json.utf8)).issues().map(\.message)
        }
        #expect(try issues("pr-board", #"{ "publish": ["pr-board/selected", "pr-board/pr.selected"], "subscribe": ["agents/picked", "you/map/camera.moved"] }"#).isEmpty)
        #expect(try issues("pr-board", #"{ "publish": ["agents/picked"] }"#) == [#""agents/picked" is another mod's channel: publish on pr-board/<name>"#])
        for bad in ["pr.selected", "pr-board/", "/selected", "Pr-board/selected", "pr-board/sel ected", "a/b/c/d"] {
            #expect(try issues("pr-board", #"{ "subscribe": ["\#(bad)"] }"#).first?.contains("is not a channel name") == true, "\(bad)")
        }
        let many = (0...16).map { #""pr-board/c\#($0)""# }.joined(separator: ", ")
        #expect(try issues("pr-board", #"{ "publish": [\#(many)] }"#) == ["at most 16 channels to publish and 16 to subscribe to"])
        #expect(PartManifest.channelOwner("you/map/camera.moved") == "you/map")
        #expect(PartManifest.channelName("you/map/camera.moved") == "camera.moved")
    }

    @Test func eachLaneSaysWhatIsNotServedYet() {
        let guide = PartGuide.agentsMarkdown(seamsHost)
        // Six gallery lanes, K9's notices, I3's marks and sends, K10's starts, K10+'s sends, K11's network, K8's conversations,
        // K12a's machines, K14's asks and SW2's working words.
        #expect(PartGuide.sections.count == 15)
        // A lane that landed has a section of its own instead (Lane E: files); the others say what isn't served.
        for section in PartGuide.sections {
            // A lane that landed says what it serves instead (its own part of the guide); the others say what isn't.
            guard let notYet = section.notYet else {
                #expect(!section.markdown(seamsHost).isEmpty, "a lane that landed has its own part")
                continue
            }
            #expect(guide.contains("- " + notYet(seamsHost) + "\n"))
            #expect(section.markdown(seamsHost).isEmpty && section.types.isEmpty, "nothing of a lane's own until it lands")
        }
        // Lane B (K3) landed too: Coral's actions have their own section, and run and copy are no longer refused.
        #expect(guide.contains("## Coral's actions"))
        #expect(!PartGuide.hostNotYet.contains("`run`") && !PartGuide.hostNotYet.contains("`copy`"))
        // K9 landed: notices, sounds and a badge have their section, and the guide no longer says notifying waits.
        #expect(guide.contains("## Notices and sounds"))
        #expect(guide.contains("`notify({ title, body?, level?, timeout?, onClick?, action? })`"))
        #expect(!guide.contains("notifying are not served"))
        #expect(PartGuide.types().contains("export function notify("))
        // Lane C (K4) landed: kept and shared state is served, so its names are no longer refused.
        #expect(PartGuide.stateSection.notYet == nil)
        #expect(!PartGuide.hostNotYet.contains("`setShared`") && !PartGuide.hostNotYet.contains("`localStorage.setItem`"))
        // Lane E (K7) landed: files have their own section, and its names are no longer refused.
        #expect(guide.contains("## Files"))
        #expect(!PartGuide.hostNotYet.contains("`readFile`") && !PartGuide.hostNotYet.contains("`pickFolder`"))
        // Lane D (K5) landed: key commands have their own section, with the command event's type.
        #expect(PartGuide.keysSection.notYet == nil)
        #expect(guide.contains("## Key commands") && guide.contains(#"onEvent("command", { name: "immersive" }"#))
        #expect(PartGuide.types().contains("interface CommandEvent"))
        // Lane A (K2) landed: projects and tabs are served, so its line is gone.
        #expect(PartGuide.workspaceSection.notYet == nil)
        #expect(!guide.contains("are not served yet, nor are `size` and `here`"))
    }
}
