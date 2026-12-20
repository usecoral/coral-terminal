import AppKit

/// A key and its modifiers, as stored and as shown ("⌥⌘↑").
struct KeyCombo: Codable, Hashable, Sendable {
    /// A lowercased character, or "up", "down", "left", "right", "return", "tab", "space", "delete".
    var key: String
    var command: Bool
    var shift: Bool
    var option: Bool
    var control: Bool

    init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// ⌘ plus a key, the common case.
    static func cmd(_ key: String, shift: Bool = false, option: Bool = false) -> KeyCombo {
        KeyCombo(key: key, command: true, shift: shift, option: option)
    }

    /// The combo a key press makes. Nil for a lone modifier, or for a key with neither ⌘ nor ⌃, so a shortcut
    /// never steals typing. `optionAlone`: ⌥ with a key counts too (a mod's key command, docs/39 section 5); Esc never
    /// does.
    @MainActor
    init?(event: NSEvent, optionAlone: Bool = false) {
        guard event.type == .keyDown, !optionAlone || event.keyCode != 53 else { return nil }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command) || mods.contains(.control) || (optionAlone && mods.contains(.option)),
              let key = Self.keyName(code: event.keyCode, layout: event.shortcutKey) else { return nil }
        self.init(key: key, command: mods.contains(.command), shift: mods.contains(.shift),
                  option: mods.contains(.option), control: mods.contains(.control))
    }

    /// The stored name for a key code: named keys by code, else the key's name on the keyboard layout
    /// (`KeyLayout`: "k" for the key marked K on a Hebrew layout too).
    static func keyName(code: UInt16, layout: @autoclosure () -> String) -> String? {
        switch code {
        case 126: return "up"
        case 125: return "down"
        case 123: return "left"
        case 124: return "right"
        case 36, 76: return "return"
        case 48: return "tab"
        case 49: return "space"
        case 51: return "delete"
        default:
            let name = layout()
            return name.isEmpty ? nil : name
        }
    }

    /// ⌃⌥⇧⌘ then the key: "⌥⌘↑", "⇧⌘F", "⌃1", "⌘,".
    var shown: String {
        var out = ""
        if control { out += "⌃" }
        if option { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        return out + shownKey
    }

    /// For VoiceOver: "Command Shift F".
    var spoken: String {
        var words: [String] = []
        if command { words.append("Command") }
        if shift { words.append("Shift") }
        if option { words.append("Option") }
        if control { words.append("Control") }
        let key = switch key {
        case "up": "Up Arrow"
        case "down": "Down Arrow"
        case "left": "Left Arrow"
        case "right": "Right Arrow"
        case "return": "Return"
        case "tab": "Tab"
        case "space": "Space"
        case "delete": "Delete"
        case "escape": "Escape"
        case ",": "Comma"
        case ".": "Period"
        case "=" where command && !shift: "Plus"
        case "=": "Equals"
        case "-": "Minus"
        default: shownKey
        }
        return (words + [key]).joined(separator: " ")
    }

    private var shownKey: String {
        switch key {
        case "up": "↑"
        case "down": "↓"
        case "left": "←"
        case "right": "→"
        case "return": "↩"
        case "tab": "⇥"
        case "space": "Space"
        case "delete": "⌫"
        case "escape": "Esc"
        // The Mac's way of showing the zoom keys: ⌘+ and ⌘− (View › Bigger in Terminal and Safari).
        case "=" where command && !shift: "+"
        case "-": "−"
        default: key.uppercased()
        }
    }
}

/// The window's commands that have a shortcut, with their default keys.
enum ShortcutCommand: String, CaseIterable, Sendable {
    case newAgent, switchFace, newTab, newTerminalInHome, closeTab, putAwayTab, snoozeTab, renameTab, moveTabUp, moveTabDown, tabBack, tabForward,
         splitBeside, showOneSide, leftSide, rightSide,
         overview, jumpInProject, searchSessions, addProject, toggleSidebar, toggleInspector, showImages, focus,
         textBigger, textSmaller, textActualSize, findInTerminal,
         runCommand, pickToChange, floatingPanels, chooseLayout, screenshot

    /// Every command this build has. Pick what to change (P3.3), the floating panels' key (P4.1) and the list of
    /// layouts (L9) only where Parts run, so a build without them lists no key for any of them on the Shortcuts page,
    /// in Settings' search or in the keys file.
    static var allCases: [ShortcutCommand] {
        let all: [ShortcutCommand] = [.newAgent, .switchFace, .newTab, .newTerminalInHome, .closeTab, .putAwayTab, .snoozeTab, .renameTab, .moveTabUp, .moveTabDown,
                                      .tabBack, .tabForward,
                                      .splitBeside, .showOneSide, .leftSide, .rightSide, .overview, .jumpInProject,
                                      .searchSessions, .addProject, .toggleSidebar, .toggleInspector, .showImages, .focus,
                                      .textBigger, .textSmaller, .textActualSize, .findInTerminal, .runCommand,
                                      .pickToChange, .floatingPanels, .chooseLayout, .screenshot]
        return PartsRunnerClient.isAvailable ? all : all.filter { ![.pickToChange, .floatingPanels, .chooseLayout].contains($0) }
    }

    var title: String {
        switch self {
        case .newAgent: "New agent"
        case .switchFace: "Switch Chat and Terminal"
        case .newTab: "New tab"
        case .newTerminalInHome: "New Terminal in Home"
        case .closeTab: "Close tab"
        case .putAwayTab: "Put away tab"
        case .snoozeTab: "Snooze tab until tomorrow"
        case .renameTab: "Rename tab"
        case .moveTabUp: "Move tab up"
        case .moveTabDown: "Move tab down"
        case .tabBack: "Back"
        case .tabForward: "Forward"
        case .splitBeside: "New Terminal beside"
        case .showOneSide: "Show one side"
        case .leftSide: "Left side"
        case .rightSide: "Right side"
        case .overview: "Overview"
        case .jumpInProject: "Search or run a command"
        case .searchSessions: Unfinished.searchTitle
        case .addProject: "Add project"
        case .toggleSidebar: "Show the sidebar"
        case .toggleInspector: "Show the inspector"
        case .showImages: "Show images"
        case .focus: "Focus"
        case .textBigger: "Bigger text"
        case .textSmaller: "Smaller text"
        case .textActualSize: "Actual size"
        case .findInTerminal: "Find in the terminal"
        case .runCommand: "Run a saved command"
        case .pickToChange: "Pick what to change"
        case .floatingPanels: "Show or hide floating panels"
        case .chooseLayout: "Choose a layout"
        case .screenshot: "Take a screenshot"
        }
    }

    /// "Agents", "Tabs", "Split" or "Window".
    var section: String {
        switch self {
        case .newAgent, .switchFace: "Agents"
        case .newTab, .newTerminalInHome, .closeTab, .putAwayTab, .snoozeTab, .renameTab, .moveTabUp, .moveTabDown, .tabBack, .tabForward,
             .findInTerminal, .runCommand: "Tabs"
        case .splitBeside, .showOneSide, .leftSide, .rightSide: "Split"
        case .overview, .jumpInProject, .searchSessions, .addProject, .toggleSidebar, .toggleInspector, .showImages, .focus,
             .textBigger, .textSmaller, .textActualSize, .pickToChange, .floatingPanels, .chooseLayout, .screenshot: "Window"
        }
    }

    var defaultCombo: KeyCombo {
        switch self {
        case .newAgent: .cmd("n")
        case .switchFace: .cmd("e")
        case .newTab: .cmd("t")
        case .newTerminalInHome: .cmd("t", option: true)
        case .closeTab: .cmd("w")
        // The start banner's Dismiss keeps ⌘. while it shows (S5), as its ⌘R comes before Rename.
        case .putAwayTab: .cmd(".")
        case .snoozeTab: .cmd(".", option: true)
        case .renameTab: .cmd("r")
        case .moveTabUp: .cmd("up", option: true)
        case .moveTabDown: .cmd("down", option: true)
        // Xcode's: ⌘[ and ⌘] are the pair's sides, and ⌃- is undo in Claude Code's prompt.
        case .tabBack: KeyCombo(key: "left", command: true, control: true)
        case .tabForward: KeyCombo(key: "right", command: true, control: true)
        case .splitBeside: .cmd("d")
        case .showOneSide: .cmd("return", shift: true)
        case .leftSide: .cmd("[")
        case .rightSide: .cmd("]")
        case .overview: .cmd("1")
        case .jumpInProject: .cmd("k")
        case .searchSessions: .cmd("f", shift: true)
        case .addProject: .cmd("o", shift: true)
        // ⌘0 is Actual Size, as in every Mac terminal (Figma TS1); Show Sidebar is Finder's and Mail's ⌃⌘S.
        case .toggleSidebar: KeyCombo(key: "s", command: true, control: true)
        case .toggleInspector: .cmd("0", option: true)
        case .showImages: .cmd("i", shift: true)
        case .focus: KeyCombo(key: "0", command: true, control: true)
        // ⌘+ is the = key: ⇧⌘= (and a layout's own + key) run it too (`WorkspaceWindowController.handleKey`).
        case .textBigger: .cmd("=")
        case .textSmaller: .cmd("-")
        case .textActualSize: .cmd("0")
        case .findInTerminal: .cmd("f")
        // ⌘R is Rename (and the start banner's Try again); ⇧⌘R is free in every Mac terminal Coral checked.
        case .runCommand: .cmd("r", shift: true)
        case .pickToChange: .cmd("e", shift: true)
        case .floatingPanels: .cmd("f", option: true)
        case .chooseLayout: KeyCombo(key: "l", shift: true, control: true)
        // Heard in every app (`ScreenshotKey`), as ⇧⌘4 is.
        case .screenshot: KeyCombo(key: "s", command: true, shift: true, control: true)
        }
    }

    /// The section titles in page order.
    static let sections = ["Agents", "Tabs", "Split", "Window"]
}

/// The shortcuts in force: the defaults with the user's changes on top. Pure.
enum ShortcutMap {
    /// What the result of a clash check names.
    enum Clash: Equatable { case none, command(ShortcutCommand), reserved(String) }

    /// Keys the app and macOS keep, with their names: the standard menu keys, the window's fixed keys that aren't on
    /// the Shortcuts page (taking one would quietly break it), and the shell's own control keys, which must always
    /// reach the program running in the tab. Never a page command's default.
    static let reserved: [KeyCombo: String] = {
        var keys: [KeyCombo: String] = [
            .cmd("q"): "Quit", .cmd("q", option: true): "Quit the other way", .cmd("h"): "Hide", .cmd("m"): "Minimize", .cmd(","): "Settings",
            .cmd("c"): "Copy", .cmd("v"): "Paste", .cmd("x"): "Cut", .cmd("a"): "Select all",
            .cmd("z"): "Undo", .cmd("z", shift: true): "Redo",
            .cmd("t", shift: true): "Recently closed",
            // Edit › Find's own keys, with ⌘F's find bar.
            .cmd("g"): "Find next", .cmd("g", shift: true): "Find previous",
            KeyCombo(key: "tab", control: true): "Next tab",
            KeyCombo(key: "tab", shift: true, control: true): "Previous tab",
            KeyCombo(key: "c", control: true): "Interrupt", KeyCombo(key: "d", control: true): "End of input",
            KeyCombo(key: "z", control: true): "Suspend", KeyCombo(key: "\\", control: true): "Quit signal",
        ]
        for digit in 1...9 { keys[KeyCombo(key: "\(digit)", control: true)] = "Jump to a project" }
        return keys
    }()

    /// The combo in force: the override, else the default. An override equal to the default is never stored.
    static func combo(_ c: ShortcutCommand, overrides: [String: KeyCombo]) -> KeyCombo {
        overrides[c.rawValue] ?? c.defaultCombo
    }

    /// The keys in force for `c` as shown ("⌘T"), with the person's own shortcuts.
    @MainActor
    static func shown(_ c: ShortcutCommand) -> String {
        combo(c, overrides: TerminalSettings.shared.shortcuts).shown
    }

    /// The command already using `combo`, other than `except`; reserved app keys report as `.reserved(title)`.
    static func clash(_ combo: KeyCombo, except: ShortcutCommand, overrides: [String: KeyCombo]) -> Clash {
        if let name = reserved[combo] { return .reserved(name) }
        for other in ShortcutCommand.allCases where other != except {
            if Self.combo(other, overrides: overrides) == combo { return .command(other) }
        }
        return .none
    }

    /// Sets `c` to `combo`, removing the override when it equals the default. A clash with another command
    /// swaps: that command gets `c`'s old combo. A reserved clash changes nothing and returns false.
    @discardableResult
    static func set(_ c: ShortcutCommand, to combo: KeyCombo, overrides: inout [String: KeyCombo]) -> Bool {
        let old = Self.combo(c, overrides: overrides)
        switch clash(combo, except: c, overrides: overrides) {
        case .reserved:
            return false
        case .command(let other):
            store(other, old, in: &overrides)
        case .none:
            break
        }
        store(c, combo, in: &overrides)
        return true
    }

    /// Shortcuts stored by what their key types ("ל", from before keys were named by the layout, or written that way
    /// in `keys.json`) under the key's name, which `name` gives when it has another one (`KeyLayout.name`). The
    /// usual rules for reserved keys and clashes come after, on the names.
    static func named(_ overrides: [String: KeyCombo],
                      name: (_ typed: Character, _ commandHeld: Bool) -> String?) -> [String: KeyCombo] {
        overrides.mapValues { combo in
            guard combo.key.count == 1, let typed = combo.key.first, !typed.isASCII,
                  let key = name(typed, combo.command) else { return combo }
            var named = combo
            named.key = key
            return named
        }
    }

    private static func store(_ c: ShortcutCommand, _ combo: KeyCombo, in overrides: inout [String: KeyCombo]) {
        overrides[c.rawValue] = combo == c.defaultCombo ? nil : combo
    }
}
