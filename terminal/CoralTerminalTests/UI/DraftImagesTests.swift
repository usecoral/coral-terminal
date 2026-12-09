import AppKit
import XCTest
@testable import CoralTerminal

/// The message box's images (T5.7): what ⌘V adds, what × and Backspace take away, what a send takes and a failed
/// one gives back. Over a temp folder, with a made-up clipboard: the real one is never read.
@MainActor
final class DraftImagesTests: XCTestCase {
    private struct Clipboard: PasteClipboard {
        var items: [NSPasteboard.PasteboardType: Data] = [:]

        var types: [NSPasteboard.PasteboardType]? { Array(items.keys) }
        func string(forType type: NSPasteboard.PasteboardType) -> String? {
            items[type].flatMap { String(data: $0, encoding: .utf8) }
        }
        func data(forType type: NSPasteboard.PasteboardType) -> Data? { items[type] }
    }

    /// What a text view's handlers were called with.
    @MainActor
    private final class Calls {
        var images: [Data] = []
        var backspaces = 0
    }

    private var root: URL!
    private var store: PastedImageStore!
    private var drafts: DraftImages!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "DraftImagesTests-\(UUID().uuidString)")
        store = PastedImageStore(folder: root.appending(path: "Images"))
        drafts = DraftImages()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func exists(_ image: PastedImage) -> Bool { FileManager.default.fileExists(atPath: image.file.path) }

    private func add(_ gray: CGFloat, tab: String = "t", after seconds: TimeInterval = 0) throws -> PastedImage {
        try XCTUnwrap(drafts.add(TestImages.data(gray: gray), tab: tab, store: store, at: t0 + seconds))
    }

    // MARK: The chips

    func testPastedImagesWaitInPastedOrderPerTab() throws {
        XCTAssertEqual(drafts.images(for: "t", in: store), [])
        let first = try add(0.1), second = try add(0.2, after: 1)
        let other = try add(0.3, tab: "u", after: 2)
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [first.id, second.id])
        XCTAssertEqual(drafts.images(for: "u", in: store).map(\.id), [other.id])
        XCTAssertEqual(store.images(for: "t").map(\.id), [first.id, second.id], "saved as the tab's images at once")
        XCTAssertNil(first.number, "the agent hasn't seen it yet")
        // Another tab or the Terminal face and back: the same model answers, nothing was kept in the view.
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [first.id, second.id])
    }

    func testAnImageThatCannotBeSavedAddsNothing() {
        XCTAssertNil(drafts.add(Data("not a picture".utf8), tab: "t", store: store))
        XCTAssertNil(drafts.add(TestImages.pdf(), tab: "t", store: store))
        XCTAssertNil(drafts.add(TestImages.data(), tab: "../up", store: store))
        XCTAssertEqual(drafts.images(for: "t", in: store), [])
        XCTAssertEqual(store.images(for: "t"), [])
    }

    func testRemoveTakesTheImageOutAndDeletesIt() throws {
        let first = try add(0.1), second = try add(0.2, after: 1)
        drafts.remove(first, store: store)
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [second.id])
        XCTAssertEqual(store.images(for: "t").map(\.id), [second.id])
        XCTAssertFalse(exists(first), "never sent, so nothing is kept of it")
        XCTAssertTrue(exists(second))
    }

    func testBackspaceTakesTheLastImage() throws {
        let first = try add(0.1), second = try add(0.2, after: 1)
        XCTAssertEqual(drafts.removeLast(tab: "t", store: store)?.id, second.id)
        XCTAssertFalse(exists(second))
        XCTAssertEqual(drafts.removeLast(tab: "t", store: store)?.id, first.id)
        XCTAssertNil(drafts.removeLast(tab: "t", store: store), "none left: the key goes on to the text")
        XCTAssertEqual(store.images(for: "t"), [])
        // Only a fresh press in a box with no text at all, and no input method composing.
        XCTAssertTrue(DraftImages.backspaceTakesImage(empty: true, repeating: false, composing: false))
        XCTAssertFalse(DraftImages.backspaceTakesImage(empty: false, repeating: false, composing: false),
                       "with words in the box the key only ever deletes text")
        XCTAssertFalse(DraftImages.backspaceTakesImage(empty: true, repeating: true, composing: false),
                       "held down to erase a sentence, it stops at the start and takes no image")
        XCTAssertFalse(DraftImages.backspaceTakesImage(empty: true, repeating: false, composing: true))
    }

    func testAWaitingImageIsKnownToTheStoreUntilItLeavesTheBox() throws {
        let first = try add(0.1), second = try add(0.2, after: 1)
        XCTAssertEqual(store.waiting, [first.id, second.id], "never dropped to make room, never sent by a Return")
        drafts.remove(first, store: store)
        XCTAssertEqual(store.waiting, [second.id])
        let sent = drafts.take("t", store: store)
        XCTAssertEqual(store.waiting, [])
        drafts.restore(sent, tab: "t", store: store)
        XCTAssertEqual(store.waiting, [second.id], "back in the box after a send that didn't go out")
    }

    func testDataThatIsNoPNGIsMadeIntoOneOffTheMainActor() async throws {
        let tiff = TestImages.data(8, 3, gray: 0.3, type: .tiff)
        XCTAssertFalse(PastedImageStore.isPNG(tiff))
        XCTAssertTrue(PastedImageStore.isPNG(TestImages.data()))
        let added = await drafts.addConverted(tiff, tab: "t", store: store, at: t0)
        let image = try XCTUnwrap(added)
        XCTAssertEqual(image.file.pathExtension, "png")
        XCTAssertTrue(TestImages.isPNG(try Data(contentsOf: image.file)))
        XCTAssertEqual(image.pixelSize, CGSize(width: 8, height: 3))
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [image.id])
        let none = await drafts.addConverted(Data("nope".utf8), tab: "t", store: store)
        XCTAssertNil(none)
        XCTAssertEqual(drafts.images(for: "t", in: store).count, 1)
    }

    func testAnImageDeletedElsewhereLeavesTheBox() throws {
        let first = try add(0.1), second = try add(0.2, after: 1)
        store.remove(first)
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [second.id])
        store.forget(tab: "t")
        XCTAssertEqual(drafts.images(for: "t", in: store), [], "the tab's images went: no chip points at nothing")
    }

    func testASendTakesThemAndAFailedOnePutsThemBackInFront() throws {
        let first = try add(0.1), second = try add(0.2, after: 1)
        let sent = drafts.take("t", store: store)
        XCTAssertEqual(sent.map(\.id), [first.id, second.id])
        XCTAssertEqual(drafts.images(for: "t", in: store), [], "the chips go with the message")
        XCTAssertTrue(exists(first) && exists(second), "the files stay: they are the tab's images now")
        XCTAssertEqual(drafts.take("t", store: store), [])
        // Pasted while the first message was on its way; then that one comes back.
        let later = try add(0.3, after: 2)
        drafts.restore(sent, tab: "t", store: store)
        XCTAssertEqual(drafts.images(for: "t", in: store).map(\.id), [first.id, second.id, later.id])
        drafts.restore(sent, tab: "t", store: store)
        XCTAssertEqual(drafts.images(for: "t", in: store).count, 3, "never the same image twice")
        drafts.restore([], tab: "u", store: store)
        XCTAssertEqual(drafts.images(for: "u", in: store), [])
    }

    // MARK: The text view

    private func textView(takesImages: Bool = true) -> (ComposerTextView, Calls) {
        let view = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        let calls = Calls()
        if takesImages { view.imageHandler = { calls.images.append($0) } }
        return (view, calls)
    }

    func testAnImageAloneOnTheClipboardGoesToTheBox() {
        let png = TestImages.data()
        let (view, calls) = textView()
        XCTAssertTrue(view.pasteImage(from: Clipboard(items: [.png: png])))
        XCTAssertEqual(calls.images, [png])
        XCTAssertEqual(view.string, "", "nothing is typed for it")
    }

    func testTextOrAFilePastesAsItAlwaysDid() {
        let png = TestImages.data()
        let (view, calls) = textView()
        XCTAssertFalse(view.pasteImage(from: Clipboard(items: [.string: Data("hello".utf8)])))
        XCTAssertFalse(view.pasteImage(from: Clipboard(items: [.string: Data("hello".utf8), .png: png])),
                       "text with a picture of it (a spreadsheet's cells) is text")
        XCTAssertFalse(view.pasteImage(from: Clipboard(items: [.fileURL: Data("file:///a.png".utf8), .tiff: png])))
        XCTAssertFalse(view.pasteImage(from: Clipboard()))
        XCTAssertEqual(calls.images, [])
        // A box that takes no images (the start card's) leaves an image paste to the text view.
        let (plain, none) = textView(takesImages: false)
        XCTAssertFalse(plain.pasteImage(from: Clipboard(items: [.png: png])))
        XCTAssertEqual(none.images, [])
    }

    func testPasteStaysOnInTheMenuForAPicture() {
        let (view, _) = textView()
        XCTAssertTrue(view.offersImagePaste(from: Clipboard(items: [.png: Data([1])])))
        XCTAssertTrue(view.offersImagePaste(from: Clipboard(items: [.tiff: Data([1])])))
        XCTAssertFalse(view.offersImagePaste(from: Clipboard(items: [.pdf: Data([1])])))
        XCTAssertFalse(view.offersImagePaste(from: Clipboard()))
        XCTAssertFalse(textView(takesImages: false).0.offersImagePaste(from: Clipboard(items: [.png: Data([1])])))
    }

    func testBackspaceInAnEmptyBoxAsksForTheLastChip() {
        let (view, calls) = textView()
        var takes = true
        view.backspaceAtStart = {
            calls.backspaces += 1
            return takes
        }
        // Words in the box: the key deletes text and asks nobody, at the very start too.
        view.string = "ab"
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(calls.backspaces, 0, "a sentence erased down to its start costs no image")
        XCTAssertEqual(view.string, "ab")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "b")
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "b", "the caret is at the start: nothing left of it")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(calls.backspaces, 0, "the press that emptied the box took no chip")
        // The box is empty: the next press takes the last chip.
        view.deleteBackward(nil)
        XCTAssertEqual(calls.backspaces, 1)
        // No chip left: the key goes on as always, with nothing to delete.
        takes = false
        view.deleteBackward(nil)
        XCTAssertEqual(calls.backspaces, 2)
        XCTAssertEqual(view.string, "")
    }
}
