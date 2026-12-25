import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The real Chat views in windows off screen: a tab that opens on Chat has the keyboard in its message box.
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
