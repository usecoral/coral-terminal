import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// K5 · key commands (docs/39 section 5.4 and the review round): the suggestion and its refusals (typing keys too),
/// `keys.json` over the suggestion, keys that never bind, the window a key goes to and none while a card is up, the ⌘K
/// row, a command's layout list, `admit` at reply time, claims that lapse, caps, the way home, removal, lookalikes. Every
/// test has its own registry with stand-in sources, and its own in-memory settings: nothing reads the person's
/// `keys.json`, their database or their mods.
@MainActor
final class ModKeyCommandsTests: XCTestCase {
    private var manifests: [String: PartManifest] = [:]
    private var personal: [String: String] = [:]
    private var shortcuts: [String: KeyCombo] = [:]
    private var sent: [String] = []
    private var logged: [String] = []
    private var held: [String: String] = [:]
    private var seen: [String: Date] = [:]
    private var clock = Date(timeIntervalSince1970: 2_000_000_000)
    private var shownIn: [String: AnyHashable] = [:]
    private var commands: ModKeyCommands!

    override func setUp() async throws {
        manifests = [:]
        personal = [:]
        shortcuts = [:]
        sent = []
        logged = []
        held = [:]
        seen = [:]
        shownIn = [:]
        commands = makeCommands()
    }

    override func tearDown() async throws {
        CommandList.unregister("test-mods")
        CommandList.sendCommand = { PartsManager.shared.sendCommand($0, of: $1) }
    }

    private func makeCommands() -> ModKeyCommands {
        let made = ModKeyCommands(
            mods: { [unowned self] in manifests.keys.sorted().map { ($0, manifests[$0]) } },
            personal: { [unowned self] in personal },
            shortcuts: { [unowned self] in shortcuts },
            send: { [unowned self] name, mod, window in sent.append("\(mod) \(name) \(window.map { "\($0)" } ?? "-")") },
            log: { [unowned self] mod, line in logged.append("\(mod): \(line)") })
        made.loadHeld = { [unowned self] in held }
        made.saveHeld = { [unowned self] in held = $0 }
        made.loadSeen = { [unowned self] in seen }
        made.saveSeen = { [unowned self] in seen = $0 }
        made.now = { [unowned self] in clock }
        made.ready = { [unowned self] mod, window in shownIn[mod] == nil || shownIn[mod] == window }
        return made
    }

    private func mod(_ id: String, _ name: String, keys: [String: (String, String?)]) throws {
        let entries = keys.map { key, value in
            #""\#(key)": { "title": "\#(value.0)"\#(value.1.map { #", "suggested": "\#($0)""# } ?? "") }"#
        }.joined(separator: ", ")
        manifests[id] = try PartManifest.read(Data(#"""
        { "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1, "keys": { \#(entries) } }
        """#.utf8))
    }

    /// The rows, worked out again from the sources as they are now.
    private func rows() -> [ModKeyCommands.Row] {
        commands.refresh()
        return commands.rows
    }
    private func row(_ id: String) -> ModKeyCommands.Row? { rows().first { $0.command.id == id } }
    private func keys(_ text: String) -> KeyCombo {
        guard case .keys(let combo) = KeysFile.modKeys(text) else { fatalError(text) }
        return combo
    }
    private func take(_ text: String, held: Bool = false, gate: ModKeyCommands.Gate = .init(), window: String = "w1") -> ModKeyCommands.Outcome {
        commands.take(keys(text), held: held, gate: gate, window: AnyHashable(window))
    }

    // MARK: The suggestion

    /// A free suggestion applies; a reserved one, one of Coral's, another mod's and a plain ⌃ letter don't, each with
    /// its note on the row and once in the mod's `.log`; the first keeps it across launches.
    func testTheSuggestionAppliesOnlyWhenFree() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i"), "quit": ("Leave", "cmd+q"),
                                                          "layouts": ("Layouts", "ctrl+shift+l"), "redo": ("Again", "ctrl+r")])
        try mod("orrery", "Orrery", keys: ["immersive": ("Fly in", "ctrl+opt+i")])
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+i"))
        XCTAssertEqual(row("codecraft.immersive")?.source, .suggested)
        XCTAssertEqual(row("codecraft.quit")?.note, "Quit keeps ⌘Q.")
        XCTAssertEqual(row("codecraft.layouts")?.note, "⌃⇧L is Coral's Choose a layout.")
        XCTAssertEqual(row("codecraft.redo")?.note, "⌃R goes to the program in the tab.")
        XCTAssertNil(row("orrery.immersive")?.keys, "the first keeps it")
        XCTAssertEqual(row("orrery.immersive")?.note, "World of Codecraft has ⌃⌥I.")
        for id in ["codecraft.quit", "codecraft.layouts", "codecraft.redo"] { XCTAssertNil(row(id)?.keys, id) }
        _ = rows()
        XCTAssertEqual(logged.filter { $0.hasPrefix("orrery:") }.count, 1, "said once")
        XCTAssertEqual(logged.filter { $0.contains("cmd+q didn't apply") }.count, 1)
        // The first keeps it across launches: a new registry over the same kept holders, with another mod read first.
        XCTAssertEqual(held["ctrl+opt+i"], "codecraft.immersive")
        try mod("aardvark", "Aardvark", keys: ["immersive": ("Fly in", "ctrl+opt+i")])
        commands = makeCommands()
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+i"))
        XCTAssertNil(row("aardvark.immersive")?.keys)
    }

    /// A suggestion never takes a typing key: a ⌃ key alone, an ⌥ key, an editing key with ⌘ or ⌥, the terminal's own
    /// keys, macOS's. The person may give one on purpose, with a note saying whose it was.
    func testASuggestionNeverTakesATypingKey() throws {
        let typing = ["cmd+left", "opt+shift+up", "cmd+shift+right", "opt+delete", "ctrl+[", "ctrl+space", "ctrl+/", "opt+j", "opt+shift+5",
                      "cmd+=", "cmd+-", "opt+cmd+left", "cmd+shift+p", "opt+cmd+h", "ctrl+cmd+space", "cmd+shift+/", "cmd+`", "cmd+3"]
        for text in typing { XCTAssertNotNil(ModKeyCommands.typingKeys(keys(text)) ?? ModKeyCommands.reserved(keys(text)), text) }
        for text in ["ctrl+opt+i", "opt+cmd+y", "ctrl+opt+shift+k"] { XCTAssertNil(ModKeyCommands.typingKeys(keys(text)), text) }
        try mod("codecraft", "World of Codecraft", keys: ["a": ("Palette", "cmd+shift+p"), "b": ("Rewind", "cmd+left"), "c": ("Help", "cmd+shift+/"),
                                                          "d": ("Mine", nil)])
        XCTAssertEqual(row("codecraft.a")?.note, "⇧⌘P is one of the terminal's keys.")
        XCTAssertEqual(row("codecraft.b")?.note, "⌘← edits text.")
        XCTAssertEqual(row("codecraft.c")?.note, "⇧⌘/ is macOS's Help.")
        personal = ["codecraft.d": "cmd+shift+p"]
        XCTAssertEqual(row("codecraft.d")?.keys, keys("cmd+shift+p"))
        XCTAssertEqual(row("codecraft.d")?.note, "Takes ⇧⌘P from the terminal.")
        // ⌘ with an arrow, and ⌥ keys, go to a field being typed in.
        personal = ["codecraft.d": "cmd+left"]
        _ = rows()
        XCTAssertEqual(take("cmd+left", gate: .init(typing: true)), .notBound)
        XCTAssertEqual(take("cmd+left"), .sent(mod: "codecraft", name: "d"))
    }

    /// The person's word in `keys.json` beats the suggestion; `""` takes the keys away; another mod's keys may be taken
    /// on purpose. Coral's own keys stay Coral's.
    func testKeysJSONBeatsTheSuggestion() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i"), "map": ("Minimap", "ctrl+opt+m")])
        try mod("orrery", "Orrery", keys: ["next": ("Next planet", "ctrl+opt+j"), "zoom": ("Zoom out", nil)])
        personal = ["codecraft.immersive": "ctrl+opt+u", "codecraft.map": "", "orrery.zoom": "ctrl+opt+j", "orrery.next": "ctrl+r"]
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+u"))
        XCTAssertEqual(row("codecraft.immersive")?.source, .person)
        XCTAssertNil(row("codecraft.map")?.keys, "the person said none")
        XCTAssertEqual(row("orrery.zoom")?.keys, keys("ctrl+opt+j"), "another mod's suggestion, on purpose")
        XCTAssertEqual(row("orrery.next")?.keys, keys("ctrl+r"))
        XCTAssertEqual(row("orrery.next")?.note, "Takes ⌃R from the program in the tab.")
        personal = ["orrery.zoom": "cmd+t"]
        XCTAssertNil(row("orrery.zoom")?.keys)
        XCTAssertEqual(row("orrery.zoom")?.note, "keys.json: Coral's New tab keeps ⌘T.")
        XCTAssertEqual(ModKeyCommands.settingsProblem(keys("cmd+t"), shortcuts: [:]), "Coral's New tab uses these keys.")
        // A Coral shortcut the person moved frees nothing: its default is taken and dropped by the window.
        shortcuts = [ShortcutCommand.newTab.rawValue: keys("ctrl+opt+t")]
        XCTAssertNil(row("orrery.zoom")?.keys)
        XCTAssertEqual(take("ctrl+opt+t"), .notBound)
    }

    /// The reserved keys never bind, even from `keys.json`: the way home first, then the card's and the app's.
    func testReservedKeysNeverBind() throws {
        try mod("codecraft", "World of Codecraft", keys: ["a": ("One", "ctrl+opt+shift+esc"), "b": ("Two", nil), "c": ("Three", nil),
                                                          "d": ("Four", nil), "e": ("Five", nil), "f": ("Six", nil)])
        personal = ["codecraft.b": "ctrl+opt+shift+esc", "codecraft.c": "cmd+return", "codecraft.d": "cmd+shift+return",
                    "codecraft.e": "ctrl+c", "codecraft.f": "cmd+tab"]
        for id in ["a", "b", "c", "d", "e", "f"] { XCTAssertNil(row("codecraft.\(id)")?.keys, id) }
        XCTAssertEqual(row("codecraft.a")?.note, "The way home keeps ⌃⌥⇧Esc.")
        XCTAssertEqual(row("codecraft.b")?.note, "keys.json: The way home keeps ⌃⌥⇧Esc.")
        XCTAssertEqual(row("codecraft.c")?.note, "keys.json: Coral's ask card keeps ⌘↩.")
        XCTAssertEqual(row("codecraft.d")?.note, "keys.json: A mod's card keeps ⇧⌘↩.")
        XCTAssertEqual(row("codecraft.e")?.note, "keys.json: Interrupt keeps ⌃C.")
        XCTAssertEqual(row("codecraft.f")?.note, "keys.json: Moving between controls keeps ⌘⇥.")
        for text in ["ctrl+opt+shift+esc", "cmd+return", "cmd+opt+return", "cmd+delete", "cmd+o", "cmd+shift+return", "cmd+q"] {
            XCTAssertNotNil(ModKeyCommands.reserved(keys(text)), text)
            XCTAssertEqual(take(text), .notBound, text)
        }
        XCTAssertTrue(sent.isEmpty)
    }

    // MARK: Delivery

    /// A bound key goes to the mod's copies in the window it was pressed in, and only when the mod may run there;
    /// otherwise it goes on. Held down, or while a card, a sheet, secure input or the search box is up, it is taken and
    /// dropped (never typed into the program); an ⌥ key goes to a field that is typed in.
    func testTheKeyGoesOnlyToItsWindowAndOnlyWhenNothingHoldsIt() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i"), "map": ("Minimap", nil)])
        personal = ["codecraft.map": "opt+m"]
        shownIn = ["codecraft": AnyHashable("w1")]
        _ = rows()
        XCTAssertEqual(take("ctrl+opt+i"), .sent(mod: "codecraft", name: "immersive"))
        XCTAssertEqual(sent, ["codecraft immersive w1"])
        XCTAssertEqual(take("ctrl+opt+i", window: "w2"), .notBound, "no copy of it there: the key goes on")
        for gate in [ModKeyCommands.Gate(cardUp: true), .init(sheetUp: true), .init(secureInput: true), .init(searchShown: true)] {
            XCTAssertEqual(take("ctrl+opt+i", gate: gate), .dropped)
        }
        XCTAssertEqual(take("ctrl+opt+i", held: true), .dropped)
        XCTAssertEqual(take("opt+m", gate: .init(typing: true)), .notBound)
        XCTAssertEqual(take("opt+m"), .sent(mod: "codecraft", name: "map"))
        XCTAssertEqual(take("ctrl+opt+u"), .notBound)
        // Off: the key goes on, and Settings says why.
        commands.status = { _ in "Off" }
        XCTAssertEqual(row("codecraft.immersive")?.why, "Off")
        XCTAssertNil(row("codecraft.immersive")?.keys, "an off mod's suggestion doesn't apply")
        XCTAssertEqual(take("opt+m"), .notBound)
        XCTAssertEqual(sent, ["codecraft immersive w1", "codecraft map w1"])
    }

    /// The manager sends a command only to the mod's copies on screen in that window: with none shown, nothing goes.
    /// A command's acts are held by `admit` when its window has a card up by the time its reply comes.
    func testTheManagerHoldsACommandsActsAtReplyTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ModKeys-\(UUID().uuidString)")
        let folder = ConfigFolder(url: root.appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        defer { manager.stop(); try? FileManager.default.removeItem(at: root) }
        manager.sendCommand("immersive", of: "codecraft", window: AnyHashable("w1"))
        XCTAssertTrue(manager.shownCopies.isEmpty)
        var gate = ModKeyCommands.Gate()
        manager.commandHeld = { _ in ModKeyCommands.holdReason(gate) }
        let manifest = try PartManifest.read(Data(#"{ "id": "orrery", "name": "Orrery", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        func context() -> ModEffectContext {
            ModEffectContext(mod: "orrery", copy: "orrery", event: "command", activation: ModActivationGrant(.command), project: "core-api",
                             window: AnyHashable("w1"), manifest: manifest, stale: false, answer: { _, _ in false })
        }
        let copy = ModEffect(kind: "copy", args: ["text": .string("hi")])
        XCTAssertNil(manager.admit(copy, context()))
        gate.cardUp = true
        XCTAssertEqual(manager.admit(copy, context()), "a card, a sheet or secure input is up in its window")
        gate = .init(secureInput: true)
        XCTAssertNotNil(manager.admit(copy, context()))
        // A press is not a command: the hook is for commands only.
        let press = ModEffectContext(mod: "orrery", copy: "orrery", event: "go", activation: ModActivationGrant(.press), project: "core-api",
                                     window: AnyHashable("w1"), manifest: manifest, stale: false, answer: { _, _ in false })
        XCTAssertNil(manager.admit(copy, press))
    }

    /// The ⌘K row names its mod and keys and sends its command to the window in front; a mod with no copy there, or
    /// off, has no row.
    func testTheCommandRowRunsIt() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i")])
        commands.keyWindow = { AnyHashable("w1") }
        shownIn = ["codecraft": AnyHashable("w1")]
        _ = rows()
        CommandList.register(CommandProvider(id: "test-mods", rows: commands.provider.rows))
        let found = CommandList.provided().filter { $0.provider == "test-mods" }
        XCTAssertEqual(found.map(\.row.title), ["Immersive view"])
        XCTAssertEqual(found.first?.row.keys, "⌃⌥I")
        XCTAssertEqual(found.first?.row.section, "Mod · World of Codecraft")
        CommandList.sendCommand = { [unowned self] command, mod in commands.runFromList(command, mod: mod) }
        XCTAssertTrue(CommandList.runProvided(try XCTUnwrap(found.first).key))
        XCTAssertEqual(sent, ["codecraft immersive w1"])
        commands.gate = { _ in .init(cardUp: true) }
        XCTAssertFalse(commands.runFromList("immersive", mod: "codecraft"))
        commands.gate = { _ in .init() }
        shownIn = ["codecraft": AnyHashable("w2")]
        XCTAssertTrue(commands.provider.rows().isEmpty, "no copy in the window in front")
        XCTAssertFalse(commands.runFromList("immersive", mod: "codecraft"))
        XCTAssertEqual(sent.count, 1)
    }

    /// A command is a person's activation that may run a layout list (G2's immersive view: three layout actions as one
    /// change), as a press may.
    func testTheCommandEventMayRunALayoutList() throws {
        let window = try TestModWindow("w1", layout: try CoralLayout.load(Data(PartsMenu.crewLayout.utf8)))
        let windows: [any ModActionWindow] = [window]
        ModWindowActions.windows = { windows }
        ModWindowActions.stillMay = { _ in nil }
        ModWindowActions.resetRates()
        defer {
            ModWindowActions.windows = { WorkspaceWindowController.all }
            ModWindowActions.stillMay = ModWindowActions.liveStillMay
        }
        let manifest = try PartManifest.read(Data(#"{ "id": "orrery", "name": "Orrery", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        let context = ModEffectContext(mod: "orrery", copy: "orrery", event: "command", activation: ModActivationGrant(.command),
                                       project: "core-api", window: AnyHashable("w1"), manifest: manifest, stale: false,
                                       answer: { _, _ in false })
        let list = try XCTUnwrap(PartAction.list(.array([
            PartAction("layout.toggle", args: ["id": .string("today")]),
            PartAction("layout.select", args: ["stack": .string("board"), "child": .string("shift")]),
            PartAction("tab.focus", args: ["tab": .string("codex-1")]),
        ].map(\.value))))
        let before = window.ui.layout
        XCTAssertTrue(ModWindowActions.run(list, context: context))
        XCTAssertNotEqual(window.ui.layout, before)
        XCTAssertEqual(window.ui.layoutClicks.faces["board"]?.child, "shift")
        XCTAssertEqual(window.model.selectedTabID, "codex-1")
    }

    // MARK: Claims, caps, the way home

    /// Removing the mod frees its keys; so does turning it off, dropping the command, or not showing for 30 days.
    func testClaimsLapse() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i")])
        try mod("orrery", "Orrery", keys: ["fly": ("Fly in", "ctrl+opt+i")])
        XCTAssertNil(row("orrery.fly")?.keys)
        manifests.removeValue(forKey: "codecraft")
        commands.forget("codecraft")
        XCTAssertEqual(row("orrery.fly")?.keys, keys("ctrl+opt+i"))
        XCTAssertEqual(held["ctrl+opt+i"], "orrery.fly")
        // Off: the claim goes.
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i")])
        commands.status = { $0 == "orrery" ? "Off" : nil }
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+i"))
        XCTAssertEqual(row("orrery.fly")?.note, "The mod is off.")
        // Not shown for 30 days: the claim goes, to a mod that is.
        commands.status = { _ in nil }
        commands.sawShown(["orrery"])
        clock += 31 * 86_400
        commands.sawShown(["orrery"])
        XCTAssertEqual(row("orrery.fly")?.keys, keys("ctrl+opt+i"))
        XCTAssertNil(row("codecraft.immersive")?.keys)
        XCTAssertEqual(row("codecraft.immersive")?.note, "The mod hasn't shown in 30 days.")
        // A command no longer listed lets go.
        commands.sawShown(["codecraft"])
        try mod("orrery", "Orrery", keys: [:])
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+i"))
    }

    /// At most 16 commands a mod are listed and 4 of its suggestions apply.
    func testCaps() throws {
        var many: [String: (String, String?)] = [:]
        for i in 0..<18 { many["c\(String(format: "%02d", i))"] = ("Command \(i)", "ctrl+opt+\(Character(UnicodeScalar(97 + i)!))") }
        try mod("codecraft", "World of Codecraft", keys: many)
        let listed = rows()
        XCTAssertEqual(listed.count, ModKeyCommands.commandsMax)
        XCTAssertEqual(listed.filter { $0.keys != nil }.count, ModKeyCommands.suggestionsMax)
        XCTAssertEqual(listed[4].note, "A mod gets at most 4 suggested keys.")
        XCTAssertTrue(logged.contains { $0.contains("only the first 16 commands") })
    }

    /// The way home sets aside every mod key and pauses the suggestions, in every state; its Undo brings back only what
    /// wasn't set since; suggestions come back from Settings.
    func testTheWayHomePausesModsKeys() throws {
        let settings = TerminalSettings(database: try TerminalDatabase.inMemory())
        settings.modSuggestionsApply = { true }
        settings.setModKey("orrery.fly", to: "ctrl+opt+j")
        settings.setModKey("orrery.zoom", to: "ctrl+opt+z")
        let undo = try XCTUnwrap(settings.setShortcutsAside(), "Coral's own shortcuts are the defaults, and it still acts")
        XCTAssertTrue(settings.modKeys.isEmpty)
        XCTAssertTrue(settings.modSuggestionsPaused)
        settings.setModKey("orrery.zoom", to: "ctrl+opt+x")
        undo()
        XCTAssertEqual(settings.modKeys, ["orrery.fly": "ctrl+opt+j", "orrery.zoom": "ctrl+opt+x"], "the newer word stays")
        XCTAssertFalse(settings.modSuggestionsPaused)
        _ = settings.setShortcutsAside()
        XCTAssertNil(settings.setShortcutsAside(), "a second press has nothing left")
        // Paused, no suggestion applies; Settings' Turn on starts the claims over.
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+opt+i")])
        var paused = true
        commands.paused = { paused }
        commands.unpause = { paused = false }
        held = ["ctrl+opt+i": "orrery.fly"]
        XCTAssertNil(row("codecraft.immersive")?.keys)
        XCTAssertEqual(row("codecraft.immersive")?.note, "Suggested keys are off.")
        XCTAssertEqual(held, ["ctrl+opt+i": "orrery.fly"], "kept while paused, for Undo")
        commands.resumeSuggestions()
        XCTAssertFalse(paused)
        XCTAssertEqual(row("codecraft.immersive")?.keys, keys("ctrl+opt+i"))
    }

    // MARK: Titles, names and the log

    /// A title that reads like one of Coral's asks or actions is not listed, in ⌘K or Settings, and binds nothing; a mod
    /// whose name reads "Coral" shows as "a mod".
    func testLookalikesAreNotListed() throws {
        try mod("codecraft", "World of Codecraft", keys: ["yes": ("Allow all", "ctrl+opt+a"), "ok": ("Аllow", "ctrl+opt+b"),
                                                          "tab": ("New  Tаb…", "ctrl+opt+c"), "fine": ("Immersive view", "ctrl+opt+i")])
        try mod("helper", "Coral Helper", keys: ["go": ("Go somewhere", "ctrl+opt+g")])
        XCTAssertEqual(rows().map(\.command.name), ["fine", "go"])
        XCTAssertEqual(row("helper.go")?.command.modName, "a mod")
        XCTAssertTrue(ModKeyCommands.readsLikeCoral("Choose a layout…"))
        XCTAssertFalse(ModKeyCommands.readsLikeCoral("Immersive view"))
        XCTAssertEqual(take("ctrl+opt+a"), .notBound)
        XCTAssertTrue(logged.contains { $0.contains("yes is not listed") })
    }

    /// Settings reads the rows without working them out: no log and no claim until the registry refreshes. A refused
    /// suggestion's line names its own reason, never the keys.json note, and holds no line break of the mod's.
    func testReadingTheRowsChangesNothingAndTheLogIsPlain() throws {
        try mod("codecraft", "World of Codecraft", keys: ["immersive": ("Immersive view", "ctrl+r")])
        XCTAssertTrue(commands.rows.isEmpty)
        XCTAssertTrue(logged.isEmpty && held.isEmpty)
        personal = ["codecraft.immersive": "cmd+q"]
        let refused = try XCTUnwrap(row("codecraft.immersive"))
        XCTAssertEqual(refused.note, "keys.json: Quit keeps ⌘Q.")
        XCTAssertEqual(refused.refused, "⌃R goes to the program in the tab.")
        XCTAssertTrue(logged.contains { $0.contains("didn't apply: ⌃R goes to the program") })
        XCTAssertFalse(logged.contains { $0.contains("keys.json") })
        manifests["codecraft"]?.keys["immersive"]?.suggested = "ctrl+r\nkeys: fake"
        personal = [:]
        _ = rows()
        XCTAssertTrue(logged.allSatisfy { $0.filter { $0 == "\n" }.count == 1 }, logged.joined())
    }

    // MARK: keys.json

    /// `keys.json` names a mod's command `<mod>.<name>`; ids it doesn't know are kept as written; one parser reads mods'
    /// keys and Coral's, and a key named by what it types on another layout gets its name.
    func testKeysJSONNamesModsCommands() throws {
        XCTAssertEqual(KeysFile.modCommand("world-of-codecraft.immersive")?.mod, "world-of-codecraft")
        XCTAssertEqual(KeysFile.modCommand("world-of-codecraft.immersive")?.name, "immersive")
        for bad in ["newTab", "Orrery.fly", "orrery.", ".fly", "orrery.1fly", "orrery.fly-in", "orrery.fly.again", "../x.fly"] {
            XCTAssertNil(KeysFile.modCommand(bad), bad)
        }
        let file = try XCTUnwrap(KeysFile.decode(Data(#"{ "api": 1, "keys": { "newTab": "cmd+y", "orrery.fly": "ctrl+shift+j", "x.y.z": "nope" } }"#.utf8)))
        XCTAssertEqual(file.other["orrery.fly"], "ctrl+shift+j")
        XCTAssertEqual(file.other["x.y.z"], "nope")
        let back = String(decoding: KeysFile.encode(file), as: UTF8.self)
        XCTAssertTrue(back.contains(#""orrery.fly" : "ctrl+shift+j""#) && back.contains(#""x.y.z" : "nope""#), back)
        XCTAssertEqual(KeysFile.modKeys("opt+j"), .keys(KeyCombo(key: "j", option: true)))
        XCTAssertNil(KeysFile.combo("opt+j"), "Coral's own shortcuts still need ⌘ or ⌃")
        XCTAssertEqual(KeysFile.modKeys(" none "), .none)
        XCTAssertEqual(KeysFile.modKeys(""), .none)
        XCTAssertEqual(KeysFile.modKeys("ctrl+ctrl+j"), .unreadable)
        XCTAssertEqual(KeysFile.modKeys("ctrl+shift+I"), .keys(KeyCombo(key: "i", shift: true, control: true)))
        XCTAssertEqual(KeysFile.modText(keys("ctrl+opt+shift+esc")), "ctrl+opt+shift+esc")
        // A Hebrew key: named as the key it is.
        try mod("orrery", "Orrery", keys: ["fly": ("Fly in", nil)])
        commands.keyName = { typed, _ in typed == "ל" ? "k" : nil }
        personal = ["orrery.fly": "ctrl+opt+ל"]
        XCTAssertEqual(row("orrery.fly")?.keys, keys("ctrl+opt+k"))
    }

    /// Settings keeps mods' keys in `keys.json` and in the database (for when the file can't be used); taking keys
    /// another command had puts that one back on its suggestion, and a cleared one stays cleared.
    func testSettingsKeepsModsKeys() throws {
        let database = try TerminalDatabase.inMemory()
        let settings = TerminalSettings(database: database)
        settings.setModKey("orrery.fly", to: "ctrl+opt+j")
        settings.setModKey("orrery.zoom", to: "")
        settings.setModKey("newTab", to: "ctrl+opt+j")
        XCTAssertEqual(settings.modKeys, ["orrery.fly": "ctrl+opt+j", "orrery.zoom": ""])
        XCTAssertEqual(TerminalSettings(database: database).modKeys, ["orrery.fly": "ctrl+opt+j", "orrery.zoom": ""], "kept in the database")
        settings.setModKey("codecraft.map", to: "ctrl+opt+j", takingFromOthers: true)
        XCTAssertEqual(settings.modKeys, ["codecraft.map": "ctrl+opt+j", "orrery.zoom": ""])
        settings.clearModKeys()
        XCTAssertTrue(settings.modKeys.isEmpty)
        XCTAssertTrue(TerminalSettings(database: database).modKeys.isEmpty)
    }
}
