import CoralHistory
import XCTest

/// Coral Terminal links CoralHistory, the transcript readers it shares with Coral.
final class HistoryLinkTests: XCTestCase {
    func testCustomTitleAfterAITitleWins() {
        let tail = """
            {"type":"ai-title","aiTitle":"Auto name"}
            {"type":"custom-title","customTitle":"My name"}
            """
        XCTAssertEqual(Transcript.latestTitle(transcriptTail: tail), "My name")
    }
}
