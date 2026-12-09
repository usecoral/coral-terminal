import AppKit
import Carbon
import CoralKit
import CoralParts
import Foundation

/// K5 · key commands a mod declares (docs/39 section 5, Lane D): the registry, the conflict rules, `keys.json`, the ⌘K
/// rows and the routing of a key to the mod's copies in the window it was pressed in (`PartsManager.sendCommand`, a
/// `.command` activation, so every act it causes goes through `admit`, which checks the window again when they come).
///
/// - A command is `keys` in `mod.json` (`{ "immersive": { "title": "Immersive view", "suggested": "ctrl+opt+i" } }`),
///   bound in the person's `keys.json` as `<mod>.<name>` (`KeysFile.modCommand`). The person's word beats the suggestion.
///   At most `commandsMax` commands a mod are listed, and at most `suggestionsMax` of its suggestions apply.
/// - Reserved keys never bind, not even from `keys.json` (`reserved`): `ShortcutMap.reserved`, the way home ⌃⌥⇧Esc and
///   any other Esc, the ask card's ⌘↩, ⌥⌘↩, ⌘⌫ and ⌘O, a mod card's ⌘⇧↩ (`ModActionAsks.reservedKeys`), and Tab.
/// - Coral's own keys (every Shortcuts page command, at its keys now and its default, and the window's fixed keys:
///   `coralKeys`) stay Coral's: the window reads them first, so a mod never gets them.
/// - A suggestion applies only when no other mod holds it (the first keeps it, `held`, kept across launches), and it
///   takes no typing key (`typingKeys`: a ⌃ key alone, an ⌥ key, an editing key with ⌘ or ⌥, the terminal's own keys,
///   macOS's). The person may give a mod those on purpose. A claim lapses when its mod stops listing the command, is
///   off, hasn't shown for `claimDays`, or is removed. One that didn't apply is said once in the mod's `.log`.
/// - A command whose title reads like one of Coral's asks ("Allow") or Coral's own actions is not listed.
/// - A key reaches only the mod's copies in its window, and only while the mod may run there; otherwise it goes on as
///   any other key. While a trust card, a Coral sheet, secure input or the search box is up, or when held down, a bound
///   key is taken and dropped: never typed into the program.
/// - The way home pauses every suggestion until the person turns them on in Settings › Keys (`resumeSuggestions`).
@MainActor
@Observable
final class ModKeyCommands {
    /// The registry of the app's own mods folder; nil until its manager registers (a test makes its own).
    private(set) static var shared: ModKeyCommands?
    /// Where which command holds each suggested key is kept (`TerminalSettings`' database), by `KeysFile.modText`.
    static let heldKey = "modKeys.held"
    /// When each mod last showed, for the claims (`claimDays`).
    static let seenKey = "modKeys.seen"
    static let providerID = "mods"
    static let commandsMax = 16
    static let suggestionsMax = 4
    static let claimDays = 30.0

    /// One command of one mod, as `mod.json` declares it.
    struct Command: Equatable, Hashable, Sendable {
        let mod: String
        let modName: String
        let name: String
        let title: String
        let suggested: String?
        /// `<mod>.<name>`, as `keys.json` names it.
        var id: String { mod + "." + name }
    }

    /// A command and the keys in force for it.
    struct Row: Equatable, Sendable {
        enum Source: Equatable, Sendable { case person, suggested }
        let command: Command
        var keys: KeyCombo?
        /// Who gave it its keys, or said it has none (`.person` with no keys).
        var source: Source?
        /// Why its keys aren't what was asked for, in plain words; nil when they are. The person's own word's note first.
        var note: String?
        /// Why the mod's suggestion didn't apply, if it didn't (what its `.log` says).
        var refused: String?
        /// Why its keys do nothing now ("Off", "Not allowed in this project"); nil when the mod may run.
        var why: String?
    }

    /// What the window knows when a bound key comes (`handle`).
    struct Gate: Equatable, Sendable {
        /// A trust card: the open tab's ask, a mod's consent card, a view's action card, a layout ask.
        var cardUp = false
        /// One of Coral's sheets that holds the keys (close worktree, agent hooks, crash report, Restore agents).
        var sheetUp = false
        var secureInput = false
        var searchShown = false
        /// A text field has the keyboard: ⌥ keys and ⌘ arrows edit there, so they go on.
        var typing = false

        var holds: Bool { cardUp || sheetUp || secureInput || searchShown }
    }

    /// What `take` did with a key.
    enum Outcome: Equatable {
        /// Not a mod's here: it goes on as usual.
        case notBound
        /// A mod's, and sent to its copies in the window.
        case sent(mod: String, name: String)
        /// A mod's, but not sent now (a card, a sheet, secure input, the search box, held down): taken and dropped, so
        /// it is never typed into the program.
        case dropped
    }

    // MARK: Sources (the app's, or a test's)

    @ObservationIgnored var mods: () -> [(id: String, manifest: PartManifest?)]
    /// The person's words for mods' commands in `keys.json` (`TerminalSettings.modKeys`).
    @ObservationIgnored var personal: () -> [String: String]
    /// The person's own Coral shortcuts (`TerminalSettings.shortcuts`).
    @ObservationIgnored var shortcuts: () -> [String: KeyCombo]
    /// True after the way home, until the person turns suggestions on again.
    @ObservationIgnored var paused: () -> Bool = { false }
    @ObservationIgnored var unpause: () -> Void = {}
    /// Why a mod's keys do nothing now, or nil when it may run (in the open window's project).
    @ObservationIgnored var status: (_ mod: String) -> String? = { _ in nil }
    /// Whether the mod has a copy in `window` that may run there (shown, on, with its yes in that copy's project).
    @ObservationIgnored var ready: (_ mod: String, _ window: AnyHashable?) -> Bool = { _, _ in true }
    /// The window in front, for ⌘K's rows; and what holds keys in a window, for ⌘K and for `admit`.
    @ObservationIgnored var keyWindow: () -> AnyHashable? = { nil }
    @ObservationIgnored var gate: (_ window: AnyHashable?) -> Gate = { _ in Gate() }
    /// Sends a command to the mod's copies in a window.
    @ObservationIgnored var send: (_ name: String, _ mod: String, _ window: AnyHashable?) -> Void
    /// Writes a line to a mod's `.log`.
    @ObservationIgnored var log: (_ mod: String, _ line: String) -> Void
    @ObservationIgnored var loadHeld: () -> [String: String] = { [:] }
    @ObservationIgnored var saveHeld: ([String: String]) -> Void = { _ in }
    @ObservationIgnored var loadSeen: () -> [String: Date] = { [:] }
    @ObservationIgnored var saveSeen: ([String: Date]) -> Void = { _ in }
    @ObservationIgnored var now: () -> Date = { Date() }
    /// The name of the key that types a letter of another alphabet (`KeyLayout.name`), as Coral's own shortcuts use.
    @ObservationIgnored var keyName: (_ typed: Character, _ commandHeld: Bool) -> String? = { _, _ in nil }

    init(mods: @escaping () -> [(id: String, manifest: PartManifest?)], personal: @escaping () -> [String: String],
         shortcuts: @escaping () -> [String: KeyCombo], send: @escaping (_ name: String, _ mod: String, _ window: AnyHashable?) -> Void,
         log: @escaping (_ mod: String, _ line: String) -> Void) {
        self.mods = mods
        self.personal = personal
        self.shortcuts = shortcuts
        self.send = send
        self.log = log
    }

    static func register(_ manager: PartsManager) {
        // Only the app's own folder binds keys and lists rows: a sample or a test folder's manager is not the window's.
        guard manager.folder.movesOldNames else { return }
        let settings = TerminalSettings.shared
        let commands = ModKeyCommands(
            mods: { [weak manager] in
                guard let manager else { return [] }
                return manager.parts.keys.filter(PartFiles.isID).sorted().map { ($0, manager.manifest(of: $0)) }
            },
            personal: { settings.modKeys },
            shortcuts: { settings.shortcuts },
            send: { [weak manager] name, mod, window in manager?.sendCommand(name, of: mod, window: window) },
            log: { [weak manager] mod, line in
                guard let manager else { return }
                PartFiles.log(line, for: mod, in: manager.folder)
            })
        commands.paused = { settings.modSuggestionsPaused }
        commands.unpause = { settings.modSuggestionsPaused = false }
        commands.status = { [weak manager] mod in
            guard let manager else { return "Off" }
            if manager.manifest(of: mod) == nil { return "Off" }
            if case .stopped? = manager.parts[mod]?.problem { return "Off" }
            let front = WorkspaceWindowController.all.first { $0.window.isKeyWindow } ?? WorkspaceWindowController.all.first
            return manager.hasYes(mod, project: front?.model.selectedProjectID) ? nil : "Not allowed in this project"
        }
        commands.ready = { [weak manager] mod, window in
            guard let manager, let window else { return false }
            return manager.shownCopies.contains { name in
                guard let copy = manager.modCopy(name), copy.mod == mod, manager.window(ofCopy: name) == window else { return false }
                if case .stopped? = manager.parts[mod]?.problem { return false }
                return manager.hasYes(mod, project: copy.project)
            }
        }
        commands.keyWindow = {
            (WorkspaceWindowController.all.first { $0.window.isKeyWindow }).map { AnyHashable(ObjectIdentifier($0.ui)) }
        }
        commands.gate = { window in
            guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == window }) else {
                return Gate(cardUp: true)
            }
            return gate(of: controller, typing: false)
        }
        commands.loadHeld = { (try? settings.database?.setting(heldKey, as: [String: String].self)) ?? [:] }
        commands.saveHeld = { try? settings.database?.setSetting($0.isEmpty ? nil : $0, for: heldKey) }
        commands.loadSeen = { (try? settings.database?.setting(seenKey, as: [String: Date].self)) ?? [:] }
        commands.saveSeen = { try? settings.database?.setSetting($0.isEmpty ? nil : $0, for: seenKey) }
        commands.keyName = { KeyLayout.name(ofKeyTyping: $0, commandHeld: $1) }
        settings.modSuggestionsApply = { [weak commands] in commands?.current().contains { $0.source == .suggested } ?? false }
        commands.attach(to: manager)
        CommandList.sendCommand = { [weak commands] name, mod in commands?.runFromList(name, mod: mod) }
        shared = commands
    }

    /// Frees what a removed mod held, notes which mods show, holds a command's acts while its window is held, and lists
    /// the rows in ⌘K.
    func attach(to manager: PartsManager) {
        manager.whenRemoved { [weak self] in self?.forget($0) }
        manager.whenSynced { [weak self, weak manager] in
            guard let self, let manager else { return }
            self.sawShown(Set(manager.shownCopies.compactMap { manager.modCopy($0)?.mod }))
        }
        manager.commandHeld = { [weak self] context in
            guard let self else { return nil }
            return Self.holdReason(self.gate(context.window))
        }
        CommandList.register(provider)
        watch()
    }

    /// Why a key command's acts don't run now in a window held like this; nil when they may.
    static func holdReason(_ gate: Gate) -> String? {
        gate.cardUp || gate.sheetUp || gate.secureInput ? "a card, a sheet or secure input is up in its window" : nil
    }

    // MARK: The window's key

    /// Called from the window's `handleKey` after Coral's own shortcuts and before the key goes on (to the terminal,
    /// or to the text field when `typing`). True takes the key. The sheets and cards that hold the keys return earlier;
    /// they are checked again here all the same.
    static func handle(_ event: NSEvent, in controller: WorkspaceWindowController, typing: Bool) -> Bool {
        guard let commands = shared, let combo = KeyCombo(event: event, optionAlone: true) else { return false }
        return commands.take(combo, held: event.isARepeat, gate: gate(of: controller, typing: typing),
                             window: AnyHashable(ObjectIdentifier(controller.ui))) != .notBound
    }

    /// What holds the keys in a window now.
    static func gate(of controller: WorkspaceWindowController, typing: Bool) -> Gate {
        let ui = controller.ui, here = ObjectIdentifier(ui)
        var gate = Gate(typing: typing)
        gate.cardUp = controller.askIsUp || ui.layoutAsk != nil || ModConsent.shared.asking(in: here) != nil
            || ModActionAsks.shared.asking(in: AnyHashable(here)) != nil
        gate.sheetUp = controller.starter.closing != nil || ui.hooksAsk != nil || ui.crashAsk != nil || ui.restoreAgents != nil || ui.shareAsk != nil || ui.galleryAsk != nil
        gate.secureInput = SecureInput.shared.isEnabled || IsSecureEventInputEnabled()
            || (controller.window.firstResponder as? NSTextView)?.delegate is NSSecureTextField
        gate.searchShown = ui.searchShown
        return gate
    }

    /// What a press of `combo` in `window` does.
    func take(_ combo: KeyCombo, held: Bool, gate: Gate, window: AnyHashable?) -> Outcome {
        // Coral's own keys and the reserved ones are never a mod's, whatever the registry says.
        if Self.reserved(combo) != nil { return .notBound }
        if dirty { refresh() }
        if coral[combo] != nil { return .notBound }
        guard let index = byKeys[combo] else { return .notBound }
        let row = rows[index]
        // A mod that isn't in this window, is off or has no yes here takes nothing: the key goes on.
        guard row.why != "Off", ready(row.command.mod, window) else { return .notBound }
        // ⌥ with a key types a character in a field, and ⌘ with an arrow moves in it: they go there.
        if gate.typing, combo.option && !combo.command && !combo.control
            || combo.command && !combo.option && !combo.control && Self.arrows.contains(combo.key) { return .notBound }
        if held || gate.holds { return .dropped }
        send(row.command.name, row.command.mod, window)
        return .sent(mod: row.command.mod, name: row.command.name)
    }

    /// A row picked in ⌘K: sent to the mod's copies in the window in front, under the same rules as its keys (the box
    /// itself closes as it is picked).
    @discardableResult
    func runFromList(_ name: String, mod: String) -> Bool {
        let window = keyWindow()
        var held = gate(window)
        held.searchShown = false
        guard !held.holds, ready(mod, window), current().contains(where: { $0.command.mod == mod && $0.command.name == name && $0.why == nil })
        else { return false }
        send(name, mod, window)
        return true
    }

    // MARK: ⌘K

    /// The rows ⌘K lists: the commands of the mods that may run in the window in front, with their keys.
    var provider: CommandProvider {
        CommandProvider(id: Self.providerID, rows: { [weak self] in
            guard let self else { return [] }
            let window = keyWindow()
            return current().filter { $0.why == nil && self.ready($0.command.mod, window) }.map {
                ProvidedCommand(mod: $0.command.mod, modName: $0.command.modName, id: $0.command.name, title: $0.command.title,
                                keys: $0.keys?.shown)
            }
        })
    }

    // MARK: The registry

    /// Every command with the keys in force, in the mods' order (by id), then by name. Observed: Settings reads it, and it
    /// changes only in `refresh`, never while a view draws.
    private(set) var rows: [Row] = []
    @ObservationIgnored private var byKeys: [KeyCombo: Int] = [:]
    @ObservationIgnored private var coral: [KeyCombo: String] = [:]
    @ObservationIgnored private var dirty = true
    @ObservationIgnored private var held: [String: String]?
    @ObservationIgnored private var seen: [String: Date]?
    /// What was written to a mod's `.log` already: each refusal is said once.
    @ObservationIgnored private var said: Set<String> = []

    /// The rows, worked out first when something changed. Not for a view's body: it may write the log and the claims.
    func current() -> [Row] {
        if dirty { refresh() }
        return rows
    }

    /// Something the rows are made from changed: they are worked out again on the next key or on the next turn.
    func invalidate() {
        guard !dirty else { return }
        dirty = true
        Task { @MainActor [weak self] in
            guard let self, self.dirty else { return }
            self.refresh()
        }
    }

    /// Calls `invalidate` when a mod, the person's words, Coral's shortcuts or the pause change.
    private func watch() {
        withObservationTracking {
            _ = mods()
            _ = personal()
            _ = shortcuts()
            _ = paused()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.invalidate()
                self?.watch()
            }
        }
    }

    /// Works the rows out again, keeps the claims and the log, and builds the table a key is looked up in.
    func refresh() {
        dirty = false
        var commands: [Command] = []
        for (id, manifest) in mods() {
            guard let manifest, manifest.kind != .block else { continue }
            var listed = 0
            for name in manifest.keys.keys.sorted() {
                guard listed < Self.commandsMax else {
                    say(id, "keys: only the first \(Self.commandsMax) commands are listed\n")
                    break
                }
                guard let command = Self.command(name, of: manifest, id: id) else {
                    say(id, "keys: \(PartFinding.plain(name, limit: 32)) is not listed: its title must be 1 to 60 plain characters, "
                        + "not read like one of Coral's asks or actions\n")
                    continue
                }
                commands.append(command)
                listed += 1
            }
        }
        let off = Set(commands.map(\.mod).filter { status($0) == "Off" })
        var keep = held ?? loadHeld()
        var seenNow = seen ?? loadSeen()
        let suggestions = !paused()
        coral = Self.coralKeys(shortcuts())
        var next = Self.resolve(commands, personal: personal(), coral: coral, held: &keep, suggestions: suggestions, off: off,
                                fresh: { mod in seenNow[mod].map { self.now().timeIntervalSince($0) < Self.claimDays * 86_400 } ?? true },
                                named: keyName)
        if suggestions {
            // A mod that claims a key before it ever showed counts from now.
            for mod in Set(keep.values.compactMap { KeysFile.modCommand($0)?.mod }) where seenNow[mod] == nil { seenNow[mod] = now() }
            if keep != held ?? loadHeld() { saveHeld(keep) }
            held = keep
            if seenNow != seen ?? loadSeen() { saveSeen(seenNow) }
            seen = seenNow
        }
        for index in next.indices {
            next[index].why = off.contains(next[index].command.mod) ? "Off" : status(next[index].command.mod)
            let row = next[index]
            if let refused = row.refused, let suggested = row.command.suggested, suggestions {
                say(row.command.mod, "keys: \(row.command.name)'s suggested \(PartFinding.plain(suggested, limit: 40)) didn't apply: \(refused)\n")
            }
        }
        var table: [KeyCombo: Int] = [:]
        for (index, row) in next.enumerated() {
            if let keys = row.keys, table[keys] == nil { table[keys] = index }
        }
        byKeys = table
        if next != rows { rows = next }
    }

    private func say(_ mod: String, _ line: String) {
        if said.insert(mod + "\u{0}" + line).inserted { log(mod, line) }
    }

    /// The mods on screen now: their claims count from today.
    func sawShown(_ shown: Set<String>) {
        var next = seen ?? loadSeen()
        let at = now()
        var changed = false
        for mod in shown where next[mod].map({ at.timeIntervalSince($0) > 3_600 }) ?? true {
            next[mod] = at
            changed = true
        }
        if changed {
            seen = next
            saveSeen(next)
        }
        invalidate()
    }

    /// The person turns suggested keys on again after the way home: every claim starts over.
    func resumeSuggestions() {
        held = [:]
        saveHeld([:])
        unpause()
        invalidate()
    }

    /// The command `name` of a mod, or nil when it isn't listed: a name that isn't one, a title that is empty, longer
    /// than 60, holds hidden characters, reads like one of Coral's asks (the lookalike rule), or like one of Coral's own
    /// actions, folded (`folded`). A mod whose name reads "Coral" is shown as "a mod".
    static func command(_ name: String, of manifest: PartManifest, id: String) -> Command? {
        guard let declared = manifest.keys[name], KeysFile.modCommand(id + "." + name) != nil else { return nil }
        let title = declared.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, title.unicodeScalars.count <= 60,
              !title.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0.properties.generalCategory == .format }),
              PartCheck.trustWord(in: title) == nil, !readsLikeCoral(title) else { return nil }
        let modName = CoralLikeness.namesCoral(manifest.name) ? "a mod" : PartFinding.plain(manifest.name, limit: 60)
        return Command(mod: id, modName: modName, name: name, title: title, suggested: declared.suggested)
    }

    /// Text as a person reads it, for comparing: lookalike letters folded, lowercased, only letters, digits and single
    /// spaces ("Reset  layout…" → "reset layout").
    static func folded(_ text: String) -> String { CoralLikeness.folded(text) }

    /// Whether a title reads like one of Coral's own actions or shortcuts: the same words folded, or one starting with
    /// the other (at least 4 letters).
    static func readsLikeCoral(_ title: String) -> Bool {
        let mine = folded(title)
        guard !mine.isEmpty else { return true }
        return coralTitles.contains { theirs in
            mine == theirs || (min(mine.count, theirs.count) >= 4 && (mine.hasPrefix(theirs) || theirs.hasPrefix(mine)))
        }
    }

    private static var coralTitles: Set<String> {
        Set((CommandList.all.map(\.title) + ShortcutCommand.allCases.map(\.title)).map(folded).filter { !$0.isEmpty })
    }

    /// A removed mod's held keys are free again (and its commands are gone with its manifest).
    func forget(_ mod: String) {
        let keep = (held ?? loadHeld()).filter { KeysFile.modCommand($0.value)?.mod != mod }
        if keep != held ?? loadHeld() { saveHeld(keep) }
        held = keep
        var seenNow = seen ?? loadSeen()
        if seenNow.removeValue(forKey: mod) != nil { saveSeen(seenNow) }
        seen = seenNow
        dirty = false
        invalidate()
    }

    // MARK: The rules (pure)

    static let arrows: Set = ["up", "down", "left", "right"]

    /// The keys no mod's command takes, even from `keys.json`, with what keeps them; nil for others.
    static func reserved(_ combo: KeyCombo) -> String? {
        if combo.key == "escape" {
            return combo.control && combo.option && combo.shift && !combo.command ? "The way home" : "Coral's ask card"
        }
        if combo.key == "tab" { return "Moving between controls" }
        if let name = ShortcutMap.reserved[combo] { return name }
        // The card's keys as it names them (⌘↩, ⌘⇧↩), in either order of the modifiers.
        let shown = combo.shown, swapped = shown.replacingOccurrences(of: "⇧⌘", with: "⌘⇧")
        if ModActionAsks.reservedKeys.contains(shown) || ModActionAsks.reservedKeys.contains(swapped) {
            return combo == .cmd("return") ? "Coral's ask card" : "A mod's card"
        }
        return trustKeys[combo]
    }

    /// Why Settings › Keys › Mods won't record `combo`, if it won't: a reserved key, or one of Coral's own (the window
    /// reads those first, so a mod would never get them). Another mod's keys and typing keys are the person's to take.
    static func settingsProblem(_ combo: KeyCombo, shortcuts: [String: KeyCombo]) -> String? {
        if let name = reserved(combo) { return "\(name) keeps \(combo.shown)." }
        if let title = coralKeys(shortcuts)[combo] { return "Coral's \(title) uses these keys." }
        return nil
    }

    /// The ask card's answers from anywhere (`AskKeyRoute.isAnswerKey`).
    static let trustKeys: [KeyCombo: String] = [
        .cmd("return"): "Coral's ask card", .cmd("return", option: true): "Coral's ask card", .cmd("delete"): "Coral's ask card",
        .cmd("o"): "Coral's ask card",
    ]

    /// Keys the window takes before a mod's, besides the Shortcuts page's: the open tab's changes, All code, Copy as
    /// Markdown, All.
    static let fixedKeys: [KeyCombo: String] = [
        KeyCombo(key: "d", option: true): "Show changes", KeyCombo(key: "d", shift: true, option: true): "Changes window",
        .cmd("c", shift: true): "All code", .cmd("m", shift: true): "Copy as Markdown", KeyCombo(key: "0", control: true): "All",
    ]

    /// Every key Coral holds, with its title: each Shortcuts page command at its keys now and at its default (a default
    /// moved away is taken and dropped), and `fixedKeys`.
    static func coralKeys(_ overrides: [String: KeyCombo]) -> [KeyCombo: String] {
        var keys = fixedKeys
        for command in ShortcutCommand.allCases {
            keys[command.defaultCombo] = keys[command.defaultCombo] ?? command.title
        }
        for command in ShortcutCommand.allCases { keys[ShortcutMap.combo(command, overrides: overrides)] = command.title }
        return keys
    }

    /// The terminal's own default keys on a Mac (Ghostty's `Config.zig` at the pinned commit, ⌘ for super), besides
    /// Coral's: a suggestion never takes one.
    static let terminalKeys: Set<KeyCombo> = {
        var keys: Set<KeyCombo> = []
        func add(_ texts: [String]) {
            for text in texts { if let combo = KeysFile.combo(text, optionAlone: true) { keys.insert(combo) } }
        }
        add(["cmd+,", "cmd+shift+,", "cmd+c", "cmd+v", "cmd+=", "cmd+-", "cmd+0", "ctrl+shift+cmd+j", "cmd+shift+j", "opt+shift+cmd+j",
             "cmd+return", "cmd+shift+return", "cmd+shift+p", "cmd+q", "cmd+k", "cmd+a", "cmd+shift+t", "cmd+z", "cmd+shift+z", "cmd+j",
             "cmd+shift+up", "cmd+shift+down", "cmd+n", "cmd+w", "opt+cmd+w", "cmd+shift+w", "opt+shift+cmd+w", "cmd+t",
             "cmd+shift+[", "cmd+shift+]", "cmd+d", "cmd+shift+d", "cmd+[", "cmd+]", "ctrl+cmd+=", "cmd+up", "cmd+down", "cmd+left",
             "cmd+right", "cmd+delete", "cmd+f", "cmd+e", "cmd+shift+f", "cmd+g", "cmd+shift+g", "opt+cmd+i", "ctrl+cmd+f",
             "cmd+shift+v", "opt+left", "opt+right"])
        for arrow in arrows { add(["opt+cmd+\(arrow)", "ctrl+cmd+\(arrow)", "ctrl+opt+\(arrow)", "ctrl+shift+cmd+\(arrow)"]) }
        for digit in 1...9 { add(["cmd+\(digit)"]) }
        return keys
    }()

    /// macOS's own keys that reach an app: a suggestion never takes one.
    static let systemKeys: [KeyCombo: String] = {
        var keys: [KeyCombo: String] = [:]
        let named = ["opt+cmd+h": "Hide others", "ctrl+cmd+f": "Full screen", "ctrl+cmd+space": "Emoji", "cmd+shift+/": "Help",
                     "cmd+`": "Next window", "cmd+space": "Spotlight", "ctrl+cmd+q": "Lock screen", "cmd+shift+3": "Screenshot",
                     "cmd+shift+4": "Screenshot", "cmd+shift+5": "Screenshot", "opt+cmd+d": "Show the Dock",
                     "opt+cmd+space": "Finder search", "cmd+shift+q": "Log out"]
        for (text, name) in named { if let combo = KeysFile.combo(text, optionAlone: true) { keys[combo] = name } }
        return keys
    }()

    /// Whose a typing key is, if `combo` is one (rule d, widened in the review): a ⌃ key alone goes to the program in the
    /// tab; ⌥ with a key types a character; an editing key with ⌘, ⌥, ⌘⇧ or ⌥⇧ edits or moves in the text; then the
    /// terminal's own keys and macOS's. `refusal` is the suggestion's note; `owner` names who it takes them from.
    static func typingKeys(_ combo: KeyCombo) -> (refusal: String, owner: String)? {
        let shown = combo.shown
        if combo.control, !combo.command, !combo.option, !combo.shift { return ("\(shown) goes to the program in the tab.", "the program in the tab") }
        let editing = arrows.union(["delete", "return", "space"]).contains(combo.key)
        if editing, !combo.control, combo.command != combo.option { return ("\(shown) edits text.", "editing text") }
        if combo.option, !combo.command, !combo.control, combo.key.count == 1 { return ("\(shown) types a character.", "typing") }
        if terminalKeys.contains(combo) { return ("\(shown) is one of the terminal's keys.", "the terminal") }
        if let name = systemKeys[combo] { return ("\(shown) is macOS's \(name).", "macOS") }
        return nil
    }

    /// The keys in force for each command. `held`: which command holds each suggested key, by `KeysFile.modText`; a
    /// claim stands only while its command still suggests those keys, they apply to it, and its mod is on and `fresh`
    /// (showed within `claimDays`). `suggestions`: false while paused by the way home. `named`: the key's name for a
    /// letter of another alphabet.
    static func resolve(_ commands: [Command], personal: [String: String], coral: [KeyCombo: String], held: inout [String: String],
                        suggestions: Bool = true, off: Set<String> = [], fresh: (String) -> Bool = { _ in true },
                        named: (Character, Bool) -> String? = { _, _ in nil }) -> [Row] {
        func parse(_ text: String) -> KeysFile.ModKeys {
            guard case .keys(var combo) = KeysFile.modKeys(text) else { return KeysFile.modKeys(text) }
            if combo.key.count == 1, let typed = combo.key.first, !typed.isASCII, let key = named(typed, combo.command) { combo.key = key }
            return .keys(combo)
        }
        var rows = commands.map { Row(command: $0) }
        var taken: [KeyCombo: Int] = [:]
        func who(_ index: Int, for asker: Int) -> String {
            let other = rows[index].command
            return other.mod == rows[asker].command.mod ? other.title : other.modName
        }
        // The person's words first, in order: the first of two on the same keys keeps them.
        for i in rows.indices {
            guard let text = personal[rows[i].command.id] else { continue }
            switch parse(text) {
            case .none:
                rows[i].source = .person
            case .unreadable:
                rows[i].note = "keys.json: “\(PartFinding.plain(text, limit: 40))” isn't keys Coral reads."
            case .keys(let combo):
                if let name = reserved(combo) {
                    rows[i].note = "keys.json: \(name) keeps \(combo.shown)."
                } else if let title = coral[combo] {
                    rows[i].note = "keys.json: Coral's \(title) keeps \(combo.shown)."
                } else if let j = taken[combo] {
                    rows[i].note = "keys.json: \(who(j, for: i)) already uses \(combo.shown)."
                } else {
                    rows[i].keys = combo
                    rows[i].source = .person
                    taken[combo] = i
                    if let typing = typingKeys(combo) { rows[i].note = "Takes \(combo.shown) from \(typing.owner)." }
                }
            }
        }
        // Then the suggestions of the others: what may apply, before which mod holds it.
        var candidates: [(index: Int, combo: KeyCombo, text: String)] = []
        var perMod: [String: Int] = [:]
        for i in rows.indices where rows[i].source == nil {
            guard let suggested = rows[i].command.suggested else { continue }
            let refusal: String?
            switch parse(suggested) {
            case .none:
                continue
            case .unreadable:
                refusal = "“\(PartFinding.plain(suggested, limit: 40))” isn't keys Coral reads."
            case .keys(let combo):
                if !suggestions {
                    refusal = "Suggested keys are off."
                } else if off.contains(rows[i].command.mod) {
                    refusal = "The mod is off."
                } else if !fresh(rows[i].command.mod) {
                    refusal = "The mod hasn't shown in \(Int(claimDays)) days."
                } else if let name = reserved(combo) {
                    refusal = "\(name) keeps \(combo.shown)."
                } else if let title = coral[combo] {
                    refusal = "\(combo.shown) is Coral's \(title)."
                } else if let typing = typingKeys(combo) {
                    refusal = typing.refusal
                } else if let j = taken[combo] {
                    refusal = "\(who(j, for: i)) has \(combo.shown)."
                } else if perMod[rows[i].command.mod, default: 0] >= suggestionsMax {
                    refusal = "A mod gets at most \(suggestionsMax) suggested keys."
                } else {
                    perMod[rows[i].command.mod, default: 0] += 1
                    candidates.append((i, combo, KeysFile.modText(combo)))
                    refusal = nil
                }
            }
            if let refusal {
                rows[i].refused = refusal
                if rows[i].note == nil { rows[i].note = refusal }
            }
        }
        guard suggestions else { return rows }
        // A claim stands for a command that still asks for those keys, on a mod that is on and has shown lately.
        held = held.filter { text, id in
            guard let owner = KeysFile.modCommand(id)?.mod, fresh(owner) else { return false }
            return candidates.contains { rows[$0.index].command.id == id && $0.text == text }
        }
        for candidate in candidates where held[candidate.text] == nil {
            held[candidate.text] = rows[candidate.index].command.id
        }
        for candidate in candidates {
            let i = candidate.index
            guard let holder = held[candidate.text], holder != rows[i].command.id else {
                rows[i].keys = candidate.combo
                rows[i].source = .suggested
                continue
            }
            let name = rows.firstIndex { $0.command.id == holder }.map { who($0, for: i) } ?? KeysFile.modCommand(holder)?.mod ?? holder
            let refusal = "\(name) has \(candidate.combo.shown)."
            rows[i].refused = refusal
            if rows[i].note == nil { rows[i].note = refusal }
        }
        return rows
    }
}
