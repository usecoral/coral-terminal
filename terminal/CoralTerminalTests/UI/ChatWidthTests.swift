import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The conversation's width: dragged by either edge, or set in Settings.
@MainActor
final class ChatWidthTests: XCTestCase {
    func testTheColumnKeepsItsMarginsInANarrowPane() {
        XCTAssertEqual(ChatTranscript.columnWidth(paneWidth: 1400, wanted: 640), 640)
        XCTAssertEqual(ChatTranscript.columnWidth(paneWidth: 1400, wanted: 1000), 1000)
        XCTAssertEqual(ChatTranscript.columnWidth(paneWidth: 700, wanted: 1000), 652)
        XCTAssertEqual(ChatTranscript.columnWidth(paneWidth: 100, wanted: 1000), 200)
    }

    func testAnEdgeMovesBothSides() {
        XCTAssertEqual(ChatWidth.dragged(from: 640, outward: 100, paneWidth: 1400), 840)
        XCTAssertEqual(ChatWidth.dragged(from: 840, outward: -50, paneWidth: 1400), 740)
    }

    func testADragStopsAtTheLimits() {
        XCTAssertEqual(ChatWidth.dragged(from: 640, outward: 2000, paneWidth: 1400), 1352, "the pane's margins")
        XCTAssertEqual(ChatWidth.dragged(from: 640, outward: 2000, paneWidth: 4000), 1600)
        XCTAssertEqual(ChatWidth.dragged(from: 640, outward: -2000, paneWidth: 1400), 480)
    }

    func testADragLandsOnTheDefault() {
        XCTAssertEqual(ChatWidth.dragged(from: 700, outward: -27, paneWidth: 1400), 640)
        XCTAssertEqual(ChatWidth.dragged(from: 700, outward: -20, paneWidth: 1400), 660)
        XCTAssertEqual(ChatWidth.dragged(from: 600, outward: 400, paneWidth: 684), 636, "never past the pane")
    }

    func testAPaneWithNoRoomHasNoEdges() {
        XCTAssertFalse(ChatWidth.adjusts(paneWidth: 528))
        XCTAssertTrue(ChatWidth.adjusts(paneWidth: 529))
    }

    func testTheHoldIsTheEntryAtTheTop() {
        let frames = ["a": CGRect(x: 0, y: 0, width: 640, height: 100), "b": CGRect(x: 0, y: 116, width: 640, height: 400)]
        XCTAssertEqual(ChatHold.at(216, in: frames), ChatHold(entry: "b", fraction: 0.25))
        XCTAssertEqual(ChatHold.at(108, in: frames), ChatHold(entry: "b", fraction: 0), "between two: the next one")
        XCTAssertNil(ChatHold.at(600, in: frames))
    }

    func testStoredWidthLoadsClamped() throws {
        let db = try TerminalDatabase.inMemory()
        try db.setSetting(9000.0, for: TerminalSettings.Key.chatWidth)
        XCTAssertEqual(TerminalSettings(database: db).chatWidth, 1600)
        XCTAssertEqual(TerminalSettings.clampedChatWidth(.nan), 640)
        XCTAssertEqual(TerminalSettings.clampedChatWidth(10), 480)
    }

    // MARK: The real view, in a window off screen

    private struct Mounted {
        let window: NSWindow
        let scroll: NSScrollView
        let entries: ChatEntryFrames
        let folder: URL
        @MainActor var top: CGFloat { scroll.contentView.bounds.minY }
        @MainActor var end: CGFloat { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height }
    }

    private static let pane = CGSize(width: 1400, height: 700)

    private func pump(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func find(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.hasVerticalScroller || scroll.documentView != nil { return scroll }
        for child in view.subviews { if let hit = find(child) { return hit } }
        return nil
    }

    private func mount() throws -> Mounted {
        let words = "The query rewrite is in and the tests pass, so the next step is the ranking index, which still reads every match twice. "
        let lines: [SampleChats.Line] = (0..<24).map { i in
            (user: i % 3 == 0, minutesAgo: 60 - i, text: "\(i). " + String(repeating: words, count: i % 3 == 0 ? 1 : 5))
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-width-\(UUID().uuidString)")
        let file = try SampleChats.write(lines, to: folder.appending(path: "chat.jsonl"))
        let tab = TabItem(id: "w", projectID: "p", groupID: nil, title: "Width", kind: .claudeCode, agentName: "Claude 1",
                          model: "Opus", branch: "main", status: .done, detail: "", last: "", next: nil, lastSeen: "now")
        let session = ChatSession(tabID: "w")
        session.setFile(file, working: false)
        let entries = ChatEntryFrames()
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: Self.pane),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatFace(tab: tab, session: session, entries: entries))
        window.orderBack(nil)
        for _ in 0..<50 where session.state != .loaded || entries.frames.count < 24 { pump() }
        pump(0.3)
        let scroll = try XCTUnwrap(window.contentView.flatMap(find))
        return Mounted(window: window, scroll: scroll, entries: entries, folder: folder)
    }

    /// Drags the right edge `by` points in steps, inside this window only.
    private func dragEdge(_ window: NSWindow, by: CGFloat, clicks: Int = 1, each: () -> Void = {}) throws {
        let x = Self.pane.width / 2 + ChatWidth.shared.column / 2 + ChatWidth.overhang - ChatWidthEdges.hit / 2
        func send(_ type: NSEvent.EventType, _ dx: CGFloat) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x + dx, y: Self.pane.height / 2), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)))
            pump(0.05)
        }
        let under = window.contentView?.superview?.hitTest(CGPoint(x: x, y: Self.pane.height / 2))
        XCTAssertTrue(String(describing: under).contains("Grip"), "the edge is under the pointer: \(String(describing: under))")
        try send(.leftMouseDown, 0)
        for step in 1...8 {
            try send(.leftMouseDragged, by * CGFloat(step) / 8)
            each()
        }
        try send(.leftMouseUp, by)
        pump(0.2)
    }

    func testDraggingAnEdgeWrapsTheTextAndKeepsThePlace() throws {
        let before = TerminalSettings.shared.chatWidth
        TerminalSettings.shared.chatWidth = 640
        defer { TerminalSettings.shared.chatWidth = before }
        let view = try mount()
        defer {
            view.window.close()
            try? FileManager.default.removeItem(at: view.folder)
        }
        XCTAssertEqual(view.top, view.end, accuracy: 2, "opens at the end")

        // At the end: a drag stays there.
        try dragEdge(view.window, by: 120)
        XCTAssertEqual(TerminalSettings.shared.chatWidth, 880, accuracy: 4)
        XCTAssertNil(ChatWidth.shared.live)
        XCTAssertEqual(view.top, view.end, accuracy: 2, "still at the end")

        // Halfway up, inside an entry: the same words stay at the top, wider and narrower.
        // In a reply of several lines: a one-line prompt wouldn't wrap differently.
        let reply = try XCTUnwrap(view.entries.frames.values.filter { $0.height > 100 && $0.minY > view.end * 0.4 }
            .min { $0.minY < $1.minY })
        view.scroll.contentView.scroll(to: CGPoint(x: 0, y: reply.minY + reply.height * 0.3))
        view.scroll.reflectScrolledClipView(view.scroll.contentView)
        pump(0.3)
        let place = try XCTUnwrap(ChatHold.at(view.top, in: view.entries.frames))
        let tall = try XCTUnwrap(view.entries.frames[place.entry]).height
        for by in [CGFloat(-120), 200] {
            try dragEdge(view.window, by: by) {
                // The place comes back a moment after the text wraps: a slow Mac gets up to 2 s for it.
                var now = ChatHold.at(view.top, in: view.entries.frames)
                for _ in 0..<40 where now?.entry != place.entry || abs((now?.fraction ?? -1) - place.fraction) > 0.05 {
                    pump(0.05)
                    now = ChatHold.at(view.top, in: view.entries.frames)
                }
                XCTAssertEqual(now?.entry, place.entry, "while dragging \(by)")
                XCTAssertEqual(now?.fraction ?? -1, place.fraction, accuracy: 0.05, "while dragging \(by)")
            }
        }
        XCTAssertLessThan(try XCTUnwrap(view.entries.frames[place.entry]).height, tall, "wider, so fewer lines")

        try dragEdge(view.window, by: 0, clicks: 2)
        pump(0.5)
        XCTAssertEqual(TerminalSettings.shared.chatWidth, TerminalSettings.defaultChatWidth, "a double-click: the default")
    }
}
