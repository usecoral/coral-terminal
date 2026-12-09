import AppKit
import Carbon
@testable import CoralTerminal
import GhosttyKit
import XCTest

/// The key path's decisions (T0.8), without a window, a surface or a real key: no events are posted anywhere.
final class KeyTextTests: XCTestCase {
    func testKeyTextLeavesControlsToGhostty() {
        XCTAssertEqual(KeyText.keyText("a"), "a")
        XCTAssertEqual(KeyText.keyText("日本"), "日本")
        XCTAssertNil(KeyText.keyText(""))
        XCTAssertNil(KeyText.keyText("\u{1}"))
        XCTAssertNil(KeyText.keyText("\r"))
        XCTAssertNil(KeyText.keyText("\u{7f}"))
        XCTAssertEqual("x".ghosttyKeyText, "x")
    }

    func testGhosttyCharactersDropsControlAndFunctionKeyText() {
        XCTAssertEqual(KeyText.ghosttyCharacters("\u{8}") { "h" }, "h", "Ctrl-H is sent as h for Ghostty to encode")
        XCTAssertNil(KeyText.ghosttyCharacters("\u{F700}") { nil }, "the Up arrow's private-use character")
        XCTAssertEqual(KeyText.ghosttyCharacters("é") { nil }, "é")
        XCTAssertNil(KeyText.ghosttyCharacters(nil) { "x" })
    }

    func testLoneControlWhileComposingBelongsToTheIME() {
        XCTAssertTrue(KeyText.isComposingControl("\u{8}", composing: true))
        XCTAssertTrue(KeyText.isComposingControl("\r", composing: true))
        XCTAssertFalse(KeyText.isComposingControl("\u{8}", composing: false))
        XCTAssertFalse(KeyText.isComposingControl("a", composing: true))
        XCTAssertFalse(KeyText.isComposingControl("\r\n", composing: true))
        XCTAssertFalse(KeyText.isComposingControl(nil, composing: true))
    }

    func testTranslationTakesOnlyTheFourModifiersFromGhostty() {
        // macos-option-as-alt drops option from translation; caps lock and hidden device bits stay.
        let rightOption = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERALTKEYMASK))
        let event: NSEvent.ModifierFlags = [.option, .capsLock, rightOption]
        let merged = KeyText.translationFlags(event: event, ghostty: [])
        XCTAssertFalse(merged.contains(.option))
        XCTAssertTrue(merged.contains(.capsLock))
        XCTAssertEqual(merged.rawValue & UInt(NX_DEVICERALTKEYMASK), UInt(NX_DEVICERALTKEYMASK))
        XCTAssertEqual(KeyText.translationFlags(event: [.shift], ghostty: [.shift, .option]), [.shift, .option])
        XCTAssertEqual(KeyText.translationFlags(event: event, ghostty: [.option]), event)
    }

    func testOnlyCursorMovesReplayAfterACommit() {
        XCTAssertTrue(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_UpArrow), flags: []))
        XCTAssertTrue(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_RightArrow), flags: []))
        XCTAssertFalse(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_LeftArrow), flags: []))
        XCTAssertTrue(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_LeftArrow), flags: [.shift]))
        XCTAssertFalse(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_Return), flags: []))
        XCTAssertFalse(KeyText.replaysAfterCommit(keyCode: UInt16(kVK_Space), flags: []))
    }

    // MARK: keyDown plans

    private func plan(markedBefore: Bool = false, markedAfter: Bool = false, layoutChanged: Bool = false,
                      committed: [String] = [], key: String? = nil, event: String? = nil,
                      replays: Bool = false) -> [KeyText.Step] {
        KeyText.plan(markedBefore: markedBefore, markedAfter: markedAfter, layoutChanged: layoutChanged,
                     committed: committed, keyCharacters: key, eventCharacters: event ?? key, replaysAfterCommit: replays)
    }

    func testPlainKeyGoesThroughWithItsText() {
        XCTAssertEqual(plan(committed: ["a"], key: "a"), [.key(text: "a", composing: false)])
        XCTAssertEqual(plan(key: nil, event: "\u{F700}"), [.key(text: nil, composing: false)])
        // Option on a German layout: the IME commits "@" for Option+L, sent as the key's text.
        XCTAssertEqual(plan(committed: ["@"], key: "@"), [.key(text: "@", composing: false)])
    }

    func testALayoutSwitchKeyIsNotSentToTheShell() {
        XCTAssertEqual(plan(layoutChanged: true, key: " "), [])
        // Mid-composition the layout check doesn't apply: the IME owns that key.
        XCTAssertEqual(plan(markedBefore: true, markedAfter: true, layoutChanged: true, key: "a"),
                       [.key(text: "a", composing: true)])
    }

    func testComposingKeysOnlyUpdateThePreedit() {
        // Japanese: "n" starts the preedit; the key reaches Ghostty marked composing, so nothing is encoded.
        XCTAssertEqual(plan(markedAfter: true, key: "n"), [.key(text: "n", composing: true)])
    }

    func testBackspaceThatEndsCompositionIsNotEncoded() {
        // Backspace sends DEL, which the key text drops; the step is marked composing so Ghostty encodes nothing.
        XCTAssertEqual(plan(markedBefore: true, markedAfter: false, key: nil, event: "\u{7f}"),
                       [.key(text: nil, composing: true)])
        // Ctrl-H while composing is the IME's.
        XCTAssertEqual(plan(markedBefore: true, markedAfter: true, key: "h", event: "\u{8}"), [])
    }

    func testCommittedPreeditIsSentAsTextNotAsTheKey() {
        // Japanese: Return commits 日本; the shell gets the text, never a Return.
        XCTAssertEqual(plan(markedBefore: true, committed: ["日本"], key: nil, event: "\r"), [.committed("日本")])
        // Korean: an arrow commits the syllable, then still moves the cursor.
        XCTAssertEqual(plan(markedBefore: true, committed: ["한"], key: nil, event: "\u{F703}", replays: true),
                       [.committed("한"), .key(text: nil, composing: false)])
        // Korean: the next syllable's first key commits the previous one and starts a new preedit.
        XCTAssertEqual(plan(markedBefore: true, markedAfter: true, committed: ["한"], key: "ㄱ"), [.committed("한")])
        // A lone control the IME put in the commit list stays out.
        XCTAssertEqual(plan(markedBefore: true, committed: ["\r"], key: nil, event: "\r"), [])
    }

    /// Korean 2-Set commits on Return and then passes the Return on (`doCommand(insertNewline:)`), so one press both
    /// commits and runs the line. Japanese consumes Return without passing it on: the text only.
    func testAReturnTheIMEPassesOnStillReachesTheShellAfterItsCommit() {
        XCTAssertEqual(plan(markedBefore: true, committed: ["한"], key: nil, event: "\r", replays: true),
                       [.committed("한"), .key(text: nil, composing: false)])
        XCTAssertEqual(plan(markedBefore: true, committed: ["한"], key: nil, event: "\r", replays: false),
                       [.committed("한")])
    }

    func testHebrewIsPlainText() {
        XCTAssertEqual(plan(committed: ["ש"], key: "ש"), [.key(text: "ש", composing: false)])
    }

    // MARK: Helpers

    /// Where the IME's caret sits inside marked text: wide characters take two cells.
    func testColumnsCountDisplayCells() {
        XCTAssertEqual(KeyText.columns("日本語", utf16Prefix: 3), 6)
        XCTAssertEqual(KeyText.columns("日本語", utf16Prefix: 1), 2)
        XCTAssertEqual(KeyText.columns("abc", utf16Prefix: 2), 2)
        XCTAssertEqual(KeyText.columns("abc", utf16Prefix: 99), 3, "clamped to the text")
        XCTAssertEqual(KeyText.columns("abc", utf16Prefix: NSNotFound), 0)
        XCTAssertEqual(KeyText.columns("😀a", utf16Prefix: 2), 2, "a surrogate pair is one character")
        XCTAssertEqual(KeyText.columns("😀a", utf16Prefix: 3), 3)
        XCTAssertEqual(KeyText.columns("😀", utf16Prefix: 1), 0, "half a pair is no character yet")
        XCTAssertEqual(KeyText.columns("e\u{301}", utf16Prefix: 2), 1, "a combining mark takes no cell")
        XCTAssertEqual(KeyText.columns("한", utf16Prefix: 1), 2)
    }

    func testSurrogateHalvesAreJoined() {
        var joiner = SurrogateJoiner()
        let emoji = "😀" as NSString
        XCTAssertEqual(joiner.join(NSString(characters: [emoji.character(at: 0)], length: 1)), "")
        XCTAssertEqual(joiner.join(NSString(characters: [emoji.character(at: 1)], length: 1)), "😀")
        // A trail with no lead is dropped; a lead followed by other text is forgotten.
        XCTAssertEqual(joiner.join(NSString(characters: [emoji.character(at: 1)], length: 1)), "")
        XCTAssertEqual(joiner.join(NSString(characters: [emoji.character(at: 0)], length: 1)), "")
        XCTAssertEqual(joiner.join("a"), "a")
        XCTAssertEqual(joiner.join(NSString(characters: [emoji.character(at: 1)], length: 1)), "")
        XCTAssertEqual(joiner.join("😀"), "😀")
    }

    func testOnlyReleasesOfKeysGhosttySawArePassedOn() {
        var keys = PressedKeys()
        // ⌘V went to the menu: its release must not reach a kitty-protocol program.
        XCTAssertFalse(keys.released(UInt16(kVK_ANSI_V)))
        keys.pressed(UInt16(kVK_ANSI_A))
        XCTAssertTrue(keys.released(UInt16(kVK_ANSI_A)))
        XCTAssertFalse(keys.released(UInt16(kVK_ANSI_A)), "once")
        keys.pressed(UInt16(kVK_Return))
        keys.reset()
        XCTAssertFalse(keys.released(UInt16(kVK_Return)), "focus left while it was down")
    }
}

final class PasteConfirmationTests: XCTestCase {
    func testTitles() {
        XCTAssertEqual(PasteConfirmation.title(for: "ls\n"), "Paste 1 line?")
        XCTAssertEqual(PasteConfirmation.title(for: "a\nb"), "Paste 2 lines?")
        XCTAssertEqual(PasteConfirmation.title(for: "a\r\nb\r\nc\r\n"), "Paste 3 lines?")
        XCTAssertEqual(PasteConfirmation.title(for: "a\rb"), "Paste 2 lines?")
        XCTAssertEqual(PasteConfirmation.title(for: "\n\n"), "Paste 2 lines?")
        XCTAssertEqual(PasteConfirmation.title(for: "safe\u{1b}[201~rm -rf ~\n"), "Paste text with control codes?")
        XCTAssertEqual(PasteConfirmation.message, "It may run as commands.")
    }

    func testCopyHasNoEmDashes() {
        for text in [PasteConfirmation.title(for: "a\nb"), PasteConfirmation.title(for: "\u{1b}[201~"),
                     PasteConfirmation.message, PasteConfirmation.pasteButton, PasteConfirmation.cancelButton] {
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }

    func testLineCount() {
        XCTAssertEqual(PasteConfirmation.lines(in: ""), 0)
        XCTAssertEqual(PasteConfirmation.lines(in: "one"), 1)
        XCTAssertEqual(PasteConfirmation.lines(in: String(repeating: "x\n", count: 100_000)), 100_000)
    }
}

@MainActor
final class SecureInputTests: XCTestCase {
    private var enabled = 0
    private var disabled = 0

    private func makeOwner() -> SecureInput {
        SecureInput(enable: { [unowned self] in enabled += 1 }, disable: { [unowned self] in disabled += 1 },
                    releaseAtQuit: false)
    }

    func testEnablesOnceAndDisablesExactlyAsOften() {
        let owner = makeOwner()
        let a = NSObject(), b = NSObject()
        owner.set(false, for: a)
        XCTAssertEqual(disabled, 0, "never disables what it didn't enable")
        owner.set(true, for: a)
        owner.set(true, for: a)
        owner.set(true, for: b)
        XCTAssertEqual(enabled, 1)
        owner.set(false, for: a)
        XCTAssertEqual(disabled, 0, "b still wants it")
        owner.set(false, for: b)
        owner.set(false, for: b)
        XCTAssertEqual(disabled, 1)
        XCTAssertFalse(owner.isEnabled)
    }

    func testReleaseAllLeavesNoCount() {
        let owner = makeOwner()
        owner.set(true, for: NSObject())
        owner.releaseAll()
        owner.releaseAll()
        XCTAssertEqual(enabled, 1)
        XCTAssertEqual(disabled, 1)
    }

    /// A window closed during a prompt: its surface asks for off as it goes (teardown), and nothing is left on.
    func testAGoneSurfaceReleasesIt() {
        let owner = makeOwner()
        var surface: NSObject? = NSObject()
        owner.set(true, for: surface!)
        owner.set(false, for: surface!)
        surface = nil
        XCTAssertEqual(enabled - disabled, 0)
    }

    func testOnlyTheFocusedSurfaceAtAPromptWantsIt() {
        XCTAssertTrue(SecureInputPolicy.wanted(focused: true, windowIsKey: true, password: true, override: nil))
        // Two windows, two sessions: the one at the prompt isn't focused, the focused one isn't at a prompt.
        XCTAssertFalse(SecureInputPolicy.wanted(focused: false, windowIsKey: false, password: true, override: nil))
        XCTAssertFalse(SecureInputPolicy.wanted(focused: true, windowIsKey: true, password: false, override: nil))
        XCTAssertFalse(SecureInputPolicy.wanted(focused: true, windowIsKey: false, password: true, override: nil))
        XCTAssertFalse(SecureInputPolicy.wanted(focused: false, windowIsKey: true, password: true, override: true))
        XCTAssertTrue(SecureInputPolicy.wanted(focused: true, windowIsKey: true, password: false, override: true))
        XCTAssertFalse(SecureInputPolicy.wanted(focused: true, windowIsKey: true, password: true, override: false))
    }

    func testGhosttysActionOverrides() {
        XCTAssertEqual(SecureInputPolicy.override(after: GHOSTTY_SECURE_INPUT_ON, inEffect: false), true)
        XCTAssertEqual(SecureInputPolicy.override(after: GHOSTTY_SECURE_INPUT_OFF, inEffect: true), false)
        XCTAssertEqual(SecureInputPolicy.override(after: GHOSTTY_SECURE_INPUT_TOGGLE, inEffect: true), false)
        XCTAssertEqual(SecureInputPolicy.override(after: GHOSTTY_SECURE_INPUT_TOGGLE, inEffect: false), true)
    }

    func testTheBadgeFades() {
        let badge = SecureInputBadge()
        badge.show(true)
        XCTAssertEqual(badge.layer.opacity, 1)
        let fade = badge.layer.animation(forKey: "opacity") as? CABasicAnimation
        XCTAssertEqual(fade?.duration, 0.2)
        badge.show(false)
        XCTAssertEqual(badge.layer.opacity, 0)
        badge.place(in: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 2)
        XCTAssertEqual(badge.layer.frame.maxX, 400 - SecureInputBadge.margin)
        XCTAssertEqual(badge.layer.frame.maxY, 300 - SecureInputBadge.margin)
    }
}
