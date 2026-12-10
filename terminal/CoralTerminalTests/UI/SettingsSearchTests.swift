import XCTest
@testable import CoralTerminal

/// The Settings window's search (T1.6): what each query finds, the pages in sidebar order, and that every
/// setting and page has its row.
final class SettingsSearchTests: XCTestCase {
    private func ids(_ query: String) -> [String] { SettingsIndex.matches(query).map(\.id) }

    func testFindsByLabelDetailExtraWords() {
        let font = SettingsIndex.matches("font")
        XCTAssertTrue(font.contains { $0.id == "appearance.terminalFont" && $0.page == .appearance })
        XCTAssertTrue(ids("login").contains("general.openAtLogin"))
        XCTAssertTrue(ids("dark").contains("appearance.theme"))
        XCTAssertEqual(ids("keep running"), ["general.whenYouQuit"])
        XCTAssertTrue(ids("quit").contains("general.askBeforeQuit"))
        XCTAssertFalse(SettingsIndex.matches("quit", hidden: ["general.askBeforeQuit"])
            .contains { $0.id == "general.askBeforeQuit" }, "a row the window doesn't draw isn't found")
        XCTAssertTrue(ids("close tab").contains("general.askBeforeClose"))
    }

    func testIgnoresCaseAndDiacritics() {
        let plain = ids("terminal")
        XCTAssertFalse(plain.isEmpty)
        XCTAssertEqual(ids("TERMINAL"), plain)
        XCTAssertEqual(ids("términal"), plain)
        XCTAssertTrue(plain.contains("appearance.terminalFont"))
    }

    func testEmptyAndUnknownMatchNothing() {
        XCTAssertEqual(ids(""), [])
        XCTAssertEqual(ids("   "), [])
        XCTAssertEqual(ids("zzzz"), [])
        XCTAssertEqual(SettingsIndex.pages(matching: ""), [])
        XCTAssertEqual(SettingsIndex.pages(matching: "zzzz"), [])
    }

    func testPagesInSidebarOrderWithoutDuplicates() {
        XCTAssertEqual(SettingsIndex.pages(matching: "refresh"), [.agents])
        let terminal = SettingsIndex.pages(matching: "terminal")
        XCTAssertEqual(Set(terminal).count, terminal.count)
        let order = SettingsPage.allCases
        XCTAssertEqual(terminal, order.filter(terminal.contains))
        XCTAssertTrue(terminal.contains(.general) && terminal.contains(.appearance))
        XCTAssertTrue(terminal.contains(.terminalSettings))
    }

    func testEveryPageAndKeyHasItsRow() {
        for page in SettingsPage.allCases where !page.opensElsewhere {
            XCTAssertTrue(SettingsIndex.rows.contains { $0.page == page }, "\(page) has no row")
        }
        let rowIDs = SettingsIndex.rows.map(\.id)
        XCTAssertEqual(Set(rowIDs).count, rowIDs.count, "row ids repeat")
        for key in TerminalSettings.allKeys {
            XCTAssertEqual(rowIDs.filter { $0 == key }.count, 1, "\(key) needs exactly one row")
        }
        for kind in InstalledAgents.kinds {
            XCTAssertNotNil(SettingsIndex.row("agents.\(kind.rawValue)"), "\(kind) has no row")
        }
    }

    func testNewPagesAreFound() {
        XCTAssertEqual(SettingsIndex.pages(matching: "banner"), [.notifications])
        XCTAssertEqual(SettingsIndex.pages(matching: "license"), [.about])
        XCTAssertEqual(SettingsIndex.pages(matching: "hotkey"), [.keyboardShortcuts])
        XCTAssertEqual(SettingsIndex.pages(matching: "crash"), [.privacy])
        XCTAssertTrue(ids("swap chat").isEmpty)
        XCTAssertTrue(ids("switch chat terminal").contains("shortcuts.switchFace"))
        // z2d isn't on About's short list: its name finds the Acknowledgements row, which opens it.
        XCTAssertTrue(ids("z2d").contains("about.acknowledgements"))
        XCTAssertTrue(ids("licenses").contains("about.acknowledgements"))
        XCTAssertTrue(ids("github").contains("about.source"))
        XCTAssertTrue(ids("gpl").contains("about.source"))
        XCTAssertTrue(ids("mpl").contains("about.acknowledgements"))
        XCTAssertTrue(ids("apache").contains("about.acknowledgements"))
    }

    func testEveryCommandAndAcknowledgementHasItsRow() {
        for c in ShortcutCommand.allCases {
            XCTAssertEqual(SettingsIndex.row("shortcuts.\(c.rawValue)")?.label, c.title)
        }
        for a in AboutHeadline.make() {
            XCTAssertEqual(SettingsIndex.row("about.\(a.id)")?.page, .about)
        }
        XCTAssertEqual(SettingsIndex.row("about.acknowledgements")?.page, .about)
    }

    func testCommandHistoryIsFoundInGeneralAndPrivacy() {
        XCTAssertTrue(ids("clear history").contains(GeneralPage.commandHistoryRow))
        XCTAssertTrue(ids("forget commands").contains("privacy.commandHistory"))
    }

    func testEraseAndBackupRows() {
        XCTAssertEqual(SettingsIndex.matches("wipe").map(\.id), ["privacy.erase"])
        XCTAssertTrue(ids("time machine").contains("privacy.backup"))
        XCTAssertTrue(ids("export").contains("privacy.backup"))
        XCTAssertEqual(SettingsIndex.pages(matching: "export"), [.privacy])
    }

    func testNoDashesInCopy() {
        for row in SettingsIndex.rows {
            let text = ([row.label, row.detail ?? ""] + row.extraWords).joined(separator: " ")
            XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), row.id)
            XCTAssertFalse(text.lowercased().contains("zsh"), row.id)
        }
    }
}
