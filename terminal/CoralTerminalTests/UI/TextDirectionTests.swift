import CoralKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// Which way agent text reads (U.7): the first strong letter decides, code spans don't count.
final class TextDirectionTests: XCTestCase {
    func testFirstStrongLetterDecides() {
        let cases: [(String, Bool)] = [
            ("איפה להציג את תוצאות החיפוש?", true),
            ("שכתוב ranker.ts", true),
            ("p95 181 ms, תוספת של 40 MB", false),
            ("`notes.txt` נוצר", true),
            ("181 ms", false),
            ("", false),
            ("123 456", false),
            ("Where should search results go?", false),
            ("| קובץ | פעולה |", true),
            ("# תוכנית: הוספת הקובץ notes.txt", true),
            ("\u{05B8}", false),
            ("مرحبا", true),
        ]
        for (text, rtl) in cases {
            XCTAssertEqual(TextDirection.isRightToLeft(text), rtl, text)
            XCTAssertEqual(TextDirection.layout(text), rtl ? .rightToLeft : .leftToRight, text)
        }
    }

    func testOnlyLettersAreStrong() {
        XCTAssertTrue(TextDirection.isStrongRTL("א"))
        XCTAssertTrue(TextDirection.isStrongRTL("ת"))
        XCTAssertFalse(TextDirection.isStrongRTL("\u{05B8}"), "a Hebrew point isn't a letter")
        XCTAssertFalse(TextDirection.isStrongRTL("\u{05BC}"), "nor is a dagesh")
        XCTAssertFalse(TextDirection.isStrongRTL("\u{0661}"), "an Arabic digit isn't strong")
        XCTAssertFalse(TextDirection.isStrongRTL("a"))
        XCTAssertTrue(TextDirection.containsRTL("p95 181 ms, תוספת של 40 MB"))
        XCTAssertFalse(TextDirection.containsRTL("│ > dark mode       esc   │"))
    }

    func testShownAddsAMarkOnlyWhereTheFirstLetterWouldMislead() {
        let rlm = "\u{200F}"
        XCTAssertEqual(TextDirection.shown("`notes.txt` נוצר.", in: .rightToLeft), rlm + "`notes.txt` נוצר.")
        XCTAssertEqual(TextDirection.shown("`notes.txt` נוצר.", in: .leftToRight), rlm + "`notes.txt` נוצר.")
        XCTAssertEqual(TextDirection.shown("נוצר `notes.txt`.", in: .rightToLeft), "נוצר `notes.txt`.")
        XCTAssertEqual(TextDirection.shown("p95 181 ms, תוספת של 40 MB", in: .rightToLeft),
                       rlm + "p95 181 ms, תוספת של 40 MB", "Hebrew in a right-to-left card reads right to left")
        XCTAssertEqual(TextDirection.shown("p95 181 ms, תוספת של 40 MB", in: .leftToRight), "p95 181 ms, תוספת של 40 MB")
        XCTAssertEqual(TextDirection.shown("+40 MB", in: .rightToLeft), "+40 MB", "no Hebrew: as it is")
        for english in ["Where should search results go?", "Run `npm test`.", ""] {
            XCTAssertEqual(TextDirection.shown(english, in: .leftToRight), english)
        }
    }

    // MARK: Reply blocks

    func testHebrewBlocksGoRightToLeftCodeStaysLeft() {
        let blocks = ReplyBlock.make(HebrewSamples.plan + "\n```\nשלום\n```\n")
        let directions = blocks.map(ReplyBlocks.direction(of:))
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(directions, [.rightToLeft, .rightToLeft, .rightToLeft, .leftToRight],
                       "heading, list (by its first item), table (by its header), code")
    }

    func testEnglishBlocksKeepTheirDirection() {
        for text in [AskFixtures.plan, "Done. Run `npm test` again.\n\n- one\n- two"] {
            for block in ReplyBlock.make(text) {
                if case .code = block {
                    XCTAssertEqual(ReplyBlocks.direction(of: block), .leftToRight)
                } else {
                    XCTAssertNil(ReplyBlocks.direction(of: block), "\(block)")
                }
            }
        }
    }

    func testAMixedTableByItsHeader() {
        let blocks = ReplyBlock.make(HebrewSamples.measured)
        guard case .table = blocks.first else { return XCTFail("a table first") }
        XCTAssertEqual(ReplyBlocks.direction(of: blocks[0]), .rightToLeft)
        let english = ReplyBlock.make("| Option | עלות |\n|---|---|\n| a | b |")
        XCTAssertNil(ReplyBlocks.direction(of: english[0]), "an English first header keeps the table left to right")
    }

    /// The mark goes in after parsing, so a line that opens with bold code still opens bold.
    func testMarkdownKeepsLeadingBold() {
        let shown = TextDirection.markdown("**`notes.txt`** נוצר", in: .rightToLeft)
        let characters = String(shown.characters)
        XCTAssertEqual(characters.unicodeScalars.first, "\u{200F}")
        XCTAssertFalse(characters.contains("*"), "the bold markers were parsed, not shown")
        XCTAssertEqual(String(TextDirection.markdown("Plain **bold**", in: .leftToRight).characters), "Plain bold")
    }
}
