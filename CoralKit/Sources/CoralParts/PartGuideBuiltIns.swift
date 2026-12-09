import Foundation

// What Coral Terminal already does (the user, 2026-11-19: "we need a list of coral's already built features ... it
// might be just a toggle the agent can turn on/off"): `CORAL.md`, written beside the guide on every start from the
// app's own lists (its Settings rows, its ⌘K commands, its shortcuts), so an agent asked for tabs on top switches
// Coral's own instead of building a copy of it.

extension PartGuide {
    /// Beside `AGENTS.md`: what Coral already does, and what an agent may switch itself.
    public static let builtInsFile = "CORAL.md"

    /// One thing Coral already does.
    public struct BuiltIn: Equatable, Sendable {
        /// Its name as the person sees it: "Show tabs", "New agent".
        public var name: String
        /// Where the person finds it: "Settings › Appearance", "⌘K", "the top bar".
        public var place: String
        /// One line on what it does, when the name doesn't say it.
        public var detail: String?
        /// Its keys, as the window shows them: "⌘N".
        public var keys: String?
        /// The heading under "Switches you can make" that says how an agent switches it; nil: only the person can.
        public var switchedBy: String?

        public init(name: String, place: String, detail: String? = nil, keys: String? = nil, switchedBy: String? = nil) {
            self.name = name
            self.place = place
            self.detail = detail
            self.keys = keys
            self.switchedBy = switchedBy
        }
    }

    /// A shortcut `keys.json` can set: its id, what it does and its keys now.
    public struct ShortcutID: Equatable, Sendable {
        public var id: String
        public var title: String
        public var keys: String

        public init(id: String, title: String, keys: String) {
            self.id = id
            self.title = title
            self.keys = keys
        }
    }

    /// What `CORAL.md` lists, from the app.
    public struct BuiltIns: Equatable, Sendable {
        /// Settings rows, in the window's order.
        public var settings: [BuiltIn]
        /// ⌘K's commands.
        public var commands: [BuiltIn]
        /// What is neither a setting nor a command.
        public var features: [BuiltIn]
        /// Coral's own layouts, as `layout.json` names them: tabs on the side first, then tabs on top.
        public var sideLayout: String
        public var topLayout: String
        public var shortcuts: [ShortcutID]

        public init(settings: [BuiltIn], commands: [BuiltIn], features: [BuiltIn], sideLayout: String, topLayout: String, shortcuts: [ShortcutID]) {
            self.settings = settings
            self.commands = commands
            self.features = features
            self.sideLayout = sideLayout
            self.topLayout = topLayout
            self.shortcuts = shortcuts
        }
    }

    /// The headings of "Switches you can make", as `BuiltIn.switchedBy` names them.
    public static let tabsSwitch = "Tabs on the side or on top"
    public static let keysSwitch = "Keyboard shortcuts"

    /// What the guide and the skill say before anything else: read `CORAL.md` first.
    public static let builtInsLine = "Before you make anything, read `\(builtInsFile)` beside this file: what Coral Terminal already does. When the person asks for one of those, don't make a mod: switch it as that file says, or tell them where it is. Make a mod only for what Coral doesn't do, or for Coral's own made different from what a setting gives."

    public static func builtInsMarkdown(_ list: BuiltIns, configAPI: Int) -> String {
        var out = """
        # What Coral Terminal already does

        Coral Terminal writes this file on every start, from its own Settings, commands and shortcuts. Don't edit it: edits are replaced.

        Read it before you make anything. When the person asks for something listed here:

        - It says **you can switch it**: switch it as "Switches you can make" says, then tell them what you switched and how they switch it back. Don't make a mod for it.
        - Otherwise: don't make a mod for it. Tell them where it is, in the words here ("Settings › Appearance › Show tabs").
        - They want Coral's own made different from what a setting or a command gives ("tabs on top, but only agent tabs", "the tab bar in neon"): that is a mod. Say in one line that Coral has the plain version, then make what they asked.

        ## Switches you can make

        Each is a file beside `mods/`, read again within a moment of a save. History keeps the change, so the person can undo it.

        ### \(tabsSwitch)

        `layout.json` names the layout in use. Tabs on the side: `{ "api": \(configAPI), "layout": "\(list.sideLayout)" }`. Tabs on top: `{ "api": \(configAPI), "layout": "\(list.topLayout)" }`. Both are Coral's own: never copy one into `layouts/` to get this. When `layout.json` names any other layout, that is one the person picked: ask before you replace it.

        ### \(keysSwitch)

        `keys.json`: `{ "api": \(configAPI), "keys": { "<id>": "cmd+shift+k" } }`. Keep every entry already there and add or change only what was asked. Keys are `ctrl`, `opt`, `shift`, `cmd` in that order, then one key in lowercase (a letter, a digit, a mark, or `up`, `down`, `left`, `right`, `return`, `tab`, `space`, `delete`), with `cmd` or `ctrl` in every one. A key another command already has, or one macOS keeps (⌘Q), doesn't apply: Settings › Keyboard shortcuts says why. The ids:


        """
        for shortcut in list.shortcuts {
            out += "- `\(shortcut.id)`: \(shortcut.title)\(shortcut.keys.isEmpty ? "" : " (default \(shortcut.keys))")\n"
        }
        out += "\n## Settings\n\nOnly the person changes these, in Settings (⌘,), unless one says you can switch it.\n\n"
        out += lines(list.settings, grouped: true)
        out += "\n## Commands\n\nThe person runs each from ⌘K, or by its keys.\n\n"
        out += lines(list.commands, grouped: false)
        out += "\n## Also built in\n\n"
        out += lines(list.features, grouped: false)
        return out
    }

    private static func lines(_ items: [BuiltIn], grouped: Bool) -> String {
        var out = ""
        var place: String?
        for item in items {
            if grouped, item.place != place {
                if place != nil { out += "\n" }
                out += "### \(item.place)\n\n"
                place = item.place
            }
            var line = "- **\(item.name)**"
            if let keys = item.keys, !keys.isEmpty { line += " (\(keys))" }
            if !grouped { line += ", \(item.place)" }
            if let detail = item.detail, !detail.isEmpty { line += ": \(detail)" }
            if let how = item.switchedBy { line += " **You can switch it:** \"\(how)\"." }
            out += line + "\n"
        }
        return out
    }
}
