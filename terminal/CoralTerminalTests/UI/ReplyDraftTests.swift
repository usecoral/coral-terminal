import CoralHistory
import TerminalKit
import XCTest
@testable import CoralTerminal

/// Copy cards (Figma CC1 to CC6): what an agent marks as an email or message, the person's own version of it, and
/// how that version reaches the agent.
@MainActor
final class ReplyDraftTests: XCTestCase {
    private let reply = """
    Here's a reply:

    ```email
    To: Dwight <dwight@example.com>
    Subject: Re: Search feels slow

    Hi Dwight,

    - fixed + live
    Subject: stays in the body

    Best,
    Pam
    ```

    Nothing has been sent.
    """

    private func email() throws -> ReplyDraft {
        let blocks = ReplyBlock.make(reply, drafts: true)
        XCTAssertEqual(blocks.count, 3)
        guard case .draft(let draft) = blocks[1] else { throw XCTSkip("no card: \(blocks)") }
        return draft
    }

    func testAnEmailFenceIsACardWithItsHeadersApart() throws {
        guard case .draft(let draft) = ReplyBlock.make(reply, drafts: true)[1] else { return XCTFail("no card") }
        XCTAssertEqual(draft.to, "Dwight <dwight@example.com>")
        XCTAssertEqual(draft.subject, "Re: Search feels slow")
        XCTAssertEqual(draft.fields, [.to, .subject])
        XCTAssertEqual(draft.body, "Hi Dwight,\n\n- fixed + live\nSubject: stays in the body\n\nBest,\nPam")
        XCTAssertEqual(ReplyDraft(draft.text, info: "email"), draft)
    }

    func testOnlyAChatsRepliesMakeCards() {
        guard case .code = ReplyBlock.make(reply)[1] else { return XCTFail("a file or a plan keeps its code block") }
        guard case .code = ReplyBlock.make("```swift\nlet x = 1\n```", drafts: true)[0] else { return XCTFail() }
        guard case .code = ReplyBlock.make("```\nTo: a@b.c\n```", drafts: true)[0] else { return XCTFail() }
        XCTAssertNil(ReplyDraft("", info: "message"))
        XCTAssertNil(ReplyDraft("To: a@b.c", info: "email"), "headers alone aren't an email")
    }

    func testAMessageKeepsEveryLine() {
        XCTAssertEqual(ReplyDraft("To: all\nShip it", info: "message")?.body, "To: all\nShip it")
        XCTAssertEqual(ReplyDraft("Just this", info: "Email")?.fields, [])
    }

    func testDirectionAndLabelsFollowTheText() {
        let hebrew = ReplyDraft("To: a@b.c\nSubject: x\n\nהיי דווייט", info: "email")
        XCTAssertEqual(hebrew?.isRightToLeft, true)
        XCTAssertEqual(hebrew?.isHebrew, true)
        let arabic = ReplyDraft("مرحبا", info: "email")
        XCTAssertEqual(arabic?.isRightToLeft, true)
        XCTAssertEqual(arabic?.isHebrew, false)
    }

    func testTheMailLinkCantCarryFieldsOfItsOwn() throws {
        XCTAssertEqual(try email().mailLink?.absoluteString.hasPrefix("mailto:dwight@example.com?subject=Re%3A%20Search%20feels%20slow&body=Hi%20Dwight%2C%0D%0A"), true)
        let sly = ReplyDraft(kind: .email, to: "a@b.c?bcc=evil@x.y&attach=/etc/passwd", subject: "x&bcc=evil@x.y", body: "1 + 1\n&cc=z")
        let link = try XCTUnwrap(sly.mailLink?.absoluteString)
        XCTAssertEqual(link.filter { $0 == "?" }.count, 1)
        XCTAssertEqual(link.filter { $0 == "&" }.count, 1)
        XCTAssertFalse(link.contains("bcc="))
        XCTAssertFalse(link.contains("+"))
        XCTAssertNil(ReplyDraft(kind: .message, body: "x").mailLink)
        XCTAssertEqual(ReplyDraft(kind: .email, to: "Dwight", body: "x").mailLink?.absoluteString, "mailto:?body=x")
    }

    func testAnEditGoesWithTheNextMessageOnce() throws {
        let original = try email()
        let edits = DraftEdits(fileURL: nil)
        XCTAssertTrue(edits.forNextMessage(in: "a.jsonl").isEmpty)
        var mine = original
        mine.body = "Shorter."
        edits.set(mine, for: original, session: "a.jsonl")
        XCTAssertEqual(edits.current(original, session: "a.jsonl"), mine)
        XCTAssertEqual(edits.current(original, session: "b.jsonl"), original, "another chat has its own")
        XCTAssertTrue(edits.forNextMessage(in: "b.jsonl").isEmpty)
        let waiting = edits.forNextMessage(in: "a.jsonl")
        XCTAssertEqual(waiting.map(\.draft), [mine])
        edits.ride(waiting)
        XCTAssertTrue(edits.forNextMessage(in: "a.jsonl").isEmpty, "on its way: never in two messages")
        edits.rideEnded(waiting, landed: false)
        XCTAssertEqual(edits.forNextMessage(in: "a.jsonl"), waiting, "it didn't go in: it waits again")
        edits.ride(waiting)
        edits.rideEnded(waiting, landed: true)
        XCTAssertTrue(edits.forNextMessage(in: "a.jsonl").isEmpty)
        // The agent has the person's version now, so going back to its own is news to it.
        edits.set(original, for: original, session: "a.jsonl")
        XCTAssertEqual(edits.forNextMessage(in: "a.jsonl").map(\.draft), [original])
    }

    func testTheChipsXHoldsAnEditUntilItChangesAgain() throws {
        let original = try email()
        let edits = DraftEdits(fileURL: nil)
        var mine = original
        mine.subject = "New"
        edits.set(mine, for: original, session: "a")
        edits.hold(edits.forNextMessage(in: "a")[0].id)
        XCTAssertTrue(edits.forNextMessage(in: "a").isEmpty)
        XCTAssertEqual(edits.current(original, session: "a"), mine, "the card keeps it")
        mine.subject = "Newer"
        edits.set(mine, for: original, session: "a")
        XCTAssertEqual(edits.forNextMessage(in: "a").count, 1)
        edits.set(original, for: original, session: "a")
        XCTAssertTrue(edits.edits.isEmpty, "back to the agent's own: nothing kept")
    }

    func testEditsNeverGoAloneOrInFrontOfACommand() {
        XCTAssertTrue(DraftEdits.carries("save it as a draft"))
        for typed in ["", " \n", "/clear", "!ls"] { XCTAssertFalse(DraftEdits.carries(typed), typed) }
    }

    func testTheAgentGetsTheWholeVersionInAFenceThatHolds() {
        let draft = ReplyDraft(kind: .message, body: "Run\n```\nnpm test\n```")
        XCTAssertEqual(draft.forAgent, "I edited the message you wrote. My version:\n````message\nRun\n```\nnpm test\n```\n````")
    }

    func testEditsSurviveARestartInAFileOnlyThePersonReads() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "draft-edits-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "draft-edits.json")
        let original = try email()
        var mine = original
        mine.body = "Mine"
        let edits = DraftEdits(fileURL: file)
        edits.set(mine, for: original, session: "a")
        edits.save()
        XCTAssertEqual(DraftEdits(fileURL: file).current(original, session: "a"), mine)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testAnEditMadeWhileItsMessageGoesInWaitsForTheNext() throws {
        let original = try email()
        let edits = DraftEdits(fileURL: nil)
        var mine = original
        mine.body = "One"
        edits.set(mine, for: original, session: "a")
        let riding = edits.forNextMessage(in: "a")
        edits.ride(riding)
        edits.set(original, for: original, session: "a")
        edits.rideEnded(riding, landed: true)
        XCTAssertEqual(edits.forNextMessage(in: "a").map(\.draft), [original], "the agent has One: going back is news")
    }

    func testTheSameWordsWrittenAgainAreACardOfTheirOwn() throws {
        let original = try email()
        let edits = DraftEdits(fileURL: nil)
        var mine = original
        mine.body = "Mine"
        edits.set(mine, for: original, session: "a", place: "r1#1")
        XCTAssertEqual(edits.current(original, session: "a", place: "r1#1"), mine)
        XCTAssertEqual(edits.current(original, session: "a", place: "r2#1"), original)
    }

    func testEditsGoAfterThirtyDays() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "draft-edits-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let original = try email()
        var mine = original
        mine.body = "Mine"
        let edits = DraftEdits(fileURL: file)
        edits.set(mine, for: original, session: "a")
        edits.save()
        let day: TimeInterval = 86_400
        XCTAssertEqual(DraftEdits(fileURL: file, now: Date() + 29 * day).edits.count, 1)
        XCTAssertTrue(DraftEdits(fileURL: file, now: Date() + 31 * day).edits.isEmpty)
    }

    func testNothingHiddenGetsIntoACard() {
        let sly = "Hi\u{202E}\u{200B} all\u{1B}[31m\u{E0041}\u{2028}Bye\rx\u{200D}\u{200D}\u{200C}y"
        XCTAssertEqual(ReplyDraft(sly, info: "message")?.body, "Hi all[31m\nBye\nx\u{200D}y")
        for kept in ["👩\u{200D}💻 ❤\u{FE0F}\u{200D}🔥 1\u{FE0F}\u{20E3}", "می\u{200C}خواهم", "שלום, מה נשמע?"] {
            XCTAssertEqual(ReplyDraft(kept, info: "message")?.body, kept)
        }
        let edited = ReplyDraft(kind: .message, body: "a``\u{200B}`b")
        XCTAssertTrue(edited.forAgent.hasSuffix("````message\na```b\n````"), edited.forAgent)
        let to = ReplyDraft(kind: .email, to: "a@b.c, evil@x.y\rq, z\u{200B}@x.y, d@e.f", body: "x")
        XCTAssertEqual(to.mailLink?.absoluteString, "mailto:a@b.c,d@e.f?body=x")
    }

    func testAMessageWithACodeBlockInsideStaysWhole() {
        let reply = "Here:\n\n````message\nRun this:\n```\nnpm test\n```\nThanks\n````\n\nSent nothing."
        let blocks = ReplyBlock.make(reply, drafts: true)
        XCTAssertEqual(blocks.count, 3)
        guard case .draft(let draft) = blocks[1] else { return XCTFail("\(blocks)") }
        XCTAssertEqual(draft.body, "Run this:\n```\nnpm test\n```\nThanks")
    }

    func testASentMessageShowsItsEditsApartFromThePersonsWords() {
        let mail = ReplyDraft(kind: .email, to: "a@b.c", subject: "Hi", body: "Run\n```\nnpm test\n```\n\nThanks\n")
        let note = ReplyDraft(kind: .message, body: "שלום")
        let message = MessageSend.Message(text: "what did I change?\n\n```\nx\n```", edited: [
            .init(id: "1", draft: mail), .init(id: "2", draft: note),
        ])
        let sent = SentEdit.split(message.typed)
        XCTAssertEqual(sent.edits, [SentEdit(kind: .email, text: mail.text), SentEdit(kind: .message, text: "שלום")])
        XCTAssertEqual(sent.words, message.text)
    }

    /// Claude Code keeps a pasted message in a wrapper of its own.
    func testTheEditIsFoundInClaudeCodesOwnFile() throws {
        let typed = MessageSend.Message(text: "what did I change", edited: [
            .init(id: "1", draft: ReplyDraft(kind: .message, body: "Mine")),
        ]).typed
        let line: [String: Any] = ["type": "user", "uuid": "u1", "timestamp": "2026-12-24T14:24:00.000Z", "message": [
            "role": "user", "content": "\n\n<pasted_content id=\"95b1\">\n\(typed)\n</pasted_content id=\"95b1\">\n"]]
        let file = FileManager.default.temporaryDirectory.appending(path: "sent-edit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try (JSONSerialization.data(withJSONObject: line) + Data("\n".utf8)).write(to: file)
        let entry = try XCTUnwrap(ConversationReader.page(transcriptAt: file.path, before: nil, limit: 10)?.entries.first)
        let sent = SentEdit.split(entry.text)
        XCTAssertEqual(sent.edits, [SentEdit(kind: .message, text: "Mine")])
        XCTAssertEqual(sent.words, "what did I change")
    }

    /// The edit rides in front, the note about a mentioned agent (T5.24) at the end: the bubble shows neither.
    func testAnEditAndAMentionBothLeaveThePersonsWords() {
        let mention = AgentMention(tab: "T", alias: "c2", title: "Fix auth", run: nil)
        let typed = ReplyDraft(kind: .message, body: "Mine").forAgent + "\n\nshow it to \(mention.token)" + AgentMention.note([mention])
        let sent = SentEdit.split(typed)
        XCTAssertEqual(sent.edits, [SentEdit(kind: .message, text: "Mine")])
        XCTAssertEqual(AgentMention.withoutNote(sent.words), "show it to @c2 (Fix auth)")
    }

    func testOnlyWhatCoralWritesLeavesASentMessage() {
        let lead = "I edited the message you wrote. My version:\n"
        for text in ["hello", lead, lead + "```message\nMine\n```", lead + "```message\nMine\n```\n\n",
                     lead + "```message\nMine\n\nno end", lead + "```email\nMine\n```\n\nhi", lead + "``message\nMine\n``\n\nhi",
                     "Look: " + lead + "```message\nMine\n```\n\nhi", lead + "```message\nMi\u{200B}ne\n```\n\nhi"] {
            let sent = SentEdit.split(text)
            XCTAssertEqual(sent.edits, [], text)
            XCTAssertEqual(sent.words, text)
        }
    }

    func testAFailedMessageComesBackWithoutTheEditInIt() {
        let waiting = DraftEdits.Waiting(id: "k", draft: ReplyDraft(kind: .message, body: "Mine"))
        let message = MessageSend.Message(text: "looks good?", edited: [waiting])
        XCTAssertEqual(message.typed, waiting.draft.forAgent + "\n\nlooks good?")
        XCTAssertEqual(MessageSend.returned([(message, false)]).text, "looks good?")
    }

    func testTheGuideReachesAgentsBeforeClaudeCodeCutsInstructionsOff() throws {
        let line = try XCTUnwrap(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#as String?)
        guard case .reply(let text) = FaceMCP.handle(line, version: "1", tab: nil) else { return XCTFail() }
        let hello = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let words = try XCTUnwrap((hello["result"] as? [String: Any])?["instructions"] as? String)
        let end = try XCTUnwrap(words.range(of: FaceDraft.guide)?.upperBound)
        XCTAssertLessThan(words.distance(from: words.startIndex, to: end), 1900)
    }
}
