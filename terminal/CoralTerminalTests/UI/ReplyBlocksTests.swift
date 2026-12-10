import CoralKit
import XCTest
@testable import CoralTerminal

@MainActor
final class ReplyBlocksTests: XCTestCase {
    func testBlocksCarryCodeKinds() {
        let text = """
        Intro **bold**.

        ```swift
        let x = 1
        ```

        ```diff
        --- a/README.md
        +++ b/README.md
        @@ -1,2 +1,3 @@
         # App
        -Old line
        +## Speed
        +p95 latency: 214 ms
        ```

        | a | b |
        |---|---|
        | 1 | 2 |
        """
        let blocks = ReplyBlock.make(text)
        XCTAssertEqual(blocks.count, 4)
        guard case .code(let swift) = blocks[1], case .code(let diff) = blocks[2] else { return XCTFail("\(blocks)") }
        XCTAssertEqual(swift.kind, .text)
        XCTAssertEqual(swift.label, "swift")
        XCTAssertEqual(diff.kind, .diff(file: "README.md", added: 2, removed: 1))
        XCTAssertEqual(diff.label, "README.md · +2 \u{2212}1")
        guard case .table(let table) = blocks[3] else { return XCTFail() }
        XCTAssertEqual(table.header, ["a", "b"])
    }

    func testDiffByContentButNotAPlainList() {
        XCTAssertEqual(CodeContent("+ ## Speed\n+ p95 latency: 214 ms\n+ Measured").kind,
                       .diff(file: nil, added: 3, removed: 0))
        XCTAssertEqual(CodeContent("+ ## Speed\n+ p95").label, "+2 \u{2212}0")
        // A YAML list is not a diff.
        XCTAssertNotEqual(CodeContent("- one\n- two\n- three").kind, .diff(file: nil, added: 0, removed: 3))
        if case .diff = CodeContent("- one\n- two\n- three").kind { XCTFail("a list read as a diff") }
        if case .diff = CodeContent("npm test\nnpm run lint").kind { XCTFail("commands read as a diff") }
        // The fence says diff: always one.
        XCTAssertEqual(CodeContent("x", info: "diff").kind, .diff(file: nil, added: 0, removed: 0))
    }

    func testCopyKeepsTabsDisplayExpandsThem() {
        let code = CodeContent("a\tb")
        XCTAssertEqual(code.text, "a\tb")
        XCTAssertEqual(code.display, "a    b")
    }

    func testDrawingShrinksThenScrolls() {
        let narrow = String(repeating: "─", count: 40)
        XCTAssertEqual(CodeContent.drawingFit(narrow, width: 564).size, 12)
        XCTAssertFalse(CodeContent.drawingFit(narrow, width: 564).scrolls)
        let wide = String(repeating: "─", count: 200)
        let fit = CodeContent.drawingFit(wide, width: 536)
        XCTAssertEqual(fit.size, 9)
        XCTAssertTrue(fit.scrolls)
        let mid = String(repeating: "─", count: 80)
        let w = CGFloat(80) * CodeContent.advance(10) + 1
        XCTAssertEqual(CodeContent.drawingFit(mid, width: w).size, 10)
        XCTAssertEqual(CodeContent("┌──┐\n│ a│\n└──┘").kind, .drawing)
    }

    func testTableWidthsFitWrapOrOverflow() {
        let fits = TableLayout(columns: 2, rows: 1, available: 500)
        XCTAssertEqual(fits.widths(natural: [100, 200]), [100, 200])
        let wraps = TableLayout(columns: 2, rows: 1, available: 300)
        XCTAssertEqual(wraps.widths(natural: [80, 900]), [80, 220])
        // Twelve columns can't all fit at the floor: wider than the column, so it scrolls.
        let wide = TableLayout(columns: 12, rows: 1, available: 564)
        let w = wide.widths(natural: Array(repeating: 300, count: 12))
        XCTAssertGreaterThan(w.reduce(0, +), 564)
        XCTAssertTrue(w.allSatisfy { $0 >= TableLayout.floor })
    }

    func testTurnEndText() {
        XCTAssertEqual(TurnEndLine.text(ConversationEntry(id: "e", kind: .turnEnd, duration: 134, filesChanged: 3)),
                       "Done in 2m 14s · 3 files changed")
        XCTAssertEqual(TurnEndLine.text(ConversationEntry(id: "e", kind: .turnEnd, duration: 9, filesChanged: 1)),
                       "Done in 9s · 1 file changed")
        XCTAssertEqual(TurnEndLine.text(ConversationEntry(id: "e", kind: .turnEnd, costUSD: 3)), "Done")
        XCTAssertEqual(TurnEndLine.duration(3720), "1h 2m")
        XCTAssertEqual(TurnEndLine.duration(120), "2m")
    }

    func testPromptHeaderNamesWhereItCameFrom() {
        let now = Date()
        let mac = ConversationEntry(id: "p", kind: .prompt, at: now, text: "x", origin: .mac)
        XCTAssertTrue(PromptBubble.header(mac, now: now).hasPrefix("You · "))
        var phone = mac
        phone.origin = .phone
        XCTAssertTrue(PromptBubble.header(phone, now: now).hasPrefix("You on iPhone · "))
        var coral = mac
        coral.origin = .coral
        coral.at = nil
        XCTAssertEqual(PromptBubble.header(coral, now: now), "Coral note")
    }

    func testLiveStepsAreTheNewestOfAnOpenTurn() {
        func item(_ id: String, _ kind: ConversationEntry.Kind) -> ChatItem { ChatItem(ConversationEntry(id: id, kind: kind)) }
        XCTAssertEqual(ChatTranscript.liveSteps([item("1", .prompt), item("2", .steps), item("3", .reply)]), "2")
        XCTAssertNil(ChatTranscript.liveSteps([item("1", .prompt), item("2", .steps), item("3", .turnEnd)]))
    }
}
