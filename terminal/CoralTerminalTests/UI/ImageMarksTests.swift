import os
import XCTest
@testable import CoralTerminal

/// What keeps the image underlines cheap (T5.7): the feed tells of output once per ask, and a number on screen
/// that names no image is looked up in the agent's files only a few times.
final class ImageMarksTests: XCTestCase {
    func testTheBellRingsOncePerAsk() {
        let bell = OutputBell()
        let rings = OSAllocatedUnfairLock(initialState: 0)
        bell.ring()
        XCTAssertEqual(rings.withLock { $0 }, 0, "nobody asked")
        bell.arm { rings.withLock { $0 += 1 } }
        bell.ring()
        bell.ring()
        bell.ring()
        XCTAssertEqual(rings.withLock { $0 }, 1, "a flood of output is one call")
        bell.arm { rings.withLock { $0 += 1 } }
        bell.ring()
        XCTAssertEqual(rings.withLock { $0 }, 2, "asked again, told again")
        bell.arm { rings.withLock { $0 += 10 } }
        bell.arm(nil)
        bell.ring()
        XCTAssertEqual(rings.withLock { $0 }, 2, "an ask taken back never runs")
    }

    func testTheBellRingsOnTheThreadThatFeeds() {
        let bell = OutputBell()
        let rung = expectation(description: "rung")
        bell.arm {
            XCTAssertFalse(Thread.isMainThread)
            rung.fulfill()
        }
        Thread.detachNewThread { bell.ring() }
        wait(for: [rung], timeout: 5)
    }

    func testAMissingNumberIsAskedForAFewTimesASecondApart() {
        var asks = ImageAsks()
        asks.shows([5])
        XCTAssertEqual(asks.due([5], now: 100), [5], "at once the first time")
        XCTAssertEqual(asks.due([5], now: 100.5), [], "the store answers once a second")
        XCTAssertEqual(asks.due([5], now: 101.2), [5])
        XCTAssertEqual(asks.due([5], now: 102.4), [5])
        XCTAssertEqual(asks.due([5], now: 110), [], "three times, then it stays plain text")
        XCTAssertEqual(asks.due([5], now: 500), [])
        XCTAssertEqual(asks.due([], now: 600), [], "nothing missing, nothing asked")
    }

    func testANumberShowingOnceMoreIsAskedForAgain() {
        var asks = ImageAsks()
        asks.shows([5])
        for now in [1.0, 3, 5] { XCTAssertEqual(asks.due([5], now: now), [5]) }
        XCTAssertEqual(asks.due([5], now: 7), [])
        // The same screen read again changes nothing.
        asks.shows([5])
        XCTAssertEqual(asks.due([5], now: 9), [])
        // A second "[Image #5]" on screen may be a new paste under that number.
        asks.shows([5, 5])
        XCTAssertEqual(asks.due([5], now: 11), [5])
        // Scrolled away and back: asked again, a few times at most.
        asks.shows([])
        asks.shows([5])
        XCTAssertEqual(asks.due([5], now: 20), [5])
    }

    func testEachNumberHasItsOwnCount() {
        var asks = ImageAsks()
        asks.shows([1, 2])
        XCTAssertEqual(asks.due([1], now: 1), [1])
        XCTAssertEqual(asks.due([1, 2], now: 3), [1, 2])
        XCTAssertEqual(asks.due([1, 2], now: 5), [1, 2])
        XCTAssertEqual(asks.due([1, 2], now: 7), [2], "1 was asked three times, 2 only twice")
        XCTAssertEqual(asks.due([1, 2], now: 9), [])
    }

    func testAnUnsentPasteNamesTheNewestNumberInTheBox() {
        func image(_ id: String) -> PastedImage {
            PastedImage(id: id, tab: "t", file: URL(fileURLWithPath: "/x/\(id).png"), pixelSize: CGSize(width: 1, height: 1),
                        pastedAt: .now)
        }
        func at(_ number: Int, row: Int) -> ImageMarkWatch.Placeholder {
            .init(number: number, rect: CGRect(x: 0, y: CGFloat(row) * 10, width: 50, height: 10))
        }
        let (a, b) = (image("a"), image("b"))
        let handed: [String: PastedImageStore.Handed] = [
            "a": .init(at: Date(timeIntervalSince1970: 1), present: [1]),
            "b": .init(at: Date(timeIntervalSince1970: 2), present: [1]),
        ]
        let waiting = ImageMarkWatch.waiting(in: [at(1, row: 2), at(2, row: 38), at(3, row: 39)], rows: 40,
                                             unsent: [b, a], handed: { handed[$0] })
        XCTAssertEqual(waiting, [2: a, 3: b], "newest number, newest paste; #1 is high up and was the agent's already")
        XCTAssertEqual(ImageMarkWatch.waiting(in: [at(1, row: 39)], rows: 40, unsent: [a], handed: { handed[$0] }), [:],
                       "a number the agent had before the paste is never it")
        XCTAssertEqual(ImageMarkWatch.waiting(in: [at(5, row: 39)], rows: 40, unsent: [a], handed: { _ in nil }), [:],
                       "an image never pasted here this run names nothing")
    }
}
