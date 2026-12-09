import Foundation

/// `keys.json` in the config folder (F.7): the person's own shortcuts, by command, as they'd write them.
///
///     { "api": 1, "keys": { "newTab": "cmd+t", "toggleSidebar": "ctrl+cmd+s" } }
///
/// Only changed commands are listed; a missing one keeps its default. Keys are `ctrl`, `opt`, `shift` and `cmd`
/// (`control`, `option`, `alt`, `command` work too) and then one key: a letter, digit or unshifted symbol as the key
/// cap shows it, or up, down, left, right, return, tab, space, delete. A shortcut needs cmd or ctrl, so it never steals
/// typing, and keeps the rules Settings keeps (`check`). Ids this version doesn't know, and shortcuts that don't apply,
/// are kept as written, so a newer version's keys and the person's own words survive a save.
enum KeysFile {

    struct Contents: Equatable {
        /// By `ShortcutCommand.rawValue`.
        var keys: [String: KeyCombo] = [:]
        /// Ids this version doesn't know, as written.
        var other: [String: String] = [:]
    }

    /// Nil when it isn't a keys file this version can read (not JSON, another `api`, a value that isn't a shortcut).
    static func decode(_ data: Data) -> Contents? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], readsAPI(object),
              let keys = object["keys"] as? [String: Any] ?? (object["keys"] == nil ? [:] : nil) else { return nil }
        var contents = Contents()
        for (id, value) in keys {
            guard let text = value as? String else { return nil }
            if ShortcutCommand(rawValue: id) == nil {
                contents.other[id] = text
            } else {
                guard let combo = combo(text) else { return nil }
                contents.keys[id] = combo
            }
        }
        return contents
    }

    static func encode(_ contents: Contents) -> Data {
        var keys = contents.other
        for (id, combo) in contents.keys { keys[id] = text(combo) }
        return configJSON(["api": configAPI, "keys": keys])
    }

    /// What applies, by the rules Settings › Keyboard shortcuts keeps: not a key the app or macOS keeps
    /// (`ShortcutMap.reserved`), and no two commands on the same keys (a later command in the page's order gives way;
    /// a swap is fine). One that doesn't apply moves to `other`, as written, with a note for its row. One equal to its
    /// default is kept as written and needs no note.
    static func check(_ contents: Contents) -> (contents: Contents, notes: [String: String]) {
        var keys = contents.keys
        var other = contents.other
        var notes: [String: String] = [:]
        func setAside(_ command: ShortcutCommand, _ note: String) {
            guard let combo = keys.removeValue(forKey: command.rawValue) else { return }
            other[command.rawValue] = text(combo)
            notes[command.rawValue] = note
        }
        for command in ShortcutCommand.allCases {
            guard let combo = keys[command.rawValue] else { continue }
            if combo == command.defaultCombo {
                keys[command.rawValue] = nil
                other[command.rawValue] = text(combo)
            } else if let title = ShortcutMap.reserved[combo] {
                setAside(command, "keys.json: \(title) keeps \(combo.shown).")
            }
        }
        // Each pass gives way on one clash; giving way brings back a default, which may clash in turn.
        while let clash = firstClash(keys) {
            let shown = ShortcutMap.combo(clash.loser, overrides: keys).shown
            setAside(clash.loser, "keys.json: \(clash.winner.title) already uses \(shown).")
        }
        return (Contents(keys: keys, other: other), notes)
    }

    /// Two commands on the same keys, at least one of them from the file: that one gives way (the later one when both
    /// are). Two defaults never clash with each other here, so each answer removes a file entry and the loop ends.
    private static func firstClash(_ keys: [String: KeyCombo]) -> (winner: ShortcutCommand, loser: ShortcutCommand)? {
        let all = ShortcutCommand.allCases
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] {
                guard ShortcutMap.combo(a, overrides: keys) == ShortcutMap.combo(b, overrides: keys) else { continue }
                if keys[b.rawValue] != nil { return (a, b) }
                if keys[a.rawValue] != nil { return (b, a) }
            }
        }
        return nil
    }

    /// "ctrl+opt+shift+cmd+t", in the order macOS menus show them.
    static func text(_ combo: KeyCombo) -> String {
        var parts: [String] = []
        if combo.control { parts.append("ctrl") }
        if combo.option { parts.append("opt") }
        if combo.shift { parts.append("shift") }
        if combo.command { parts.append("cmd") }
        parts.append(combo.key)
        return parts.joined(separator: "+")
    }

    /// "cmd+shift+K" → ⇧⌘K. Nil for anything else: no key, a key twice, an unknown name, or neither cmd nor ctrl.
    /// A mod's keys (`modKeys`) may also be ⌥ alone with a key (`optionAlone`), and may name `esc` (`escape`) so the
    /// way home and Esc can be named when refused.
    static func combo(_ text: String, optionAlone: Bool = false, escape: Bool = false) -> KeyCombo? {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, parts.count >= 2, text.utf8.count <= 64 else { return nil }
        var combo = KeyCombo(key: escape && last == "esc" ? "escape" : last)
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": guard !combo.command else { return nil }; combo.command = true
            case "ctrl", "control": guard !combo.control else { return nil }; combo.control = true
            case "opt", "option", "alt": guard !combo.option else { return nil }; combo.option = true
            case "shift": guard !combo.shift else { return nil }; combo.shift = true
            default: return nil
            }
        }
        var named: Set = ["up", "down", "left", "right", "return", "tab", "space", "delete"]
        if escape { named.insert("escape") }
        // A key press reports the key cap's own character, never a shifted one ("+", "?"), which could never match.
        let shifted = Set(#"~!@#$%^&*()_+{}|:"<>?"#)
        // Nor does it report a control character: Esc is no key a shortcut can use (`ResetKey`).
        let control = CharacterSet.controlCharacters
        guard combo.command || combo.control || (optionAlone && combo.option), named.contains(combo.key)
              || (combo.key.count == 1 && !combo.key.contains(where: { shifted.contains($0) || $0.isWhitespace
                                                                    || $0.isUppercase })
                  && !combo.key.unicodeScalars.contains(where: control.contains))
        else { return nil }
        return combo
    }
}

// MARK: Mods' commands (docs/39 section 5, Lane D)

extension KeysFile {
    /// A mod's command as `keys.json` names it, `<mod>.<name>`: the mod's folder id (`PartFiles.isID`, which has no dot)
    /// and the command's name as `mod.json` gives it (a letter, then letters, digits and `_`, at most 32). Nil for any
    /// other id: it binds nothing, and the file keeps it as written, so a newer Coral's ids and the person's own words
    /// survive a save.
    static func modCommand(_ id: String) -> (mod: String, name: String)? {
        guard let dot = id.firstIndex(of: ".") else { return nil }
        let mod = String(id[..<dot]), name = String(id[id.index(after: dot)...])
        guard PartFiles.isID(mod), let first = name.first, first.isASCII, first.isLetter, name.count <= 32,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
        return (mod, name)
    }

    /// What a mod's keys say, as the person wrote them in `keys.json` or the mod suggested them in `mod.json`.
    enum ModKeys: Equatable {
        /// `""` or `"none"`: no keys, by the person's word.
        case none
        case keys(KeyCombo)
        /// Not keys this Coral reads.
        case unreadable
    }

    /// `"ctrl+shift+i"` → ⌃⇧I, in the words `combo` reads. Unlike Coral's own shortcuts, ⌥ alone with a key is read
    /// too (the person may give a mod one on purpose), and so is `esc`, so the way home and Esc are named when refused
    /// (`ModKeyCommands.reserved`). Whether the keys may bind is `ModKeyCommands`'s to say, never this parser's.
    static func modKeys(_ text: String) -> ModKeys {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.lowercased() == "none" { return .none }
        return combo(trimmed, optionAlone: true, escape: true).map { .keys($0) } ?? .unreadable
    }

    /// The words `modKeys` reads back: `text` with `esc` for Esc.
    static func modText(_ combo: KeyCombo) -> String {
        var plain = combo
        if plain.key == "escape" { plain.key = "esc" }
        return text(plain)
    }
}

/// `layout.json` in the config folder (F.7): which layout the window uses, by name.
///
///     { "api": 1, "layout": "tabs-on-top" }
///
/// `coral` (tabs on the side) and `tabs-on-top` are Coral's own; any other name is a layout file in `layouts/`
/// (L9), which a build with views shows and one without leaves in the file.
enum LayoutFile {
    /// What the file says: one of Coral's own two, or a layout of the folder by its file's name.
    enum Choice: Equatable {
        case own(TerminalSettings.TabsPlacement)
        case named(String)
    }

    static func name(_ placement: TerminalSettings.TabsPlacement) -> String {
        switch placement {
        case .side: "coral"
        case .top: "tabs-on-top"
        }
    }

    /// Nil when it isn't a layout file this version can read, or the name is none a file in `layouts/` can have.
    static func decode(_ data: Data) -> Choice? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], readsAPI(object),
              let name = object["layout"] as? String else { return nil }
        if let placement = TerminalSettings.TabsPlacement.allCases.first(where: { self.name($0) == name }) { return .own(placement) }
        // A name no layout file can have but one herdr's may (`Pull-Requests`) is followed too: the list then says why
        // it shows Coral's own (`YoursLayout`), where a file that isn't read would say nothing of the name.
        return PartFiles.isID(name) || PartFiles.isMisnamedLayout(name) ? .named(name) : nil
    }

    static func encode(_ choice: Choice) -> Data {
        let name = switch choice {
        case .own(let placement): name(placement)
        case .named(let name): name
        }
        return configJSON(["api": configAPI, "layout": name])
    }
}

/// The config files' format version.
/// The `api` both config files say (CORAL.md tells agents to write it).
let configAPI = 1

/// A config file this version reads: no `api`, or `api` 1 as a whole number.
private func readsAPI(_ object: [String: Any]) -> Bool {
    guard let value = object["api"] else { return true }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
    return number.intValue == configAPI && number.doubleValue == Double(configAPI)
}

/// Pretty, sorted JSON with a final newline, as a person would keep it.
private func configJSON(_ object: [String: Any]) -> Data {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    return data + Data("\n".utf8)
}
