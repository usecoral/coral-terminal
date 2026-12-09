import SwiftUI
import XCTest
@testable import CoralTerminal

/// The inspector's Images (T5.7): which thumbnails show, the fold, the arrows between them, and what a pane's
/// underlines wait on. Over a temp folder.
@MainActor
final class InspectorImagesTests: XCTestCase {
    private var root: URL!
    private var store: PastedImageStore!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "InspectorImagesTests-\(UUID().uuidString)")
        store = PastedImageStore(folder: root.appending(path: "Images"))
        SampleImages.State.shared.tabs = []
    }

    override func tearDownWithError() throws {
        SampleImages.State.shared.tabs = []
        try? FileManager.default.removeItem(at: root)
    }

    private func makeUI() -> WorkspaceUI {
        WorkspaceUI(defaults: UserDefaults(suiteName: "InspectorImagesTests-\(UUID().uuidString)")!, images: store)
    }

    /// `count` images pasted a second apart, oldest first, each its own picture.
    @discardableResult
    private func paste(_ count: Int, tab: String = "t") throws -> [PastedImage] {
        try (0..<count).map { i in
            try store.save(TestImages.data(gray: CGFloat(i + 1) / CGFloat(count + 2)), tab: tab, at: t0 + Double(i))
        }
    }

    func testTheNewestSixShowInPastedOrder() throws {
        let images = try paste(8)
        let folded = ImagesPanel.shown(images, expanded: false)
        XCTAssertEqual(folded.map(\.id), images.suffix(6).map(\.id), "the last six, oldest of them first")
        XCTAssertEqual(folded.last?.id, images.last?.id, "the newest closes the row")
        XCTAssertEqual(ImagesPanel.shown(images, expanded: true).map(\.id), images.map(\.id),
                       "expanded, the older ones lead in place")
        XCTAssertEqual(ImagesPanel.ordered(images).map(\.id), images.map(\.id), "Quick Look's order too")
    }

    func testFewImagesNeedNoFold() throws {
        XCTAssertEqual(ImagesPanel.shown([], expanded: false), [])
        let three = try paste(3)
        XCTAssertEqual(ImagesPanel.shown(three, expanded: false).count, 3)
        XCTAssertNil(ImagesPanel.foldTitle(count: 3, expanded: false))
        XCTAssertNil(ImagesPanel.foldTitle(count: 6, expanded: false), "six fit")
        XCTAssertNil(ImagesPanel.foldTitle(count: 6, expanded: true))
        XCTAssertEqual(ImagesPanel.foldTitle(count: 7, expanded: false), "Show all 7")
        XCTAssertEqual(ImagesPanel.foldTitle(count: 7, expanded: true), "Show less")
        XCTAssertEqual(ImagesPanel.shown(try paste(4, tab: "u") + three, expanded: false).count, 6)
    }

    func testTheFoldIsPerTabAndInMemory() {
        let panel = makeUI().imagesPanel
        XCTAssertFalse(panel.isExpanded("a"))
        panel.toggle("a")
        XCTAssertTrue(panel.isExpanded("a"))
        XCTAssertFalse(panel.isExpanded("b"), "another tab stays folded")
        panel.toggle("a")
        XCTAssertFalse(panel.isExpanded("a"))
        XCTAssertFalse(makeUI().imagesPanel.isExpanded("a"), "a new window starts folded")
    }

    func testThreeAcrossIn214Points() {
        // The inspector's content is 214 pt wide inside its padding: three thumbnails and two gaps fill it.
        XCTAssertEqual(InspectorImages.thumb, CGSize(width: 66, height: 88))
        XCTAssertEqual(CGFloat(ImagesPanel.perRow) * InspectorImages.thumb.width
                       + CGFloat(ImagesPanel.perRow - 1) * InspectorImages.gap, 214)
        XCTAssertLessThanOrEqual(214, WorkspaceView.inspectorWidth - 2 * 16)
        XCTAssertEqual(ImagesPanel.folded, 2 * ImagesPanel.perRow, "two rows while folded")
    }

    func testArrowsMoveAmongTheThumbnails() {
        XCTAssertEqual(ImagesPanel.move(from: 0, by: .rightArrow, count: 6), 1)
        XCTAssertEqual(ImagesPanel.move(from: 1, by: .leftArrow, count: 6), 0)
        XCTAssertEqual(ImagesPanel.move(from: 1, by: .downArrow, count: 6), 4, "a row down")
        XCTAssertEqual(ImagesPanel.move(from: 4, by: .upArrow, count: 6), 1)
        XCTAssertNil(ImagesPanel.move(from: 0, by: .leftArrow, count: 6), "it stays at an edge")
        XCTAssertNil(ImagesPanel.move(from: 5, by: .rightArrow, count: 6))
        XCTAssertNil(ImagesPanel.move(from: 4, by: .downArrow, count: 6))
        XCTAssertNil(ImagesPanel.move(from: 2, by: .downArrow, count: 5), "no thumbnail under it")
        XCTAssertNil(ImagesPanel.move(from: 0, by: .space, count: 6))
    }

    func testShowImagesBumpsTheFocusAskEachTime() {
        let panel = makeUI().imagesPanel
        let before = panel.focusRequest
        panel.focusFirst()
        panel.focusFirst()
        XCTAssertEqual(panel.focusRequest, before + 2, "asking twice works twice")
        XCTAssertFalse(panel.hasFocus, "until the section says a thumbnail has the keyboard")
    }

    func testTheSectionCountsTheTabsImagesAndAsksOnlyOnScreen() throws {
        let ui = makeUI()
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 0, "no section without images")
        XCTAssertFalse(ui.hasImages("t"))
        XCTAssertFalse(ui.hasImages(nil))
        let pasted = try paste(2)
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 0, "still in the agent's draft: not listed")
        XCTAssertFalse(ui.hasImages("t"))
        store.markSent([pasted[0]])
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 1, "the section comes with the first one sent")
        store.markSent(pasted)
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t").count, 2)
        XCTAssertEqual(InspectorImages(ui: ui, tab: "u").count, 0)
        XCTAssertTrue(ui.hasImages("t"))
        XCTAssertEqual(InspectorImages(ui: ui, tab: "t", onScreen: true).refreshKey, "t")
        XCTAssertNil(InspectorImages(ui: ui, tab: "t", onScreen: false).refreshKey, "a closed inspector asks nothing")
    }

    func testAPaneReadsTheScreenForPlaceholdersOnlyWhenThereAreImages() throws {
        let ui = makeUI()
        XCTAssertNil(ui.imageMarksKey(for: "t"), "no images: the terminal is never scanned")
        let first = try paste(1)[0]
        XCTAssertNil(ui.imageMarksKey(for: "t"), "nor where no number can name one: a Terminal or Codex tab")
        ui.claudeSession = { $0 == "t" || $0 == "u" ? "0e1673a1-c404-46fe-9252-e135a5c76bbb" : nil }
        let one = try XCTUnwrap(ui.imageMarksKey(for: "t"))
        XCTAssertNil(ui.imageMarksKey(for: "u"), "another tab's images don't count")
        XCTAssertEqual(ui.imageMarksKey(for: "t"), one, "the same images, the same key")
        // The agent's number arriving changes what a placeholder names: the pane looks again.
        store.adopt(data: try Data(contentsOf: first.file), number: 1, tab: "t")
        XCTAssertNotEqual(ui.imageMarksKey(for: "t"), one)
        store.remove(first)
        XCTAssertNil(ui.imageMarksKey(for: "t"))
        // The sample images answer in every tab, whatever runs there.
        SampleImages.fill(store, tab: "sample-tab")
        XCTAssertNotNil(ui.imageMarksKey(for: "u"))
        XCTAssertNotNil(ui.imageMarksKey(for: "a-terminal"))
    }
}
