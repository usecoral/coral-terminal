import AppKit
import CoralSpeech
import XCTest
@testable import CoralTerminal

/// Where spoken words go, what the composer's line says, and the Talking settings' pieces.
@MainActor
final class VoiceTalkTests: XCTestCase {
    func testWhereTheWordsGo() {
        XCTAssertEqual(VoiceTalk.destination(words: "fix it", face: .chat, isAgent: true, sendWhenStop: true), .sendInChat)
        XCTAssertEqual(VoiceTalk.destination(words: "fix it", face: .chat, isAgent: true, sendWhenStop: false), .draftInChat)
        XCTAssertEqual(VoiceTalk.destination(words: "fix it", face: .terminal, isAgent: true, sendWhenStop: true),
                       .typeIntoAgent)
        // Off: the words wait in the pill for ↵, never in the agent's own prompt.
        XCTAssertEqual(VoiceTalk.destination(words: "fix it", face: .terminal, isAgent: true, sendWhenStop: false),
                       .holdInPill)
        XCTAssertEqual(VoiceTalk.destination(words: "ls -la", face: .terminal, isAgent: false, sendWhenStop: true), .noAgent)
        XCTAssertEqual(VoiceTalk.destination(words: "", face: .chat, isAgent: true, sendWhenStop: true), .nothing)
        XCTAssertEqual(VoiceTalk.destination(words: " \n", face: .terminal, isAgent: true, sendWhenStop: true), .nothing)
    }

    /// The key arms only where spoken words can go: never in a plain shell, nor an agent Coral can't type into.
    func testWhereTheKeyArms() {
        XCTAssertTrue(VoiceTalk.armable(talkKeyOn: true, face: .chat, isAgent: true, canSendSpoken: false))
        XCTAssertTrue(VoiceTalk.armable(talkKeyOn: true, face: .terminal, isAgent: true, canSendSpoken: true))
        XCTAssertFalse(VoiceTalk.armable(talkKeyOn: true, face: .terminal, isAgent: true, canSendSpoken: false))
        XCTAssertFalse(VoiceTalk.armable(talkKeyOn: true, face: .terminal, isAgent: false, canSendSpoken: false))
        XCTAssertFalse(VoiceTalk.armable(talkKeyOn: false, face: .chat, isAgent: true, canSendSpoken: true))
    }

    /// Esc and Return are taken only in the talk's own window and tab, and only while there is something to act on.
    func testKeysWhileTalking() {
        func act(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], talking: VoiceTalk.Mode? = nil,
                 holding: Bool = false, promptEmpty: Bool = true, inPlace: Bool = true) -> VoiceTalk.KeyAction {
            VoiceTalk.keyAction(keyCode: code, mods: mods, talking: talking, holding: holding, promptEmpty: promptEmpty,
                                inPlace: inPlace)
        }
        XCTAssertEqual(act(53, talking: .hold), .cancel)
        XCTAssertEqual(act(53, talking: .click), .cancel)
        XCTAssertEqual(act(36, talking: .click), .end)
        XCTAssertEqual(act(76, talking: .click), .end)
        // Holding the key: Return is a key like any other, which cancels through the detector.
        XCTAssertEqual(act(36, talking: .hold), .pass)
        XCTAssertEqual(act(36, .shift, talking: .click), .pass)
        XCTAssertEqual(act(0, talking: .click), .pass)
        XCTAssertEqual(act(53, holding: true), .dropHeld)
        XCTAssertEqual(act(36, holding: true), .sendHeld)
        XCTAssertEqual(act(76, holding: true), .sendHeld)
        // The agent's prompt has text: Return is the terminal's, and the pill stays.
        XCTAssertEqual(act(36, holding: true, promptEmpty: false), .pass)
        XCTAssertEqual(act(53, holding: true, promptEmpty: false), .dropHeld)
        // Typing into the terminal drops the held words and the key types as ever; ⌘ shortcuts don't.
        XCTAssertEqual(act(0, holding: true), .dropHeldAndPass)
        XCTAssertEqual(act(51, holding: true, promptEmpty: false), .dropHeldAndPass)
        XCTAssertEqual(act(8, .command, holding: true), .pass)
        XCTAssertEqual(act(36, .command, holding: true), .pass)
        // Caps Lock, the keypad and fn don't change what a key is.
        XCTAssertEqual(act(53, .capsLock, talking: .click), .cancel)
        XCTAssertEqual(act(76, [.numericPad, .function], talking: .click), .end)
        XCTAssertEqual(act(36, .capsLock, holding: true), .sendHeld)
        XCTAssertEqual(act(36, [.capsLock, .shift], talking: .click), .pass)
        // Another window or tab: the keys are its own.
        XCTAssertEqual(act(53, talking: .click, inPlace: false), .pass)
        XCTAssertEqual(act(36, talking: .click, inPlace: false), .pass)
        XCTAssertEqual(act(36, holding: true, inPlace: false), .pass)
        XCTAssertEqual(act(36), .pass)
        XCTAssertEqual(act(53), .pass)
    }

    /// The talk's place: its window with the keys and nothing of its own (Search, Connections, a sheet) over the tab.
    /// Anything else, and Esc and Return are the window's.
    func testPlaceStands() {
        func stands(key: Bool = true, covered: Bool = false, shown: String? = "t1", there: Bool = true,
                    sameFace: Bool = true) -> Bool {
            VoiceTalk.placeStands(windowKey: key, covered: covered, shownTab: shown, placeOpenTab: "t1", tabThere: there,
                                  sameFace: sameFace)
        }
        XCTAssertTrue(stands())
        XCTAssertFalse(stands(key: false), "another of Coral's windows, or Settings")
        XCTAssertFalse(stands(covered: true), "Search, Connections or a sheet over it")
        XCTAssertFalse(stands(shown: "t2"), "another tab")
        XCTAssertFalse(stands(shown: nil), "Overview")
        XCTAssertFalse(stands(there: false), "the tab closed")
        XCTAssertFalse(stands(sameFace: false), "Chat and Terminal switched")
        // With an overlay up the place doesn't stand, so Esc and Return pass to it.
        let inPlace = stands(covered: true)
        XCTAssertEqual(VoiceTalk.keyAction(keyCode: 53, mods: [], talking: .click, holding: false, promptEmpty: true,
                                           inPlace: inPlace), .pass)
        XCTAssertEqual(VoiceTalk.keyAction(keyCode: 36, mods: [], talking: nil, holding: true, promptEmpty: true,
                                           inPlace: inPlace), .pass)
    }

    /// A Terminal tab's spoken send: queued while the agent works, sent only into an empty prompt row.
    func testSpokenSendDecision() {
        typealias S = WorkspaceWindowController.SpokenSend
        XCTAssertEqual(S.decide(statusWorking: true, screenBusy: true, promptEmpty: false), .queued)
        XCTAssertEqual(S.decide(statusWorking: true, screenBusy: false, promptEmpty: true), .queued)
        XCTAssertEqual(S.decide(statusWorking: false, screenBusy: false, promptEmpty: true), .sending)
        XCTAssertEqual(S.decide(statusWorking: false, screenBusy: false, promptEmpty: false), .promptHasText)
        // A busy-looking screen under an idle status never queues: no stop would come to send it.
        XCTAssertEqual(S.decide(statusWorking: false, screenBusy: true, promptEmpty: false), .promptHasText)
        XCTAssertEqual(S.decide(statusWorking: false, screenBusy: true, promptEmpty: true), .promptHasText)
    }

    func testDeliveriesForClosedTabsGo() {
        let a = VoiceTalk.Delivery(tabID: "a", words: "one", send: true)
        let b = VoiceTalk.Delivery(tabID: "b", words: "two", send: false)
        let a2 = VoiceTalk.Delivery(tabID: "a", words: "three", send: true)
        XCTAssertEqual(VoiceTalk.pruned([a, b, a2], openTabs: ["a"]), [a, a2])
        XCTAssertEqual(VoiceTalk.pruned([a, b], openTabs: []), [])
    }

    func testSpokenWordsFollowWhatWasTyped() {
        XCTAssertEqual(VoiceTalk.joined("", "run the tests"), "run the tests")
        XCTAssertEqual(VoiceTalk.joined("In auth.ts,", "run the tests"), "In auth.ts, run the tests")
        XCTAssertEqual(VoiceTalk.joined("Then ", "run the tests"), "Then run the tests")
        XCTAssertEqual(VoiceTalk.joined("line\n", "run"), "line\nrun")
    }

    func testHintLine() {
        func hint(blanks: Int = 0, talking: VoiceTalk.Mode? = nil, empty: Bool = true, key: Bool = true,
                  send: Bool = true) -> String {
            ComposerBar.hintLine(unfilledBlanks: blanks, fillLine: "Fill 2 blanks to send", talking: talking,
                                 empty: empty, talkKey: key, sendWhenStop: send)
        }
        XCTAssertEqual(hint(), "hold right ⌥ to talk, let go to send")
        XCTAssertEqual(hint(send: false), "hold right ⌥ to talk")
        XCTAssertEqual(hint(empty: false), "⇧↵ new line")
        XCTAssertEqual(hint(key: false), "⇧↵ new line")
        XCTAssertEqual(hint(blanks: 2), "Fill 2 blanks to send")
        XCTAssertEqual(hint(talking: .hold), "let go to send · esc cancel")
        XCTAssertEqual(hint(talking: .hold, send: false), "let go to stop · esc cancel")
        XCTAssertEqual(hint(talking: .click), "click to send · esc cancel")
        XCTAssertEqual(ComposerBar.hintLine(unfilledBlanks: 0, fillLine: "", talking: nil, empty: true, talkKey: true,
                                            sendWhenStop: true, suggests: true), "tab to use suggestion")
        XCTAssertEqual(hint(blanks: 1, talking: .hold), "let go to send · esc cancel")
        XCTAssertFalse(hint(talking: .click).contains("\u{2014}"))
    }

    func testFailuresSayWhereToFixThem() {
        XCTAssertNotNil(VoiceTalk.settingsURL(for: .micDenied))
        XCTAssertNotNil(VoiceTalk.settingsURL(for: .speechDenied))
        XCTAssertNil(VoiceTalk.settingsURL(for: .audio("x")))
        XCTAssertEqual(VoiceTalk.words(for: .audio("AirPods was disconnected.")), "AirPods was disconnected.")
    }

    func testMicrophoneTitles() {
        let built = InputDevice(deviceID: 1, uid: "built", name: "MacBook Pro Microphone", transport: .builtIn)
        let pods = InputDevice(deviceID: 2, uid: "pods", name: "AirPods Pro", transport: .bluetooth)
        XCTAssertEqual(GeneralPage.microphoneTitle(.automatic, devices: [built, pods], systemDefault: pods),
                       "Automatic · MacBook Pro Microphone")
        XCTAssertEqual(GeneralPage.microphoneTitle(.automatic, devices: [], systemDefault: nil), "Automatic")
        XCTAssertEqual(GeneralPage.microphoneTitle(.systemDefault, devices: [built], systemDefault: built), "System default")
        XCTAssertEqual(GeneralPage.microphoneTitle(.device(uid: "pods"), devices: [built, pods], systemDefault: built),
                       "AirPods Pro")
        XCTAssertEqual(GeneralPage.microphoneTitle(.device(uid: "gone"), devices: [built], systemDefault: built),
                       "Not connected")
    }

    func testUnreadableMicrophoneKeepsAutomatic() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting("not a choice", for: TerminalSettings.Key.talkMicrophone)
        try db.setSetting("leftCommand", for: TerminalSettings.Key.talkKey)
        let s = TerminalSettings(database: db)
        XCTAssertEqual(s.talkMicrophone, .automatic)
        XCTAssertEqual(s.talkKey, .rightOption)
    }

    func testTalkingRowsAreSearchable() {
        let ids = SettingsIndex.rows.filter { $0.page == .general }.map(\.id)
        for key in [TerminalSettings.Key.talkMicrophone, TerminalSettings.Key.talkKey, TerminalSettings.Key.talkSendWhenStop] {
            XCTAssertTrue(ids.contains(key), key)
        }
        XCTAssertTrue(CoralBuiltIns.features.contains { $0.name == "Talk to your agents" })
    }
}
