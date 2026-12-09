import XCTest
@testable import CoralTerminal

/// "[Image #N]" in a row of terminal text (T5.7): only the agents' exact form is found, by the cells it covers,
/// and those cells become the rect its underline is drawn under.
@MainActor
final class ImagePlaceholdersTests: XCTestCase {
    private func found(_ row: String) -> [ImagePlaceholders.Found] { ImagePlaceholders.find(in: row) }
    private func numbers(_ row: String) -> [Int] { found(row).map(\.number) }

    func testFindsEveryPlaceholderInARowByItsCells() {
        let row = "❯ Badge wraps on phones. Match this [Image #1] and [Image #2]"
        XCTAssertEqual(found(row), [.init(number: 1, columns: 36..<46), .init(number: 2, columns: 51..<61)])
        XCTAssertEqual(found("[Image #3] and in dark mode"), [.init(number: 3, columns: 0..<10)], "at the row's start")
        XCTAssertEqual(found("see [Image #12]"), [.init(number: 12, columns: 4..<15)], "at its end, two digits")
        XCTAssertEqual(found("[Image #3] [Image #4]").map(\.columns), [0..<10, 11..<21], "one paste of two paths")
        XCTAssertEqual(found("[Image #7][Image #8]").map(\.columns), [0..<10, 10..<20], "with nothing between")
        XCTAssertEqual(found("   plain text, no image here"), [])
        XCTAssertEqual(found(""), [])
    }

    func testOtherBracketsAroundItDontHideIt() {
        XCTAssertEqual(found("[[Image #1]]"), [.init(number: 1, columns: 1..<11)])
        XCTAssertEqual(found("([Image #1])"), [.init(number: 1, columns: 1..<11)])
        XCTAssertEqual(found("[Pasted text #2] [Image #3]"), [.init(number: 3, columns: 17..<27)])
        XCTAssertEqual(found("│ > [Image #5] │"), [.init(number: 5, columns: 4..<14)])
        XCTAssertEqual(found("[Image #[Image #9]"), [.init(number: 9, columns: 8..<18)], "a false start, then a real one")
    }

    func testOnlyTheExactFormCounts() {
        for row in ["[Image #]", "[Image #1", "Image #1]", "[image #1]", "[Image  #1]", "[Image#1]", "[Image # 1]",
                    "[Image #1 ]", "[Image #-1]", "[Image #1a]", "[Image 1]", "[image: shot.png]", "[Pasted text #1]"] {
            XCTAssertEqual(found(row), [], row)
        }
    }

    func testZeroHugeAndForeignDigits() {
        XCTAssertEqual(numbers("[Image #0]"), [0], "found; it names an image only if the agent has one numbered 0")
        XCTAssertEqual(numbers("[Image #07]"), [], "not how an agent writes 7")
        XCTAssertEqual(numbers("[Image #00]"), [])
        XCTAssertEqual(numbers("[Image #999999999]"), [999_999_999], "nine digits at most")
        XCTAssertEqual(numbers("[Image #1234567890]"), [], "ten are no paste count")
        XCTAssertEqual(numbers("[Image #99999999999999999999999999]"), [], "and never an overflow")
        XCTAssertEqual(numbers("[Image #１]"), [], "full-width digit")
        XCTAssertEqual(numbers("[Image #١]"), [], "Arabic-Indic digit")
        XCTAssertEqual(numbers("[Image #१२]"), [], "Devanagari digits")
        XCTAssertEqual(numbers("[Image #1\u{301}]"), [], "a digit with a combining mark")
        XCTAssertEqual(numbers("[Image #²]"), [], "a superscript")
    }

    func testWideCharactersMoveTheColumnsAndUnknownWidthsStopTheRow() {
        XCTAssertEqual(found("日本 [Image #1]"), [.init(number: 1, columns: 5..<15)], "two cells each")
        XCTAssertEqual(found("🙂 [Image #1]"), [.init(number: 1, columns: 3..<13)], "an emoji is two")
        XCTAssertEqual(found("● ✻ ─│ [Image #1]"), [.init(number: 1, columns: 7..<17)], "the agents' own marks are one")
        XCTAssertEqual(found("שלום [Image #1]"), [.init(number: 1, columns: 5..<15)], "Hebrew letters are one")
        XCTAssertEqual(found("[Image #1] 👨‍👩‍👧 [Image #2]"), [.init(number: 1, columns: 0..<10)],
                       "past a joined emoji the cells can't be told: nothing rather than the wrong place")
        XCTAssertEqual(found("e\u{301} [Image #1]"), [], "the same for a letter with its accent apart")
        XCTAssertEqual(found("a\tb [Image #1]"), [], "and for a control character")
    }

    func testCellWidths() {
        XCTAssertEqual(ImagePlaceholders.cells("a"), 1)
        XCTAssertEqual(ImagePlaceholders.cells(" "), 1)
        XCTAssertEqual(ImagePlaceholders.cells("❯"), 1)
        XCTAssertEqual(ImagePlaceholders.cells("é"), 1)
        XCTAssertEqual(ImagePlaceholders.cells("中"), 2)
        XCTAssertEqual(ImagePlaceholders.cells("Ａ"), 2, "full-width A")
        XCTAssertEqual(ImagePlaceholders.cells("한"), 2)
        XCTAssertEqual(ImagePlaceholders.cells("⌚"), 2, "drawn as an emoji")
        XCTAssertNil(ImagePlaceholders.cells("\u{1B}"))
        XCTAssertNil(ImagePlaceholders.cells("🇮🇱"), "two code points")
        XCTAssertNil(ImagePlaceholders.cells("\u{200B}"), "zero width")
    }

    func testColumnsBecomeTheRectUnderTheText() {
        let cell = CGSize(width: 8, height: 17)
        let inset = SurfaceView.gridInset
        let rect = SurfaceView.rect(row: 3, columns: 36..<46, cell: cell)
        XCTAssertEqual(rect, CGRect(x: inset.width + 36 * 8, y: inset.height + 3 * 17, width: 80, height: 17))
        XCTAssertEqual(SurfaceView.rect(row: 0, columns: 0..<10, cell: cell).origin, CGPoint(x: inset.width, y: inset.height),
                       "the grid starts inside the view's padding")
        // Two placeholders on one row never share a cell, so neither do their underlines.
        let pair = ImagePlaceholders.find(in: "[Image #7][Image #8]").map { SurfaceView.rect(row: 1, columns: $0.columns, cell: cell) }
        XCTAssertEqual(pair[0].maxX, pair[1].minX)
        XCTAssertEqual(pair.map(\.width), [80, 80])
    }

    func testAnImageIsALinkWithItsOwnActions() throws {
        let image = PastedImage(id: "p-1-a", tab: "t", number: 4, session: nil, file: URL(filePath: "/nowhere/p-1-a.png"),
                                pixelSize: CGSize(width: 10, height: 20), pastedAt: Date(timeIntervalSince1970: 0))
        let actions = TerminalLinkActions.actions(for: .image(image))
        XCTAssertEqual(actions.map(\.title), ["Quick Look", "Reveal in Finder", "Copy image"])
        XCTAssertEqual(actions.map(\.primary), [true, false, false], "⌘ click is Quick Look")
        XCTAssertEqual(TerminalLink.image(image).title, "Image #4")

        // The dotted marks and the hovered one live side by side; the card's keep-open box works for an image too.
        let hover = LinkHover()
        let spot = LinkHover.Spot(link: .image(image), rect: CGRect(x: 100, y: 40, width: 80, height: 17))
        hover.setMarks([spot])
        XCTAssertEqual(hover.marks, [spot])
        XCTAssertNil(hover.hovered)
        hover.set(spot)
        hover.revealCard(for: spot)
        XCTAssertTrue(hover.showsCard)
        hover.cardRect = CGRect(x: 100, y: 61, width: 250, height: 330)
        XCTAssertTrue(hover.keeps(CGPoint(x: 200, y: 200)), "on the card")
        XCTAssertTrue(hover.keeps(CGPoint(x: 120, y: 59)), "on the way to it")
        XCTAssertFalse(hover.keeps(CGPoint(x: 500, y: 200)))
        hover.set(nil)
        XCTAssertFalse(hover.showsCard)
        XCTAssertEqual(hover.marks, [spot], "leaving the placeholder keeps its dots")
    }

    func testCopyImageGivesAPNGAndNothingForAFileThatIsGone() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ImagePlaceholdersTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = PastedImageStore(folder: root.appending(path: "Images"))
        let png = TestImages.data(gray: 0.3)
        let pasted = try store.save(png, tab: "t")
        XCTAssertEqual(ImageCopy.png(of: pasted), png, "a PNG goes as it is")
        // The agent's own copy can be a JPEG: it is written as a PNG for the clipboard.
        let jpeg = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.7, type: .jpeg), number: 2, tab: "t"))
        XCTAssertEqual(jpeg.file.pathExtension, "jpeg")
        XCTAssertTrue(TestImages.isPNG(try XCTUnwrap(ImageCopy.png(of: jpeg))))
        store.remove(pasted)
        XCTAssertNil(ImageCopy.png(of: pasted))
    }
}
