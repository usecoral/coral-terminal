import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The real Chat views in windows off screen: a tab that opens on Chat has the keyboard in its message box, and a
/// reader at the end, or who just sent something, stays at the end.
@MainActor
final class ChatFocusTests: XCTestCase {
    private func pump(_ seconds: TimeInterval = 0.02) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func wait(_ seconds: TimeInterval = 4, until done: () -> Bool) {
        let limit = Date().addingTimeInterval(seconds)
        while !done(), Date() < limit { pump() }
    }

    // MARK: The keyboard

    @Observable @MainActor
    final class Shown { var tab: TabItem?; init(_ tab: TabItem?) { self.tab = tab } }

    /// The canvas's own way: the box of the open tab, changing with a fade, and a request for the tab passed on.
    private struct Canvas: View {
        let shown: Shown
        let ui: WorkspaceUI

        var body: some View {
            VStack {
                if let tab = shown.tab {
                    ComposerBar(tab: tab, ui: ui,
                                context: PromptContext(agent: .claudeCode, agentName: "Claude 1", projectKey: nil, projectName: nil,
                                                       folder: nil, branch: "main", lastMessage: { nil }, changedFiles: { [] }),
                                isOpen: { shown.tab?.id == tab.id }, send: {}, attach: {})
                        .id(tab.id)
                        .transition(.opacity)
                }
            }
            .frame(width: 700, height: 300)
            .onChange(of: ui.terminalFocusRequest) { ui.focusComposer() }
        }
    }

    private func opens(from first: TabItem?) throws {
        let suite = "ChatFocusTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let shown = Shown(first)
        let window = offscreen(CGSize(width: 700, height: 300), Canvas(shown: shown, ui: ui))
        pump(0.2)
        if first != nil {
            ui.focusTerminal()
            wait { (window.firstResponder as? ComposerTextView)?.tabID == first?.id }
            XCTAssertEqual((window.firstResponder as? ComposerTextView)?.tabID, first?.id)
        }
        // As ⌘T: the tab comes in, and the keyboard is asked for on the next turn.
        withAnimation(Motion.standard) { shown.tab = makeTab("new") }
        DispatchQueue.main.async { MainActor.assumeIsolated { ui.focusTerminal() } }
        pump(1)
        XCTAssertEqual((window.firstResponder as? ComposerTextView)?.tabID, "new")
        XCTAssertTrue((window.firstResponder as? NSView)?.window === window)
    }

    func testANewTabFromOverviewTypesRightAway() throws { try opens(from: nil) }

    func testANewTabFromAnotherChatTypesRightAway() throws { try opens(from: makeTab("old")) }

    /// The request and the tab in the same turn: the box is made after the request.
    func testABoxMadeAfterTheRequestStillTakesIt() throws {
        let suite = "ChatFocusTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let shown = Shown(nil)
        let window = offscreen(CGSize(width: 700, height: 300), Canvas(shown: shown, ui: ui))
        pump(0.2)
        ui.focusTerminal()
        pump(0.1)
        withAnimation(Motion.standard) { shown.tab = makeTab("new") }
        pump(1)
        XCTAssertEqual((window.firstResponder as? ComposerTextView)?.tabID, "new")
    }

}

@MainActor
final class ChatEndTests: XCTestCase {

    /// These tests read files on the main actor, so they give it up while they wait.
    private func rest(_ seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func waitFor(_ seconds: TimeInterval = 4, _ done: () -> Bool) async {
        let limit = Date().addingTimeInterval(seconds)
        while !done(), Date() < limit { await rest(0.02) }
    }

    @Observable @MainActor
    final class Room { var height: CGFloat = 700 }

    private struct Pane: View {
        let tab: TabItem
        let session: ChatSession
        let room: Room
        var body: some View {
            VStack(spacing: 0) {
                ChatFace(tab: tab, session: session).frame(height: room.height)
                Spacer(minLength: 0)
            }
            .frame(width: 900, height: 700)
        }
    }

    /// One time for every write, so a line keeps its bytes as the file grows, as an agent's does.
    private static let now = Date()

    private struct Mounted {
        let session: ChatSession
        let room: Room
        let scroll: NSScrollView
        let file: URL
        @MainActor var top: CGFloat { scroll.contentView.bounds.minY }
        @MainActor var end: CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height }
        @MainActor var away: CGFloat { end - top }
    }

    private static let words = "The query rewrite is in and the tests pass, so the next step is the ranking index, which still reads every match twice. "

    private func line(_ i: Int, user: Bool, long: Int = 5) -> SampleChats.Line {
        (user: user, minutesAgo: max(0, 60 - i), text: "\(i). " + String(repeating: Self.words, count: user ? 1 : long))
    }

    private func find(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
        for child in view.subviews { if let hit = find(child) { return hit } }
        return nil
    }

    private var lines: [SampleChats.Line] { (0..<24).map { line($0, user: $0 % 3 == 0) } }

    private func mount() async throws -> Mounted {
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-end-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = try SampleChats.write(lines, to: folder.appending(path: "chat.jsonl"), now: Self.now)
        let session = ChatSession(tabID: "w")
        // Still working: no line for a turn's end after the newest reply.
        session.setFile(file, working: true)
        let room = Room()
        let window = offscreen(CGSize(width: 900, height: 700), Pane(tab: makeTab("w", status: .working), session: session, room: room))
        await waitFor { session.state == .loaded }
        await rest(0.6)
        let view = Mounted(session: session, room: room, scroll: try XCTUnwrap(window.contentView.flatMap(find)), file: file)
        XCTAssertEqual(view.away, 0, accuracy: 2, "opens at the end")
        return view
    }

    private func write(_ more: [SampleChats.Line], _ view: Mounted) async throws {
        _ = try SampleChats.write(lines + more, to: view.file, now: Self.now)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(more.count) + 5)],
                                              ofItemAtPath: view.file.path)
        await view.session.refreshIfChanged()
    }

    /// The reader scrolls: the clip view moves, as a wheel moves it.
    private func scroll(_ view: Mounted, by dy: CGFloat) async {
        let clip = view.scroll.contentView
        clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + dy))
        view.scroll.reflectScrolledClipView(clip)
        await rest(0.2)
    }

    func testASendGoesToTheEndAndTheReplyIsFollowed() async throws {
        let view = try await mount()
        await scroll(view, by: -1500)
        XCTAssertGreaterThan(view.away, 1000)
        _ = view.session.sending("Yes, publish it")
        // The reply starts while the view is still on its way to the end.
        await rest(0.08)
        try await write([line(24, user: true), line(25, user: false)], view)
        await rest(0.08)
        try await write([line(24, user: true), line(25, user: false), line(26, user: false, long: 9)], view)
        await waitFor { view.session.items.last?.entry.text.hasPrefix("26.") == true }
        await rest(1.2)
        XCTAssertEqual(view.away, 0, accuracy: 2)
        XCTAssertEqual(view.session.appended, 0, "no pill")
    }

    func testAReaderAtTheEndStaysThereWhenTheRoomShrinks() async throws {
        let view = try await mount()
        // The message box grows, or an ask's card comes in under the conversation.
        withAnimation(Motion.standard) { view.room.height = 450 }
        await rest(0.8)
        XCTAssertEqual(view.away, 0, accuracy: 2)
        try await write([line(24, user: false), line(25, user: false)], view)
        await waitFor { view.session.items.last?.entry.text.hasPrefix("25.") == true }
        await rest(1)
        XCTAssertEqual(view.away, 0, accuracy: 2, "and still follows")
        XCTAssertEqual(view.session.appended, 0)
    }

    func testAReaderWhoScrolledUpIsLeftThere() async throws {
        let view = try await mount()
        await scroll(view, by: -900)
        let top = view.top
        withAnimation(Motion.standard) { view.room.height = 600 }
        await rest(0.6)
        try await write([line(24, user: false), line(25, user: false)], view)
        await waitFor { view.session.items.last?.entry.text.hasPrefix("25.") == true }
        await rest(1)
        XCTAssertEqual(view.top, top, accuracy: 2)
        XCTAssertEqual(view.session.appended, 2, "the pill says so")
        // Back at the end by hand: followed again.
        await scroll(view, by: view.away)
        XCTAssertEqual(view.session.appended, 0)
        try await write([line(24, user: false), line(25, user: false), line(26, user: false)], view)
        await waitFor { view.session.items.last?.entry.text.hasPrefix("26.") == true }
        await rest(1)
        XCTAssertEqual(view.away, 0, accuracy: 2)
    }
}

@MainActor
private extension XCTestCase {
    /// Off screen and never key for the Mac, but its views act as in the window someone types in.
    final class TypedWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    func offscreen(_ size: CGSize, _ view: some View) -> NSWindow {
        let window = TypedWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    func makeTab(_ id: String, status: AgentStatus = .done) -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: id, kind: .claudeCode, agentName: "Claude 1", model: "Opus",
                branch: "main", status: status, detail: "", last: "", next: nil, lastSeen: "now")
    }
}
