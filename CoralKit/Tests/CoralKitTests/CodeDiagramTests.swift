import CoralKit
import XCTest

final class CodeDiagramTests: XCTestCase {
    func testColumnDiagramReadsEachColumnDown() {
        let code = """
        Your sources                 Claude + the skill                 findnewpath MCP
        ───────────────              ─────────────────────              ────────────────
        LinkedIn PDF / export  ──►   reads, picks out facts,     ──►    get_open_questions
        CV upload                    quotes the source, asks you        add_extras
        Gmail, Slack (connectors)    when unsure                        add_feedback
        Drive, Notion (connectors)                                      rate_skills, answer_energy
                                                                        get_link → you review in the app
        """
        XCTAssertEqual(CodeDiagram.classify(code), .columns([
            .init(title: "Your sources", items: [
                "LinkedIn PDF / export", "CV upload", "Gmail, Slack (connectors)", "Drive, Notion (connectors)",
            ]),
            .init(title: "Claude + the skill", items: ["reads, picks out facts, quotes the source, asks you when unsure"]),
            .init(title: "findnewpath MCP", items: [
                "get_open_questions", "add_extras", "add_feedback", "rate_skills, answer_energy",
                "get_link → you review in the app",
            ]),
        ], flows: true))
    }

    func testColumnsWithoutArrowsDontFlow() {
        let code = "Before      After\n------      -----\nslow        fast\nmanual      automatic"
        XCTAssertEqual(CodeDiagram.classify(code), .columns([
            .init(title: "Before", items: ["slow", "manual"]),
            .init(title: "After", items: ["fast", "automatic"]),
        ], flows: false))
    }

    func testTreeIsADrawing() {
        XCTAssertEqual(CodeDiagram.classify("app/\n├── Coral/\n└── CoralPhone/"), .drawing)
    }

    func testAlignedTextIsADrawing() {
        XCTAssertEqual(CodeDiagram.classify("name      size\nCoral     12 MB\nRelay     3 MB"), .drawing)
    }

    func testCommandsWrap() {
        XCTAssertEqual(CodeDiagram.classify("npm install\nnpm test -- --watch"), .text)
        XCTAssertEqual(CodeDiagram.classify("let x = a - b\n-------"), .text)
    }
}
