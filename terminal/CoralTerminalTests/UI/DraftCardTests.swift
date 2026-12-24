import AppKit
import CoralKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The copy card on screen (Figma CC1 to CC6), in a window that never shows: typing in its text, what Reset and undo
/// do, and leaving it. With `CORAL_RENDER_DIR` set, also draws the cards in both themes.
@MainActor
final class DraftCardTests: XCTestCase {
    private let email = ReplyDraft(kind: .email, to: "dwight@example.com", subject: "Re: Search feels slow",
                                   body: "Hi Dwight,\n\nSearch now answers in under 200 ms. The fix is live, so there's nothing to update on your side.\n\nBest,\nPam")
    private let hebrew = ReplyDraft(kind: .email, to: "dwight@example.com", subject: "החיפוש מהיר שוב",
                                    body: "היי דווייט,\n\nהחיפוש עונה עכשיו בפחות מ-200 אלפיות שנייה.\n\nתודה,\nפאם")
    private let message = ReplyDraft(kind: .message, body: "Search is fast again: p95 went from 412 ms to 186 ms.")

    private func host(_ view: some View, width: CGFloat = 640, dark: Bool = true) -> (NSWindow, NSHostingView<AnyView>) {
        let root = NSHostingView(rootView: AnyView(view.frame(width: width).padding(24).background(Theme.canvas)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width + 48, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = root
        settle(root)
        return (window, root)
    }

    private func settle(_ root: NSView) {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            root.layoutSubtreeIfNeeded()
        }
    }

    private func field(in view: NSView) -> DraftTextView? {
        if let found = view as? DraftTextView { return found }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    func testTypingInTheCardKeepsThePersonsVersionAndGrows() throws {
        let edits = DraftEdits(fileURL: nil)
        let (window, root) = host(DraftCard(original: email, edits: edits)
            .environment(\.chatDrafts, ChatDrafts(session: "a") { _ in }))
        defer { window.close() }
        let text = try XCTUnwrap(field(in: root))
        XCTAssertEqual(text.string, email.body)
        let before = text.frame.height
        XCTAssertTrue(window.makeFirstResponder(text))
        text.insertText("P.S. One more line.\nAnd another.\n", replacementRange: NSRange(location: 0, length: 0))
        settle(root)
        XCTAssertTrue(edits.current(email, session: "a", place: "#0").body.hasPrefix("P.S. One more line."))
        XCTAssertGreaterThan(text.frame.height, before + 20, "it grows, it never scrolls")
        XCTAssertEqual(edits.forNextMessage(in: "a").count, 1)

        text.undoManager?.undo()
        settle(root)
        XCTAssertEqual(edits.current(email, session: "a", place: "#0"), email, "⌘Z takes typing back")
        XCTAssertTrue(edits.edits.isEmpty)

        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(window.firstResponder === text, "Esc leaves")
    }

    func testUndoAfterResetBringsThePersonsVersionBack() throws {
        var body = "Mine"
        let handle = DraftTextHandle()
        let (window, root) = host(DraftTextField(text: body, label: "Email text", size: 15, lineSpacing: 6, handle: handle,
                                                 changed: { body = $0 }, focused: { _ in }))
        defer { window.close() }
        let text = try XCTUnwrap(field(in: root))
        window.makeFirstResponder(text)
        text.insertText("!", replacementRange: NSRange(location: 4, length: 0))
        XCTAssertEqual(body, "Mine!")
        var back = 0
        handle.replace("Theirs") {
            back += 1
            handle.replace("Mine!") {}
        }
        XCTAssertEqual(text.string, "Theirs")
        XCTAssertTrue(window.firstResponder === text, "the keyboard is in the text, so ⌘Z reaches it")
        text.undoManager?.undo()
        settle(root)
        XCTAssertEqual(back, 1)
        XCTAssertEqual(text.string, "Mine!")
        XCTAssertEqual(text.undoManager?.canUndo, true)
    }

    func testAHebrewEmailKeepsToTheRightAndTurnsWithItsText() throws {
        let edits = DraftEdits(fileURL: nil)
        let (window, root) = host(DraftCard(original: hebrew, edits: edits)
            .environment(\.chatDrafts, ChatDrafts(session: "a") { _ in }))
        defer { window.close() }
        let text = try XCTUnwrap(field(in: root))
        func side() -> NSTextAlignment? {
            (text.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
        }
        XCTAssertEqual(side(), .right)
        window.makeFirstResponder(text)
        text.insertText("Hi Dwight", replacementRange: NSRange(location: 0, length: (text.string as NSString).length))
        settle(root)
        XCTAssertEqual(side(), .left)
    }

    func testWithoutAChatTheCardOnlyReads() {
        let (window, root) = host(DraftCard(original: email, edits: DraftEdits(fileURL: nil)))
        defer { window.close() }
        XCTAssertNil(field(in: root))
    }

    func testDrawsTheCards() throws {
        guard let folder = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"] else { throw XCTSkip("set CORAL_RENDER_DIR") }
        let edits = DraftEdits(fileURL: nil)
        var mine = email
        mine.body = mine.body.replacingOccurrences(of: "Search now", with: "Good news: search now")
        edits.set(mine, for: email, session: "b", place: "#0")
        for dark in [true, false] {
            let cards = VStack(spacing: 20) {
                DraftCard(original: email, edits: edits).environment(\.chatDrafts, ChatDrafts(session: "a") { _ in })
                DraftCard(original: email, edits: edits).environment(\.chatDrafts, ChatDrafts(session: "b") { _ in })
                DraftCard(original: hebrew, edits: edits).environment(\.chatDrafts, ChatDrafts(session: "a") { _ in })
                DraftCard(original: message, edits: edits)
                // CC7: sent with an edit, folded and open; queued.
                PromptBubble(entry: ConversationEntry(id: "p", kind: .prompt, at: Date(), text: mine.forAgent + "\n\nSend this one?"))
                SentEditChips(edits: [SentEdit(kind: .email, text: mine.text), SentEdit(kind: .message, text: message.text)], open: 0)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                QueuedBubble(text: message.forAgent + "\n\nAnd post this")
                QueuedBubble(text: message.forAgent + "\n\nתשלח גם את זה, בבקשה.\nתודה!")
            }
            let (window, root) = host(cards, dark: dark)
            defer { window.close() }
            let size = root.fittingSize
            window.setContentSize(size)
            settle(root)
            let picture = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: picture)
            try XCTUnwrap(picture.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appending(path: "cards-\(dark ? "dark" : "light").png"))
        }
    }
}
