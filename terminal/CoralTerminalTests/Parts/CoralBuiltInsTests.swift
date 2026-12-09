import CoralParts
import Darwin
import XCTest
@testable import CoralTerminal

/// `CORAL.md` (the user, 2026-11-19): what Coral already does, so an agent asked for tabs on top switches Coral's own
/// instead of building a copy. Held to the app's own lists here, so a new setting can't be left out of it.
@MainActor
final class CoralBuiltInsTests: XCTestCase {
    /// Every setting has a Settings row, and every row the window shows is in the list: a setting added without a
    /// row fails here, and with one it is in CORAL.md with no other edit.
    func testEverySettingIsListed() {
        let rows = Set(SettingsIndex.rows.map(\.id))
        for key in TerminalSettings.allKeys {
            XCTAssertTrue(rows.contains(key), "\(key) has no Settings row, so CORAL.md can't list it")
        }
        let listed = CoralBuiltIns.settings().map(\.name)
        XCTAssertTrue(listed.contains("Show tabs"))
        XCTAssertTrue(listed.contains("Appearance"))
        XCTAssertFalse(listed.contains("Acknowledgements"), "About isn't something to ask for")
    }

    func testTheFileSaysHowToSwitchTabsAndKeys() {
        let text = PartGuide.builtInsMarkdown(CoralBuiltIns.list(), configAPI: configAPI)
        XCTAssertTrue(text.contains(#"`{ "api": 1, "layout": "tabs-on-top" }`"#))
        XCTAssertTrue(text.contains(#"`{ "api": 1, "layout": "coral" }`"#))
        XCTAssertTrue(text.contains(#"- **Show tabs**: Top puts every group in a strip above the chat. **You can switch it:** "Tabs on the side or on top"."#))
        for command in ShortcutCommand.allCases {
            XCTAssertTrue(text.contains("- `\(command.rawValue)`: \(command.title)"), command.rawValue)
        }
        for item in CommandList.all {
            XCTAssertTrue(text.contains("- **\(item.title)**"), item.title)
        }
        XCTAssertFalse(text.contains("—"), "no long dashes")
    }

    /// What the file tells an agent to write is what Coral reads.
    func testTheWordsItGivesAreWhatCoralReads() throws {
        let top = try XCTUnwrap(LayoutFile.decode(Data(#"{ "api": 1, "layout": "tabs-on-top" }"#.utf8)))
        XCTAssertEqual(top, .own(.top))
        let side = try XCTUnwrap(LayoutFile.decode(Data(#"{ "api": 1, "layout": "coral" }"#.utf8)))
        XCTAssertEqual(side, .own(.side))
        let keys = try XCTUnwrap(KeysFile.decode(Data(#"{ "api": 1, "keys": { "newAgent": "cmd+shift+k" } }"#.utf8)))
        XCTAssertEqual(keys.keys["newAgent"], KeyCombo(key: "k", command: true, shift: true))
    }

    /// Written beside the guide, and the guide and the skill send an agent to it first.
    func testItIsWrittenBesideTheGuideAndReadFirst() throws {
        var template = Array((NSTemporaryDirectory() + "builtins.XXXXXX").utf8CString)
        let base = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: base) }
        let folder = ConfigFolder(url: URL(fileURLWithPath: base).appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        let text = PartGuide.builtInsMarkdown(CoralBuiltIns.list(), configAPI: configAPI)
        XCTAssertTrue(PartFiles.writeGuide(PartFiles.guideHost(for: folder), builtIns: text, in: folder))
        let written = try String(contentsOf: folder.url.appendingPathComponent(PartGuide.builtInsFile), encoding: .utf8)
        XCTAssertEqual(written, text)
        XCTAssertTrue(PartFiles.isGuide(folder.url.appendingPathComponent(PartGuide.builtInsFile).path))
        let guide = try String(contentsOf: folder.url.appendingPathComponent(PartGuide.guideFile), encoding: .utf8)
        XCTAssertTrue(guide.contains(PartGuide.builtInsLine))
        XCTAssertTrue(PartGuide.skill(folder: "/f", command: "/c").contains("1. Read `/f/CORAL.md` first"))
    }
}
