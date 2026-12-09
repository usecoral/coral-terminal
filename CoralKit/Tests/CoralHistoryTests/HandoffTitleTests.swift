import CoralHistory
import XCTest

/// The name a hand off gives the session that continues it: the note's title, Coral's note found in its first prompt,
/// and the person's own handoff file named there.
final class HandoffTitleTests: XCTestCase {
    func testTitleFromNote() {
        let cases: [(String, String?)] = [
            ("# Search speed\n## Done\nx", "Search speed"),
            ("\n\n# Handoff: Coral docs nav and site content\n", "Coral docs nav and site content"),
            ("# Handoff note \u{2014} fix the `login` redirect.", "Fix the login redirect"),
            ("# HANDOFF | **Billing** webhooks", "Billing webhooks"),
            ("---\ndate: 2026-11-16\n---\n# Release steps", "Release steps"),
            ("# One two three four five six seven eight", "One two three four five six"),
            ("# Port the API (v2)", "Port the API (v2)"),
            ("# Rename \"foo\".", "Rename \"foo\""),
            ("# iOS build signing", "iOS build signing"),
            ("# Session handoff: billing webhooks", "Billing webhooks"),
            ("# Handoff notes: login fix", "Login fix"),
            ("# Handoff 2026-11-16", nil),
            ("# Handoff", nil),
            ("# Handoff document", nil),
            ("## Done\nThe work.", nil),
            ("Notes with no heading", nil),
            ("", nil),
        ]
        for (note, title) in cases { XCTAssertEqual(HandoffPrompt.title(fromNote: note), title, note) }
    }

    func testShortTitleKeepsToFortyCharacters() {
        XCTAssertEqual(HandoffPrompt.shortTitle("Internationalization localization configuration rework"),
                       "Internationalization localization")
        XCTAssertEqual(HandoffPrompt.shortTitle("Supercalifragilisticexpialidocious-and-then-some-more-words"),
                       "Supercalifragilisticexpialidocious-and-\u{2026}")
        XCTAssertNil(HandoffPrompt.shortTitle("  ...  "))
        XCTAssertEqual(HandoffPrompt.shortTitle("Fix \u{202E}gol\u{200B}in\u{7}"), "Fix golin")
    }

    func testNoteInContinuePrompt() {
        let note = "# Search speed\n## Done\nx\n---\nin the note"
        XCTAssertEqual(HandoffPrompt.note(inContinuePrompt: HandoffPrompt.continuePrompt(note: note)), note)
        XCTAssertEqual(HandoffPrompt.note(inContinuePrompt: HandoffPrompt.continuePrompt(note: note, history: "/h.md")), note)
        XCTAssertNil(HandoffPrompt.note(inContinuePrompt: "Make search fast\n---\nx\n---"))
    }

    func testNoteFileInPrompt() {
        // macOS mktemp's name for the handoff skill's file.
        XCTAssertEqual(HandoffPrompt.noteFile(inPrompt: "cotninue  /var/folders/T/handoff-XXXXXX.md.5H3D64CH3U"),
                       "/var/folders/T/handoff-XXXXXX.md.5H3D64CH3U")
        XCTAssertEqual(HandoffPrompt.noteFile(inPrompt: "continue /var/folders/T/handoff-5H3D.md"),
                       "/var/folders/T/handoff-5H3D.md")
        XCTAssertEqual(HandoffPrompt.noteFile(inPrompt: "read @/code/docs/HANDOFF.md."), "/code/docs/HANDOFF.md")
        XCTAssertEqual(HandoffPrompt.noteFile(inPrompt: "pick up `~/notes/handoff.md`"),
                       NSHomeDirectory() + "/notes/handoff.md")
        XCTAssertNil(HandoffPrompt.noteFile(inPrompt: "continue docs/handoff.md"))
        XCTAssertNil(HandoffPrompt.noteFile(inPrompt: "continue /code/handoff/notes.md"))
        XCTAssertNil(HandoffPrompt.noteFile(inPrompt: "Make search fast"))
    }

    func testFirstPromptAndSessionTitle() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"/clear"}}"#,
            #"{"type":"user","message":{"role":"user","content":"continue /tmp/handoff-1.md"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"On it."}]}}"#,
            #"{"type":"ai-title","aiTitle":"Fix the login redirect"}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        XCTAssertEqual(SessionStory.firstPrompt(transcriptAt: url.path), "continue /tmp/handoff-1.md")
        XCTAssertEqual(SessionStory.sessionTitle(transcriptAt: url.path), "Fix the login redirect")
        XCTAssertNil(SessionStory.firstPrompt(transcriptAt: url.path + ".gone"))
    }
}
