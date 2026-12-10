import XCTest
@testable import CoralTerminal

/// What Coral says about a pasted image (T5.7): the terminal card's head and VoiceOver's label, in a given
/// locale and time zone.
final class ImageWordsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let british = Locale(identifier: "en_GB")
    /// 9:38 in the morning, UTC: day 20717 since 1970, 34 680 seconds in.
    private let pasted = Date(timeIntervalSince1970: 1_789_948_800 + 34_680)

    private func image(number: Int?, _ width: Int = 1170, _ height: Int = 2532) -> PastedImage {
        PastedImage(id: "p-1-a", tab: "t", number: number, session: nil, file: URL(filePath: "/nowhere/p-1-a.png"),
                    pixelSize: CGSize(width: width, height: height), pastedAt: pasted)
    }

    /// The time as a 24-hour region writes it; whether the hour gets a leading zero is the system's own choice.
    private func time() throws -> String {
        let time = ImageWords.time(pasted, locale: british, timeZone: utc)
        XCTAssertTrue(["9:38", "09:38"].contains(time), time)
        return time
    }

    func testTheCardsHead() throws {
        let time = try time()
        XCTAssertEqual(ImageWords.header(image(number: 1), locale: british, timeZone: utc),
                       "Image #1 · 1170 × 2532 · pasted \(time)")
        XCTAssertEqual(ImageWords.header(image(number: nil, 640, 480), locale: british, timeZone: utc),
                       "Image · 640 × 480 · pasted \(time)", "no number yet")
        XCTAssertEqual(ImageWords.name(image(number: 12)), "Image #12")
        XCTAssertEqual(ImageWords.name(image(number: nil)), "Image")
    }

    func testTheTimeFollowsTheRegionAndTheTimeZone() throws {
        let american = ImageWords.header(image(number: 1), locale: Locale(identifier: "en_US"), timeZone: utc)
        XCTAssertTrue(american.hasPrefix("Image #1 · 1170 × 2532 · pasted 9:38"), american)
        XCTAssertTrue(american.hasSuffix("AM"), american)
        let jerusalem = try XCTUnwrap(TimeZone(identifier: "Asia/Jerusalem"))
        let local = ImageWords.time(pasted, locale: british, timeZone: jerusalem)
        XCTAssertTrue(["11:38", "12:38"].contains(local), local)
    }

    func testVoiceOverReadsNumberTimeThenSize() throws {
        let time = try time()
        XCTAssertEqual(ImageWords.spoken(image(number: 2), locale: british, timeZone: utc),
                       "Image 2, pasted \(time), 1170 by 2532")
        XCTAssertEqual(ImageWords.spoken(image(number: nil), locale: british, timeZone: utc),
                       "Image, pasted \(time), 1170 by 2532")
        XCTAssertFalse(ImageWords.spoken(image(number: 2), locale: british, timeZone: utc).contains("#"))
    }

    func testNoLongDashAnywhere() {
        for text in [ImageWords.header(image(number: 1)), ImageWords.spoken(image(number: 1))] {
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }
}
