import AppKit
import CoralKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The Hebrew samples (U.7): the three recorded cards word for word, the shown list, and the Claude 1
/// conversation. With `CORAL_RENDER_DIR` set, also draws every Hebrew card and message next to its English one.
@MainActor
final class HebrewSamplesTests: XCTestCase {
    private static let recorded = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/asks/he")

    private func payload(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.recorded.appendingPathComponent(name + ".json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object["payload"] as? [String: Any])
    }

    private func recordedQuestion(_ name: String) throws -> [String: Any] {
        let input = try XCTUnwrap(try payload(name)["tool_input"] as? [String: Any])
        return try XCTUnwrap((input["questions"] as? [[String: Any]])?.first)
    }

    private func question(_ fixture: AskFixture) throws -> (QuestionAsk, QueueItem.Question) {
        guard case .questions(let ask) = fixture.request.content, let first = ask.questions.first else {
            throw XCTSkip("not a question")
        }
        return (ask, first)
    }

    private func assertSame(_ question: QueueItem.Question, _ recorded: [String: Any],
                            file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(question.text, recorded["question"] as? String, file: file, line: line)
        XCTAssertEqual(question.header, recorded["header"] as? String, file: file, line: line)
        XCTAssertEqual(question.multiSelect, recorded["multiSelect"] as? Bool, file: file, line: line)
        let options = try XCTUnwrap(recorded["options"] as? [[String: Any]])
        XCTAssertEqual(question.options.count, options.count, file: file, line: line)
        for (option, raw) in zip(question.options, options) {
            XCTAssertEqual(option.label, raw["label"] as? String, file: file, line: line)
            XCTAssertEqual(option.description, raw["description"] as? String, file: file, line: line)
            XCTAssertEqual(option.preview, raw["preview"] as? String, file: file, line: line)
        }
    }

    // MARK: Fixtures

    func testHebrewCardsAreTheRecordedPayloads() throws {
        let (q3, q3Question) = try question(HebrewSamples.q3)
        try assertSame(q3Question, try recordedQuestion("he-Q3-claude-PreToolUse"))
        XCTAssertEqual(q3.notePlaceholder, "Add a note for Claude (optional)")

        let input = try XCTUnwrap(try payload("he-P1-claude-PreToolUse")["tool_input"] as? [String: Any])
        XCTAssertEqual(HebrewSamples.p1.request.content, .plan(PlanAsk(markdown: try XCTUnwrap(input["plan"] as? String))))

        let (q8, q8Question) = try question(HebrewSamples.q8)
        try assertSame(q8Question, try recordedQuestion("he-Q8-claude-PermissionRequest"))
        let message = try XCTUnwrap(try payload("he-Q8-claude-transcript-message")["message"] as? [String: Any])
        let content = try XCTUnwrap((message["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(q8.context, content["text"] as? String)

        XCTAssertEqual(HebrewSamples.fixtures.map(\.title), [
            "Q3 · Choices with a sketch · Hebrew", "P1 · A plan to approve · Hebrew",
            "Q8 · A question after a table and a drawing · Hebrew",
        ])
        for fixture in HebrewSamples.fixtures {
            XCTAssertEqual(fixture.request.agent, AskFixtures.claude)
            XCTAssertFalse(String(describing: fixture.request).contains("\u{2014}"), fixture.id)
        }
    }

    func testShownListSwapsOnlyQ3P1AndQ8() {
        let english = AskFixtures.shown(hebrew: false)
        XCTAssertEqual(english.map(\.id), AskFixtures.all.map(\.id))
        XCTAssertEqual(english.map(\.request), AskFixtures.all.map(\.request))
        XCTAssertEqual(english.map(\.name), AskFixtures.all.map(\.name))

        let hebrew = AskFixtures.shown(hebrew: true)
        XCTAssertEqual(hebrew.map(\.id), AskFixtures.all.map(\.id))
        for (shown, original) in zip(hebrew, AskFixtures.all) {
            if ["Q3", "P1", "Q8"].contains(original.id) {
                XCTAssertEqual(shown.request, HebrewSamples.fixture(original.id)?.request, original.id)
                XCTAssertNotEqual(shown.request, original.request, original.id)
                XCTAssertTrue(shown.name.hasSuffix(" · Hebrew"))
            } else {
                XCTAssertEqual(shown.request, original.request, original.id)
                XCTAssertEqual(shown.name, original.name)
            }
        }
    }

    func testGalleryFollowsTheSwitchOnTheSameCard() {
        let model = AskGalleryModel(initial: "P1", hebrew: false)
        XCTAssertEqual(model.fixture.id, "P1")
        XCTAssertEqual(model.card.request, AskFixtures.p1.request)
        model.setHebrew(true)
        XCTAssertEqual(model.fixture.id, "P1")
        XCTAssertEqual(model.card.request, HebrewSamples.p1.request)
        model.setHebrew(false)
        XCTAssertEqual(model.card.request, AskFixtures.p1.request)
        XCTAssertEqual(AskGalleryModel(initial: "nope", hebrew: false).fixture.id, "Q1")
    }

    // MARK: Conversation

    func testConversationReadsAsThreePromptsAndTwoReplies() throws {
        let url = try HebrewSamples.conversationFile()
        XCTAssertTrue(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        let page = try XCTUnwrap(ChatSession.read(url.path, before: nil, working: false).page)
        let talk = page.items.filter { $0.entry.kind == .prompt || $0.entry.kind == .reply }
        XCTAssertEqual(talk.map(\.entry.kind), [.prompt, .reply, .prompt, .reply, .prompt])
        let lines = HebrewSamples.conversation
        for (item, line) in zip(talk, lines) {
            XCTAssertEqual(item.entry.text.trimmingCharacters(in: .whitespacesAndNewlines),
                           line.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        XCTAssertEqual(talk[1].blocks.count, 3, "the plan: heading, list, table")
        XCTAssertNotNil(talk[0].entry.at)
    }

    // MARK: Renders

    /// Draws each Hebrew card and message, and English Q3, P1 and Q8, in light and dark, when `CORAL_RENDER_DIR`
    /// is set (`TEST_RUNNER_CORAL_RENDER_DIR=<dir> xcodebuild test …`).
    func testRenders() throws {
        guard let dir = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"], !dir.isEmpty else {
            throw XCTSkip("set CORAL_RENDER_DIR to draw the Hebrew samples")
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        func card(_ fixture: AskFixture, down: Int = 0) -> AskCardState {
            let state = AskCardState(request: fixture.request)
            for _ in 0..<down { state.handle(.down) }
            return state
        }
        let page = try XCTUnwrap(ChatSession.read(try HebrewSamples.conversationFile().path, before: nil,
                                                  working: false).page)
        let prompts = page.items.filter { $0.entry.kind == .prompt }
        let replies = page.items.filter { $0.entry.kind == .reply }

        var shots: [(String, AnyView)] = [
            ("card-Q3-he-1", AnyView(cardShot(card(HebrewSamples.q3)))),
            ("card-Q3-he-2", AnyView(cardShot(card(HebrewSamples.q3, down: 1)))),
            ("card-P1-he", AnyView(cardShot(card(HebrewSamples.p1)))),
            ("card-Q8-he", AnyView(cardShot(card(HebrewSamples.q8)))),
            ("card-Q3-en-1", AnyView(cardShot(card(AskFixtures.q3)))),
            ("card-P1-en", AnyView(cardShot(card(AskFixtures.p1)))),
            ("card-Q8-en", AnyView(cardShot(card(AskFixtures.q8)))),
            ("reply-plan-he", AnyView(chatShot(ReplyBlocks(blocks: replies[0].blocks)))),
            ("reply-4-he", AnyView(chatShot(ReplyBlocks(blocks: replies[1].blocks)))),
            ("prompt-he", AnyView(chatShot(VStack(spacing: 16) {
                PromptBubble(entry: prompts[0].entry)
                PromptBubble(entry: prompts[2].entry)
                PromptBubble(entry: prompts[1].entry)
            }))),
            ("chat-he", AnyView(chatShot(VStack(alignment: .leading, spacing: 20) {
                ForEach(page.items) { ChatEntryView(item: $0) }
            }))),
            ("table-he-narrow", AnyView(chatShot(ReplyBlocks(blocks: ReplyBlock.make(HebrewSamples.measured)),
                                                 width: 300))),
        ]
        shots.append(("mixed-he", AnyView(chatShot(ReplyBlocks(blocks: ReplyBlock.make(
            "`notes.txt` נוצר בהצלחה.\n\nחלון קופץ מרכזי לחיפוש מהיר, שהלוגיקה שלו נמצאת ב-search.ts.\n\n"
                + "- `cat notes.txt` מדפיס שלום.\n- שורה שנייה.\n\nThe English line stays left, with עברית inside."))))))
        shots.append(("table-he-wide", AnyView(chatShot(ReplyBlocks(blocks: ReplyBlock.make(
            "| אפשרות | p95 | זיכרון | זמן בנייה | סיכון | הערות |\n|---|---|---|---|---|---|\n"
                + "| מטמון שאילתות | 181 ms | +40 MB | שעה | נמוך | ממלא את המטמון בהפעלה |\n"
                + "| שכתוב ranker.ts | 193 ms | +0 MB | יום | בינוני | צריך בדיקות חדשות |")), width: 300))))
        shots.append(("reply-en", AnyView(chatShot(ReplyBlocks(blocks: ReplyBlock.make(AskFixtures.plan))))))
        for (name, view) in shots {
            for dark in [false, true] {
                try render(view.environment(\.colorScheme, dark ? .dark : .light), dark: dark,
                           to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    private func cardShot(_ state: AskCardState) -> some View {
        AskCardView(state: state)
            .frame(width: AskStyle.maxWidth)
            .padding(24)
            .background(AskStyle.canvas)
            .environment(\.chatStaticRender, true)
    }

    private func chatShot(_ content: some View, width: CGFloat = 564) -> some View {
        content
            .environment(\.chatColumnWidth, width)
            .frame(width: width)
            .padding(24)
            .background(Theme.canvas)
            .environment(\.chatStaticRender, true)
    }

    private func render(_ view: some View, dark: Bool, to url: URL) throws {
        var image: NSImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            image = renderer.nsImage
        }
        let drawn = try XCTUnwrap(image)
        let tiff = try XCTUnwrap(drawn.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
