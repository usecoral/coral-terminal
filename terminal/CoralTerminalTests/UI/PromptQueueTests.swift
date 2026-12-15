import XCTest
@testable import CoralTerminal

/// docs/42 item 3: the messages Chat holds while the agent works.
@MainActor
final class PromptQueueTests: XCTestCase {
    func testOneATurnInOrder() {
        let q = PromptQueue()
        q.add("first", agent: "x", tab: "a")
        q.add("second", agent: "x", tab: "a")
        q.add("other tab", agent: "x", tab: "b")
        XCTAssertEqual(q.popFirst("a")?.text, "first")
        XCTAssertEqual(q.items(for: "a").map(\.text), ["second"])
        XCTAssertEqual(q.popFirst("a")?.text, "second")
        XCTAssertNil(q.popFirst("a"))
        XCTAssertNil(q.items["a"])
        XCTAssertEqual(q.items(for: "b").map(\.text), ["other tab"])
    }

    func testMoveEditTakeAndClear() throws {
        let q = PromptQueue()
        for text in ["one", "two", "three"] { q.add(text, agent: "x", tab: "a") }
        let three = try XCTUnwrap(q.items(for: "a").last)
        q.move(three.id, by: -1, tab: "a")
        XCTAssertEqual(q.items(for: "a").map(\.text), ["one", "three", "two"])
        q.move(three.id, by: -5, tab: "a")  // past the end: nothing
        XCTAssertEqual(q.items(for: "a").map(\.text), ["one", "three", "two"])
        q.edit(three.id, text: "three, better", tab: "a")
        XCTAssertEqual(q.items(for: "a")[1].text, "three, better")
        q.edit(three.id, text: "  \n", tab: "a")  // only spaces: taken out
        XCTAssertEqual(q.items(for: "a").map(\.text), ["one", "two"])
        let one = try XCTUnwrap(q.items(for: "a").first)
        XCTAssertEqual(q.take(one.id, tab: "a")?.text, "one")
        XCTAssertNil(q.take(one.id, tab: "a"))
        q.clear("a")
        XCTAssertEqual(q.items(for: "a"), [])
    }

    func testAnEditPausesTheQueueAndPutBackKeepsTheOrder() throws {
        let q = PromptQueue()
        q.add("one", agent: "x", tab: "a")
        q.add("two", agent: "x", tab: "a")
        let one = try XCTUnwrap(q.items(for: "a").first)
        q.editing["a"] = one.id
        XCTAssertNil(q.popFirst("a"))
        q.editing["a"] = nil
        let popped = try XCTUnwrap(q.popFirst("a"))
        q.putBack(popped, tab: "a")
        XCTAssertEqual(q.items(for: "a").map(\.text), ["one", "two"])
        XCTAssertEqual(q.takeAll("a").map(\.text), ["one", "two"])
        XCTAssertEqual(q.items(for: "a"), [])
    }
}
