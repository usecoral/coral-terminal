import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// Links in a reply have the hand under the pointer, and only links do.
@MainActor
final class LinkedTextTests: XCTestCase {
    private func area(in view: NSView) -> LinkCursor.Area? {
        (view as? LinkCursor.Area) ?? view.subviews.lazy.compactMap(area).first
    }

    private func host(_ markdown: String, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReplyText(markdown).textSelection(.enabled).frame(width: width, height: 200, alignment: .top))
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    private func move(_ view: LinkCursor.Area, to point: CGPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [],
                                                     timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                                     eventNumber: 0, clickCount: 0, pressure: 0))
        view.mouseMoved(with: event)
    }

    func testOnlyTheLinkHasTheHand() throws {
        let window = host("Some words before [the link](https://example.com) and after", width: 600)
        let view = try XCTUnwrap(window.contentView.flatMap(area))
        let link = try XCTUnwrap(view.rects.first)
        XCTAssertEqual(view.rects.count, 1)
        XCTAssertGreaterThan(link.minX, 80, "after the words before it")
        XCTAssertLessThan(link.width, 100, "no wider than its words")
        XCTAssertTrue(view.bounds.insetBy(dx: -1, dy: -1).contains(link))
        try move(view, to: CGPoint(x: link.midX, y: link.midY))
        XCTAssertTrue(view.over)
        try move(view, to: CGPoint(x: 5, y: link.midY))
        XCTAssertFalse(view.over)
        XCTAssertNil(view.hitTest(CGPoint(x: link.midX, y: link.midY)), "a press is the text's own")
    }

    func testALinkThatWrapsHasTheHandOnEachLine() throws {
        let window = host("Read [a rather long link that has to wrap over several lines here](https://example.com)", width: 200)
        let view = try XCTUnwrap(window.contentView.flatMap(area))
        XCTAssertGreaterThan(Set(view.rects.map(\.minY)).count, 1)
    }

    func testTextWithNoLinkHasNothingOverIt() {
        XCTAssertNil(host("Only **words** and `code`", width: 600).contentView.flatMap(area))
    }
}
