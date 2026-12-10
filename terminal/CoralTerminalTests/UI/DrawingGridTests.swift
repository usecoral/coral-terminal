import XCTest
@testable import CoralTerminal

/// Drawings with right-to-left words become a grid of pieces at fixed columns (U.7); every other drawing keeps
/// the single Text it had.
final class DrawingGridTests: XCTestCase {
    private func pieces(_ line: String) -> [String] {
        DrawingGrid.pieces(line).map { "\($0.text)@\($0.column)" }
    }

    func testBordersAloneWordsWithOneSpaceTogether() {
        XCTAssertEqual(pieces("│ │ תוצאה 1          │ │"), ["│@0", "│@2", "תוצאה 1@4", "│@21", "│@23"])
    }

    func testBoxesAndArrowsKeepTheirColumns() {
        let line = "│  בקשה    │ → │   מטמון   │ → │  דירוג   │"
        XCTAssertEqual(pieces(line), [
            "│@0", "בקשה@3", "│@11", "→@13", "│@15", "מטמון@19", "│@27", "→@29", "│@31", "דירוג@34", "│@42",
        ])
        // Each piece's column is where it starts in the line.
        let characters = Array(line)
        for piece in DrawingGrid.pieces(line) {
            XCTAssertEqual(String(characters[piece.column..<piece.column + piece.text.count]), piece.text)
        }
    }

    func testLeadingSpacesOnlyMoveTheColumn() {
        XCTAssertEqual(pieces("                    ↓ החטאה"), ["↓@20", "החטאה@22"])
    }

    func testLinesWithoutHebrewSplitTheSameWay() {
        XCTAssertEqual(pieces("┌──┐   ┌─"), ["┌@0", "─@1", "─@2", "┐@3", "┌@7", "─@8"])
        XCTAssertEqual(pieces("│ p95 181 ms  ▸ x │"), ["│@0", "p95 181 ms@2", "▸@14", "x@16", "│@18"])
        XCTAssertEqual(pieces(""), [])
        XCTAssertEqual(pieces("    "), [])
        XCTAssertEqual(pieces("a b  c"), ["a b@0", "c@5"])
    }

    func testTabsAreAlreadySpaces() {
        let code = CodeContent("│\tשלום\t│")
        XCTAssertEqual(DrawingGrid.pieces(code.lines[0]).map { "\($0.text)@\($0.column)" }, ["│@0", "שלום@5", "│@13"])
    }

    func testOnlyRightToLeftDrawingsUseTheGrid() {
        // English: every sketch and every drawing in a context or plan keeps the single Text.
        for fixture in AskFixtures.all {
            switch fixture.request.content {
            case .questions(let ask):
                for option in ask.questions.flatMap(\.options) {
                    if let preview = option.preview { XCTAssertFalse(DrawingGrid.usesGrid(preview), fixture.id) }
                }
                if let context = ask.context { XCTAssertFalse(drawings(context).contains(where: DrawingGrid.usesGrid)) }
            case .plan(let plan):
                XCTAssertFalse(drawings(plan.markdown).contains(where: DrawingGrid.usesGrid), fixture.id)
            default:
                break
            }
        }
        XCTAssertEqual(drawings(AskFixtures.q8Context).count, 1, "English Q8 has its drawing")
        // Hebrew: Q3's sketches and Q8's drawing do.
        for option in HebrewSamples.searchLayout.options {
            XCTAssertTrue(DrawingGrid.usesGrid(option.preview ?? ""))
        }
        XCTAssertEqual(drawings(HebrewSamples.measured).filter(DrawingGrid.usesGrid).count, 1)
    }

    private func drawings(_ markdown: String) -> [String] {
        ReplyBlock.make(markdown).compactMap {
            if case .code(let code) = $0, code.kind == .drawing { return code.display }
            return nil
        }
    }
}

private extension AskFixtures {
    static var q8Context: String {
        if case .questions(let ask) = q8.request.content { return ask.context ?? "" }
        return ""
    }
}
