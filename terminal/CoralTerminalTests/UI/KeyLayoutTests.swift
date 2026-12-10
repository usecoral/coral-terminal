import AppKit
import Carbon
import XCTest
@testable import CoralTerminal

/// A shortcut's key is named by the keyboard layout's ⌘ level (`KeyLayout`), so ⌘K is the key marked K on a Hebrew,
/// Russian, Arabic or Greek layout. Read from the layouts macOS ships, without selecting any of them.
@MainActor
final class KeyLayoutTests: XCTestCase {
    /// The ANSI key codes of the letters, the digits and the punctuation the default shortcuts and the reserved
    /// keys use.
    private static let keys: [(name: String, code: UInt16)] = [
        ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9), ("b", 11),
        ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("i", 34), ("p", 35),
        ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46),
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29),
        (",", 43), (".", 47), ("[", 33), ("]", 30), ("\\", 42),
    ]

    private func layout(_ id: String) throws -> TISInputSource {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(id)"] as CFDictionary
        let found = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(found?.first, "macOS has no \(id) layout")
    }

    /// A key's name on `layout`, with ⌘ held or not, and no Latin layout to fall back to.
    private func name(_ code: UInt16, on layout: TISInputSource, command: Bool = true) -> String? {
        KeyLayout.shortcutKey(commandHeld: command,
                              command: KeyLayout.character(code: code, command: true, layout: layout),
                              plain: KeyLayout.character(code: code, command: false, layout: layout), latin: { nil })
    }

    private func keyDown(_ code: UInt16, _ mods: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code))
    }

    func testTheRule() {
        func key(_ command: String?, _ plain: String?, held: Bool = true, latin: String? = nil) -> String? {
            KeyLayout.shortcutKey(commandHeld: held, command: command, plain: plain, latin: { latin })
        }
        XCTAssertEqual(key("k", "k"), "k")
        XCTAssertEqual(key("k", "ל"), "k", "Hebrew: ⌘ gives the Latin letter")
        XCTAssertEqual(key("K", "ל"), "k", "lowercased")
        XCTAssertEqual(key("[", "]"), "[", "Hebrew types the mirrored bracket")
        XCTAssertEqual(key("k", "t"), "k", "Dvorak – QWERTY ⌘: the ⌘ level is the layout's own choice")
        XCTAssertEqual(key("t", "t"), "t", "Dvorak")
        XCTAssertEqual(key(nil, "k"), "k")
        XCTAssertEqual(key("ל", "ל", latin: "k"), "k", "no Latin level at all: the Latin layout beside it")
        XCTAssertEqual(key("ü", "ü", latin: "ü"), "ü", "ASCII nowhere: its own character")
        XCTAssertEqual(key("ü", "ü"), "ü")
        XCTAssertEqual(key("&", "&"), "&", "AZERTY's digit row")
        XCTAssertNil(key(nil, nil))
        XCTAssertNil(key("", " "))
        XCTAssertNil(key("\u{1B}", "\u{1B}", latin: "\r"))
        // Without ⌘ a key is what it types (J in the changes pane, ⌃C as the terminal reads it), and its ⌘ letter
        // only where it types none of ours.
        XCTAssertEqual(key("c", "j", held: false), "j", "Dvorak – QWERTY ⌘")
        XCTAssertEqual(key("k", "ל", held: false), "k", "Hebrew")
        XCTAssertEqual(key("ל", "ל", held: false, latin: "k"), "k")
        XCTAssertEqual(key(nil, "k", held: false), "k")
    }

    func testTheLatinLayoutIsOnlyAskedWhenTheKeyHasNoASCII() {
        var asked = 0
        for held in [true, false] {
            _ = KeyLayout.shortcutKey(commandHeld: held, command: "k", plain: "ל", latin: { asked += 1; return "x" })
            _ = KeyLayout.shortcutKey(commandHeld: held, command: "ל", plain: "k", latin: { asked += 1; return "x" })
        }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(KeyLayout.shortcutKey(commandHeld: true, command: "ל", plain: "ל", latin: { asked += 1; return "x" }), "x")
        XCTAssertEqual(asked, 1)
    }

    /// With ⌘, each key is the one marked with that character, on the layouts that type other letters.
    func testLayoutsWithTheirOwnLettersNameKeysInLatin() throws {
        for id in ["Hebrew", "Hebrew-QWERTY", "Hebrew-PC", "Russian", "Arabic", "Greek", "DVORAK-QWERTYCMD", "ABC", "US"] {
            let layout = try layout(id)
            for key in Self.keys {
                XCTAssertEqual(name(key.code, on: layout), key.name, "\(id), key code \(key.code)")
            }
        }
    }

    /// The keys the window reads without ⌘ (J K N P C U V in the changes, ⇧H and E for a hand off, ⌥D, ⌃ with a
    /// digit) and the shell's reserved ⌃C ⌃D ⌃Z ⌃\ are the keys marked so on those layouts too.
    func testKeysReadWithoutCommandKeepTheirNames() throws {
        let used: Set = ["j", "k", "n", "p", "c", "u", "v", "h", "e", "d", "z", "\\",
                         "1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        for id in ["Hebrew", "Hebrew-QWERTY", "Hebrew-PC", "Russian", "Arabic", "Greek", "ABC", "US"] {
            let layout = try layout(id)
            for key in Self.keys where used.contains(key.name) {
                XCTAssertEqual(name(key.code, on: layout, command: false), key.name, "\(id), key code \(key.code)")
            }
        }
    }

    /// What the fix is for: alone, these keys type something else, which is what a shortcut used to be read by.
    func testWhatTheKeysTypeAloneIsNotTheirName() throws {
        let hebrew = try layout("Hebrew")
        XCTAssertEqual(KeyLayout.character(code: 40, command: false, layout: hebrew), "ל")
        XCTAssertEqual(KeyLayout.character(code: 40, command: true, layout: hebrew), "k")
        XCTAssertEqual(KeyLayout.character(code: 33, command: false, layout: hebrew), "]", "the key marked [")
        XCTAssertEqual(KeyLayout.character(code: 12, command: false, layout: hebrew), "/", "the key marked Q")
        XCTAssertEqual(KeyLayout.character(code: 40, command: false, layout: try layout("Russian")), "л")
        XCTAssertEqual(KeyLayout.character(code: 40, command: false, layout: try layout("DVORAK-QWERTYCMD")), "t")
    }

    /// A layout that keeps its own letters under ⌘ keeps them as names: Dvorak's T is where QWERTY has K. One that
    /// moves them under ⌘ only has both: ⌘C on the QWERTY key, a plain J where it types j.
    func testALatinLayoutKeepsItsOwnNames() throws {
        XCTAssertEqual(name(40, on: try layout("Dvorak")), "t")
        XCTAssertEqual(name(40, on: try layout("Dvorak"), command: false), "t")
        XCTAssertEqual(name(12, on: try layout("French")), "a")
        XCTAssertEqual(name(18, on: try layout("French")), "&")
        XCTAssertEqual(name(33, on: try layout("German")), "ü")
        let both = try layout("DVORAK-QWERTYCMD")
        XCTAssertEqual(name(8, on: both), "c")
        XCTAssertEqual(name(8, on: both, command: false), "j")
        XCTAssertEqual(name(34, on: both, command: false), "c", "⌃C where the terminal reads it")
    }

    /// The name an event gets is the rule over the layout in use, whichever layout this Mac is on now: the layouts
    /// above are read the way AppKit reads the one in use.
    func testAnEventIsNamedByTheLayoutInUse() throws {
        let current = try XCTUnwrap(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
        for key in Self.keys {
            for mods: NSEvent.ModifierFlags in [.command, [.command, .shift], .control, .option, .shift, []] {
                let expected = name(key.code, on: current, command: mods.contains(.command))
                let event = try keyDown(key.code, mods)
                if let expected, expected.first?.isASCII == true {
                    XCTAssertEqual(event.shortcutKey, expected, "key code \(key.code), modifiers \(mods.rawValue)")
                } else {
                    XCTAssertFalse(event.shortcutKey.isEmpty, "key code \(key.code)")
                }
            }
        }
    }

    func testKeysWithNoCharacterHaveNoName() throws {
        XCTAssertEqual(try keyDown(49, .command).shortcutKey, "", "Space")
        XCTAssertEqual(try keyDown(36, .command).shortcutKey, "", "Return")
        XCTAssertEqual(try keyDown(53, []).shortcutKey, "", "Esc")
        let flags = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .command,
                                                   timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                                   charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
        XCTAssertEqual(flags.shortcutKey, "")
    }

    // MARK: Shortcuts stored by what their key types

    func testTheKeyThatTypesALetterHasAName() throws {
        let hebrew = [try layout("Hebrew")]
        XCTAssertEqual(KeyLayout.name(ofKeyTyping: "ל", commandHeld: true, in: hebrew), "k")
        XCTAssertEqual(KeyLayout.name(ofKeyTyping: "ב", commandHeld: false, in: hebrew), "c")
        XCTAssertEqual(KeyLayout.name(ofKeyTyping: "л", commandHeld: true, in: [try layout("US"), try layout("Russian")]), "k")
        XCTAssertNil(KeyLayout.name(ofKeyTyping: "ל", commandHeld: true, in: [try layout("US")]), "no layout here types it")
        XCTAssertNil(KeyLayout.name(ofKeyTyping: "ü", commandHeld: true, in: [try layout("German")]), "ü is its own name")
        XCTAssertNil(KeyLayout.name(ofKeyTyping: "ל", commandHeld: true, in: []))
    }

    /// "⌘ל", stored before keys had names or written so in `keys.json`, becomes ⌘K, and the usual rules then apply
    /// to it: a reserved key stays the app's or the shell's, and two commands never share keys.
    func testStoredShortcutsGetTheirKeysNames() throws {
        let hebrew = [try layout("Hebrew")]
        let name: (Character, Bool) -> String? = { KeyLayout.name(ofKeyTyping: $0, commandHeld: $1, in: hebrew) }
        let stored: [String: KeyCombo] = [
            "renameTab": .cmd("ח"), "newTab": .cmd("ל"), "newAgent": KeyCombo(key: "ב", control: true),
            "closeTab": .cmd("j", shift: true), "focus": .cmd("ü"), "overview": .cmd("up", option: true),
        ]
        let named = ShortcutMap.named(stored, name: name)
        XCTAssertEqual(named, [
            "renameTab": .cmd("j"), "newTab": .cmd("k"), "newAgent": KeyCombo(key: "c", control: true),
            "closeTab": .cmd("j", shift: true), "focus": .cmd("ü"), "overview": .cmd("up", option: true),
        ])
        let checked = KeysFile.check(.init(keys: named))
        XCTAssertEqual(checked.contents.keys["renameTab"], .cmd("j"), "a free key applies")
        XCTAssertNil(checked.contents.keys["newAgent"], "⌃C is the shell's")
        XCTAssertEqual(checked.notes["newAgent"], "keys.json: Interrupt keeps ⌃C.")
        XCTAssertNil(checked.contents.keys["newTab"], "⌘K is Search or run a command's")
        XCTAssertNotNil(checked.notes["newTab"])
        XCTAssertEqual(ShortcutMap.named(stored, name: { _, _ in nil }), stored)
    }
}
