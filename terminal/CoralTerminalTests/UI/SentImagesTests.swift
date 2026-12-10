import CoralKit
import XCTest
@testable import CoralTerminal

/// When a pasted image counts as sent (T5.7), which is when the inspector lists it: Claude Code's own numbers, a
/// turn starting for the other agents, Return in a Terminal. Over a temp folder.
@MainActor
final class SentImagesTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var store: PastedImageStore!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    /// The stores' clock: an hour after `t0`, so what a test pastes around then is fresh whenever the test runs.
    private nonisolated var clock: @Sendable () -> Date {
        let now = t0 + 3600
        return { now }
    }
    private let running = "0e1673a1-c404-46fe-9252-e135a5c76bbb"
    private let earlier = "509fafdb-8514-456b-99e3-897f78f0b562"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SentImagesTests-\(UUID().uuidString)")
        folder = root.appending(path: "Images")
        store = PastedImageStore(folder: folder, now: clock)
        SampleImages.State.shared.tabs = []
    }

    override func tearDownWithError() throws {
        SampleImages.State.shared.tabs = []
        try? FileManager.default.removeItem(at: root)
    }

    private func makeUI() -> WorkspaceUI {
        WorkspaceUI(defaults: UserDefaults(suiteName: "SentImagesTests-\(UUID().uuidString)")!, images: store)
    }

    private func paste(_ gray: CGFloat, tab: String = "t", at seconds: TimeInterval = 0) throws -> PastedImage {
        try store.save(TestImages.data(gray: gray), tab: tab, at: t0 + seconds)
    }

    private func sent(_ tab: String = "t") -> [String] { store.sentImages(for: tab).map(\.id) }

    private func claudeFile(_ session: String) -> String { "/Users/me/.claude/projects/-Users-me-app/\(session).jsonl" }

    /// An image of a sent message in `session`'s file.
    private func inMessage(_ number: Int?, session: String, at offset: UInt64 = 10) -> ConversationImage {
        ConversationImage(file: claudeFile(session), offset: offset, length: 100, index: 0, number: number,
                          mediaType: "image/png")
    }

    // MARK: The flag

    func testAPastedImageIsNotSentUntilMarkedAndThatIsKept() throws {
        let draft = try paste(0.1), other = try paste(0.2, at: 1)
        XCTAssertFalse(draft.sent)
        XCTAssertEqual(sent(), [], "pasted into the agent's draft: nothing for the inspector yet")
        store.markSent([other])
        XCTAssertEqual(sent(), [other.id])
        XCTAssertEqual(store.images(for: "t").map(\.sent), [false, true])
        store.markSent([other])
        XCTAssertEqual(sent(), [other.id], "twice changes nothing")
        // A new store over the same folder (a relaunch) reads it back.
        let again = PastedImageStore(folder: folder, now: clock)
        XCTAssertEqual(again.images(for: "t").map(\.sent), [false, true])
        XCTAssertEqual(again.sentImages(for: "t").map(\.id), [other.id])
        // One deleted from the draft is gone from everything.
        store.remove(draft)
        XCTAssertEqual(store.images(for: "t").map(\.id), [other.id])
    }

    func testAnIndexFromBeforeTheFlagReadsAsNotSent() throws {
        let image = try paste(0.1)
        store.markSent([image])
        // The index as it was written before: no word about sent.
        let index = folder.appending(path: "t/index.json")
        let old = #"{"images":{"\#(image.id)":{"w":4,"h":6,"n":2,"s":"\#(running)"}}}"#
        try Data(old.utf8).write(to: index)
        let read = try XCTUnwrap(PastedImageStore(folder: folder, now: clock).images(for: "t").first)
        XCTAssertEqual(read.number, 2)
        XCTAssertFalse(read.sent)
        // And what is written now leaves the word out for what isn't sent.
        let unsent = try paste(0.3, tab: "u")
        let text = try String(contentsOf: folder.appending(path: "u/index.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("sent"), text)
        store.markSent([unsent])
        XCTAssertTrue(try String(contentsOf: folder.appending(path: "u/index.json"), encoding: .utf8).contains(#""sent":true"#))
    }

    // MARK: Claude Code: by number

    func testOnlyTheNumbersOfTheSessionsOwnFileCount() {
        let found = [inMessage(1, session: running), inMessage(3, session: running, at: 20), inMessage(nil, session: running, at: 30),
                     inMessage(7, session: earlier, at: 40),
                     ConversationImage(file: "/Users/me/.codex/sessions/rollout-x.jsonl", offset: 0, length: 9, index: 0, number: 5)]
        XCTAssertEqual(SentImages.numbers(in: found, session: running), [1, 3])
        XCTAssertEqual(SentImages.numbers(in: found, session: earlier), [7])
        XCTAssertEqual(SentImages.numbers(in: [], session: running), [])
    }

    func testAMessagesNumbersSendTheTabsImagesOfThatSession() throws {
        let one = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.1), number: 1, tab: "t", session: running))
        let two = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.2), number: 2, tab: "t", session: running))
        let old = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.3), number: 1, tab: "t", session: earlier))
        let elsewhere = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.4), number: 1, tab: "u", session: running))
        XCTAssertEqual(sent(), [], "numbered by the agent, still in its draft")
        store.markSent(tab: "t", numbers: [1], session: running)
        XCTAssertEqual(sent(), [one.id], "image 1 of the running session only")
        XCTAssertFalse(store.images(for: "t").first { $0.id == old.id }!.sent, "an earlier session's image 1 is another image")
        XCTAssertEqual(sent("u"), [], "another tab's is untouched")
        store.markSent(tab: "t", numbers: [2, 9], session: running)
        XCTAssertEqual(Set(sent()), [one.id, two.id], "a number the tab has no image for changes nothing")
        store.markSent(tab: "../up", numbers: [1], session: running)
        _ = elsewhere
    }

    func testAnImageThatLearnsItsNumberAfterTheMessageWasReadIsSentAtOnce() throws {
        // The conversation was read first: the message carries image 4. Claude Code's own copy is found a moment later.
        let pasted = try paste(0.1)
        store.markSent(tab: "t", numbers: [4], session: running)
        XCTAssertEqual(sent(), [])
        let adopted = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.1), number: 4, tab: "t", session: running))
        XCTAssertEqual(adopted.id, pasted.id)
        XCTAssertTrue(adopted.sent)
        XCTAssertEqual(sent(), [pasted.id])
        // A copy of the agent's own file for a sent number is sent too; one for another number is not.
        let copy = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.5), number: 5, tab: "t", session: running))
        XCTAssertFalse(copy.sent)
        store.markSent(tab: "t", numbers: [6], session: running)
        XCTAssertTrue(try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.6), number: 6, tab: "t", session: running)).sent)
        // The numbers are the session's: the same number in another session says nothing.
        XCTAssertFalse(try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.7), number: 6, tab: "t", session: earlier)).sent)
    }

    func testAConversationReadInAClaudeTabMarksItsImages() throws {
        let ui = makeUI()
        let one = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.1), number: 1, tab: "t", session: running))
        let draft = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.2), number: 2, tab: "t", session: running))
        // No Claude Code there, as far as the window knows: its numbers name nothing.
        ui.imagesInMessages([inMessage(1, session: running)], tab: "t")
        XCTAssertFalse(ui.hasImages("t"))
        ui.claudeSession = { [running] in $0 == "t" ? running : nil }
        // Another session's file shown in the tab ("Open session file…") says nothing about this one's images.
        ui.imagesInMessages([inMessage(1, session: earlier), inMessage(2, session: earlier)], tab: "t")
        XCTAssertFalse(ui.hasImages("t"))
        // The way the store hears of it in the app: the chat store hands on what a session read.
        ui.chats.imagesInMessages = { [weak ui] tab, found in ui?.imagesInMessages(found, tab: tab) }
        ui.chats.imagesInMessages("t", [inMessage(1, session: running)])
        XCTAssertTrue(ui.hasImages("t"))
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 1)
        XCTAssertEqual(sent(), [one.id], "image 2 is still in the draft")
        XCTAssertFalse(store.images(for: "t").first { $0.id == draft.id }!.sent)
    }

    // MARK: An agent's state

    func testATurnStartsWhenARestingAgentWorks() {
        XCTAssertTrue(SentImages.startsTurn(from: .done, to: .working))
        XCTAssertTrue(SentImages.startsTurn(from: .idle, to: .working))
        XCTAssertTrue(SentImages.startsTurn(from: nil, to: .working))
        XCTAssertFalse(SentImages.startsTurn(from: .working, to: .working), "another hook of the same turn")
        XCTAssertFalse(SentImages.startsTurn(from: .needsYou, to: .working), "it goes on after a question")
        for status in [AgentStatus.done, .idle, .needsYou] {
            XCTAssertFalse(SentImages.startsTurn(from: .working, to: status))
        }
    }

    func testOnlyClaudeCodesStateReadsItsConversationAndNoStateSendsAnything() throws {
        let ui = makeUI()
        XCTAssertFalse(ui.readsConversationForImages(.working, after: .done, tab: "t").read, "no images, nothing to do")
        let pasted = try paste(0.1, at: -10)
        // Codex, OpenCode, Copilot, a Terminal: a turn that starts says nothing about any one image.
        XCTAssertFalse(ui.readsConversationForImages(.working, after: .done, tab: "t").read)
        XCTAssertEqual(sent(), [], "nothing is ever marked sent by a turn starting")
        // Claude Code: its file is read, on every state, and once more when a turn starts.
        ui.claudeSession = { [running] in $0 == "t" ? running : nil }
        XCTAssertTrue(ui.readsConversationForImages(.working, after: .done, tab: "t") == (true, true))
        XCTAssertTrue(ui.readsConversationForImages(.done, after: .working, tab: "t") == (true, false))
        XCTAssertFalse(ui.readsConversationForImages(.working, after: .done, tab: "u").read)
        // Everything sent: the file isn't read for images any more.
        store.markSent([pasted])
        XCTAssertFalse(ui.readsConversationForImages(.working, after: .done, tab: "t").read)
    }

    // MARK: A paste in the terminal: at Return

    /// The path of `image` as ⌘V pastes it into a shell's line.
    private func pastedPath(_ image: PastedImage) -> String { ImagePaste.escaped(image.file.path) }

    func testReturnSendsTheImageWhoseFileNameIsOnTheLine() throws {
        let image = try paste(0.1, at: -5)
        let screen = "Last login: Fri Nov 13\n~/code/app % cat \(pastedPath(image))"
        XCTAssertEqual(SentImages.sentAtReturn(screen: screen, unsent: [image], shownAtPaste: [:]), [image.id])
        // Pasted, then partly deleted: the line no longer names that file, so it isn't sent.
        let cut = "~/code/app % cat \(pastedPath(image).dropLast(9))"
        XCTAssertEqual(SentImages.sentAtReturn(screen: cut, unsent: [image], shownAtPaste: [image.id: 0]), [])
        XCTAssertEqual(SentImages.sentAtReturn(screen: "~/code/app % ", unsent: [image], shownAtPaste: [image.id: 0]), [])
        XCTAssertEqual(SentImages.sentAtReturn(screen: "", unsent: [image], shownAtPaste: [:]), [])
    }

    func testAPathWrappedOverTwoRowsIsStillFound() throws {
        let image = try paste(0.1, at: -5)
        let path = pastedPath(image)
        // The row ends in the middle of the file's name.
        let split = path.index(path.endIndex, offsetBy: -12)
        let screen = "~/code/app % open \(path[..<split])\n\(path[split...])"
        XCTAssertFalse(screen.contains(image.file.lastPathComponent))
        XCTAssertEqual(SentImages.sentAtReturn(screen: screen, unsent: [image], shownAtPaste: [:]), [image.id])
        let windows = "~/code/app % open \(path[..<split])\r\n\(path[split...])"
        XCTAssertEqual(SentImages.sentAtReturn(screen: windows, unsent: [image], shownAtPaste: [:]), [image.id])
        // A narrow window wraps it over five rows: still inside the rows that are read.
        let rows = stride(from: 0, to: path.count, by: 30).map { String(path.dropFirst($0).prefix(30)) }
        XCTAssertGreaterThanOrEqual(rows.count, 4)
        XCTAssertLessThan(rows.count, SentImages.bottomRows)
        XCTAssertEqual(SentImages.sentAtReturn(screen: "% cat \n" + rows.joined(separator: "\n"), unsent: [image], shownAtPaste: [:]),
                       [image.id])
    }

    func testOnlyTheImagesOnTheLineAreSent() throws {
        let a = try paste(0.1, at: -30), b = try paste(0.2, at: -20), c = try paste(0.3, at: -10)
        let screen = "~/code/app % diff \(pastedPath(a)) \(pastedPath(c))"
        XCTAssertEqual(SentImages.sentAtReturn(screen: screen, unsent: [a, b, c], shownAtPaste: [:]), [a.id, c.id])
        // Return with nothing pasted, or nothing of it left on screen, sends nothing.
        XCTAssertEqual(SentImages.sentAtReturn(screen: screen, unsent: [], shownAtPaste: [:]), [])
        XCTAssertEqual(SentImages.sentAtReturn(screen: "~/code/app % ls -la", unsent: [a, b, c], shownAtPaste: [:]), [])
    }

    func testAFileNamePrintedHigherUpSaysNothing() throws {
        // `ls` of the images folder, then twenty lines of other output, then an empty prompt.
        let image = try paste(0.1, at: -5)
        let listing = "~ % ls Images/t\n\(image.file.lastPathComponent)\n"
            + (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n~ % "
        XCTAssertEqual(SentImages.sentAtReturn(screen: listing, unsent: [image], shownAtPaste: [:]), [])
        XCTAssertEqual(SentImages.bottomRows, 14)
        XCTAssertFalse(SentImages.bottom(of: listing).contains(image.file.lastPathComponent))
        XCTAssertEqual(SentImages.bottom(of: "a\n\nb\r\nc"), "abc", "one line, without the breaks")
    }

    func testAnAgentStartedByHandShowsOneMorePlaceholderThanAtThePaste() throws {
        // `claude` typed in a Terminal Coral knows nothing of: it took the path in and shows "[Image #2]".
        let image = try paste(0.2, at: -5)
        let box = "● Done.\n\n> [Image #1] earlier message\n\n╭────────────╮\n│ > [Image #2] match this │\n╰────────────╯\n  ? for shortcuts"
        XCTAssertEqual(SentImages.placeholders(atBottomOf: box), 2)
        XCTAssertEqual(SentImages.sentAtReturn(screen: box, unsent: [image], shownAtPaste: [image.id: 1]), [image.id],
                       "one was there before the paste, two are now")
        // The placeholder deleted again before Return: as many as before the paste, so nothing is sent.
        let deleted = "● Done.\n\n> [Image #1] earlier message\n\n╭────────────╮\n│ > match this │\n╰────────────╯"
        XCTAssertEqual(SentImages.sentAtReturn(screen: deleted, unsent: [image], shownAtPaste: [image.id: 1]), [])
        // No count was noted at its paste (it never went into this terminal): a placeholder alone sends nothing.
        XCTAssertEqual(SentImages.sentAtReturn(screen: box, unsent: [image], shownAtPaste: [:]), [])
        for other in ["> [Image 1] match this", "> [image: shot.png] match this"] {
            XCTAssertEqual(SentImages.sentAtReturn(screen: other, unsent: [image], shownAtPaste: [image.id: 0]), [image.id], other)
        }
        // Two pasted before one Return, the second one's placeholder deleted again: only the first is sent.
        let first = try paste(0.3, at: -9), second = try paste(0.4, at: -8)
        XCTAssertEqual(SentImages.sentAtReturn(screen: "> [Image #1] look", unsent: [first, second],
                                               shownAtPaste: [first.id: 0, second.id: 1]), [first.id])
        // A placeholder that scrolled far up belongs to an earlier message, not to the box at the bottom.
        let far = "> [Image #1] earlier\n" + (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n> "
        XCTAssertEqual(SentImages.sentAtReturn(screen: far, unsent: [image], shownAtPaste: [image.id: 0]), [])
    }

    func testReturnLooksOnlyWhenAnImageWaitsAndTheTabIsOneItDecidesFor() throws {
        let ui = makeUI()
        var asked = 0
        func decides(_ answer: Bool) -> Bool { asked += 1; return answer }
        XCTAssertEqual(ui.imagesWaitingForReturn(in: "t", decides: decides(true)), [])
        XCTAssertEqual(asked, 0, "no pasted image: nothing is asked, and no screen is read")
        let pasted = try paste(0.1, at: -20)
        XCTAssertEqual(ui.imagesWaitingForReturn(in: "t", decides: decides(true)).map(\.id), [pasted.id])
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(ui.imagesWaitingForReturn(in: "t", decides: decides(false)), [],
                       "a Claude Code whose session is known tells by its own file: Return decides nothing there")
        // What waits in Chat's message box goes out with Chat's own send, and a conversation's copy was never pasted.
        _ = try XCTUnwrap(ui.chats.draftImages.add(TestImages.data(gray: 0.2), tab: "t", store: store, at: t0 - 10))
        _ = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.3), tab: "t", at: t0 - 5))
        XCTAssertEqual(ui.imagesWaitingForReturn(in: "t", decides: true).map(\.id), [pasted.id])
        // The whole rule as the terminal runs it: the count noted when the path went in, the screen at Return.
        store.handed([pasted], placeholders: 0)
        XCTAssertEqual(ui.imagesSentByReturn(in: "t", screen: "> [Image #1] hi", decides: true).map(\.id), [pasted.id])
        XCTAssertEqual(ui.imagesSentByReturn(in: "t", screen: "> hi", decides: true), [])
        XCTAssertEqual(ui.imagesSentByReturn(in: "t", screen: "% cat \(pastedPath(pasted))", decides: true).map(\.id), [pasted.id])
        XCTAssertEqual(ui.imagesSentByReturn(in: "t", screen: "> [Image #1] hi", decides: false), [])
        store.markSent([pasted])
        XCTAssertEqual(ui.imagesWaitingForReturn(in: "t", decides: true), [])
        // A pasted image starts unsent in every tab: nothing is listed before Return.
        XCTAssertFalse(try paste(0.4, tab: "plain").sent)
        XCTAssertFalse(ui.hasImages("plain"))
    }

    // MARK: What lists them

    func testTheInspectorListsOnlySentImagesAndQuickLookAddsTheOneAsked() throws {
        let ui = makeUI()
        let a = try paste(0.1), b = try paste(0.2, at: 1), c = try paste(0.3, at: 2), d = try paste(0.4, at: 3)
        store.markSent([a, c])
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 2)
        XCTAssertTrue(ui.canShowImages("t"))
        let all = store.images(for: "t")
        // From the terminal's card on a draft image: that one among the sent ones, in pasted order, once.
        XCTAssertEqual(ImagesPanel.quickLook(b, among: all).map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(ImagesPanel.quickLook(all[2], among: all).map(\.id), [a.id, c.id], "a sent one isn't there twice")
        XCTAssertEqual(ImagesPanel.quickLook(d, among: all).map(\.id), [a.id, c.id, d.id])
        // The sample images are sent, and a conversation's picture is by definition.
        SampleImages.fill(store, tab: "s")
        XCTAssertEqual(store.sentImages(for: "s").map(\.number), [1, 2, 3])
    }
}
