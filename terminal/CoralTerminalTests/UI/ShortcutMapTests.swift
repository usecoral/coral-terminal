import AppKit
import XCTest
@testable import CoralTerminal

/// The Settings window's shortcuts (T1.6, ST6): how combos show and store, defaults, swaps and reserved keys.
final class ShortcutMapTests: XCTestCase {
    func testShown() {
        XCTAssertEqual(KeyCombo.cmd("up", option: true).shown, "⌥⌘↑")
        XCTAssertEqual(KeyCombo.cmd("f", shift: true).shown, "⇧⌘F")
        XCTAssertEqual(KeyCombo(key: "1", control: true).shown, "⌃1")
        XCTAssertEqual(KeyCombo.cmd(",").shown, "⌘,")
        XCTAssertEqual(KeyCombo(key: "space", command: true, shift: true, option: true, control: true).shown, "⌃⌥⇧⌘Space")
        XCTAssertEqual(KeyCombo.cmd("delete").shown, "⌘⌫")
        XCTAssertEqual(KeyCombo.cmd("f", shift: true).spoken, "Command Shift F")
    }

    func testCodableRoundTrip() throws {
        let combo = KeyCombo(key: "down", command: true, option: true)
        let data = try JSONEncoder().encode([ShortcutCommand.moveTabDown.rawValue: combo])
        XCTAssertEqual(try JSONDecoder().decode([String: KeyCombo].self, from: data), ["moveTabDown": combo])
    }

    /// The letter is whatever the layout in use names key code 40 ("k", or Dvorak's "t"), so this holds whichever
    /// layout the Mac is on; that it is "k" on a Hebrew layout is `KeyLayoutTests`'.
    @MainActor
    func testFromEvent() throws {
        func event(_ chars: String, code: UInt16, _ mods: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        let k = try event("k", code: 40, .command).shortcutKey
        XCTAssertEqual(KeyCombo(event: try event("k", code: 40, .command)), .cmd(k))
        XCTAssertEqual(KeyCombo(event: try event("K", code: 40, [.command, .shift])), .cmd(k, shift: true))
        // Without ⌘ the key is what it types, which "Dvorak – QWERTY ⌘" keeps apart from its ⌘ letter.
        let typed = try event("k", code: 40, .control).shortcutKey
        XCTAssertEqual(KeyCombo(event: try event("k", code: 40, .control)), KeyCombo(key: typed, control: true))
        XCTAssertEqual(KeyCombo(event: try event("", code: 126, [.command, .option])), .cmd("up", option: true))
        XCTAssertEqual(KeyCombo(event: try event(" ", code: 49, .command)), .cmd("space"))
        XCTAssertNil(KeyCombo(event: try event("k", code: 40, [])), "needs ⌘ or ⌃")
        XCTAssertNil(KeyCombo(event: try event("K", code: 40, .shift)), "needs ⌘ or ⌃")
        XCTAssertNil(KeyCombo(event: try event("", code: 53, .command)), "Esc has no name")
    }

    func testDefaults() {
        XCTAssertEqual(ShortcutMap.combo(.searchSessions, overrides: [:]), .cmd("f", shift: true))
        XCTAssertEqual(ShortcutMap.combo(.toggleSidebar, overrides: [:]), KeyCombo(key: "s", command: true, control: true))
        XCTAssertEqual(ShortcutMap.combo(.textActualSize, overrides: [:]), .cmd("0"))
        XCTAssertEqual(ShortcutCommand.allCases.filter { $0.section == "Agents" }, [.newAgent, .switchFace])
        XCTAssertEqual(Set(ShortcutCommand.allCases.map(\.defaultCombo)).count, ShortcutCommand.allCases.count)
        for c in ShortcutCommand.allCases {
            XCTAssertEqual(ShortcutMap.clash(c.defaultCombo, except: c, overrides: [:]), .none, "\(c)")
        }
    }

    func testSettingTheDefaultStoresNothing() {
        var overrides: [String: KeyCombo] = [:]
        XCTAssertTrue(ShortcutMap.set(.renameTab, to: .cmd("j"), overrides: &overrides))
        XCTAssertEqual(overrides, ["renameTab": .cmd("j")])
        XCTAssertTrue(ShortcutMap.set(.renameTab, to: .cmd("r"), overrides: &overrides))
        XCTAssertEqual(overrides, [:])
    }

    func testClashSwaps() {
        var overrides: [String: KeyCombo] = [:]
        XCTAssertEqual(ShortcutMap.clash(.cmd("k"), except: .newTab, overrides: overrides), .command(.jumpInProject))
        XCTAssertTrue(ShortcutMap.set(.newTab, to: .cmd("k"), overrides: &overrides))
        XCTAssertEqual(ShortcutMap.combo(.newTab, overrides: overrides), .cmd("k"))
        XCTAssertEqual(ShortcutMap.combo(.jumpInProject, overrides: overrides), .cmd("t"))
        // Swapping back leaves nothing stored.
        XCTAssertTrue(ShortcutMap.set(.newTab, to: .cmd("t"), overrides: &overrides))
        XCTAssertEqual(overrides, [:])
    }

    func testReservedChangesNothing() {
        var overrides: [String: KeyCombo] = ["overview": .cmd("2")]
        XCTAssertEqual(ShortcutMap.clash(.cmd("q"), except: .newTab, overrides: overrides), .reserved("Quit"))
        XCTAssertFalse(ShortcutMap.set(.newTab, to: .cmd("q"), overrides: &overrides))
        XCTAssertFalse(ShortcutMap.set(.newTab, to: .cmd("z", shift: true), overrides: &overrides))
        XCTAssertEqual(overrides, ["overview": .cmd("2")])
    }

    func testShellControlKeysAreReserved() {
        var overrides: [String: KeyCombo] = [:]
        for (key, title) in [("c", "Interrupt"), ("d", "End of input"), ("z", "Suspend"), ("\\", "Quit signal")] {
            let combo = KeyCombo(key: key, control: true)
            XCTAssertEqual(ShortcutMap.clash(combo, except: .newTab, overrides: overrides), .reserved(title))
            XCTAssertFalse(ShortcutMap.set(.newTab, to: combo, overrides: &overrides))
        }
        XCTAssertEqual(overrides, [:])
        for command in ShortcutCommand.allCases {
            XCTAssertNil(ShortcutMap.reserved[command.defaultCombo], "\(command) defaults to a reserved key")
        }
    }

    func testClashIgnoresExcept() {
        XCTAssertEqual(ShortcutMap.clash(.cmd("n"), except: .newAgent, overrides: [:]), .none)
        XCTAssertEqual(ShortcutMap.clash(.cmd("n"), except: .newTab, overrides: [:]), .command(.newAgent))
        XCTAssertEqual(ShortcutMap.clash(.cmd("y"), except: .newTab, overrides: [:]), .none)
    }
}
