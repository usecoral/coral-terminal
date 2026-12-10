import ImageIO
import XCTest
@testable import CoralTerminal

/// Thumbnails of pasted images (T5.7): the bitmap is made at the size it shows, never the whole picture, and
/// Quick Look's list leaves out files that are gone. Over a temp folder.
@MainActor
final class ImageThumbnailTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ImageThumbnailTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ width: Int, _ height: Int, name: String = "shot.png") throws -> URL {
        let url = root.appending(path: name)
        try TestImages.data(width, height, gray: 0.4).write(to: url)
        return url
    }

    func testPixelsNeededToFillAndToFit() {
        let phone = CGSize(width: 1170, height: 2532)
        let thumb = CGSize(width: 66, height: 88)
        // Filling 66 × 88 at 2x takes the width to 132 px; the height follows at 286.
        XCTAssertEqual(ImageBitmaps.pixels(for: phone, in: thumb, scale: 2, fill: true), 286)
        XCTAssertEqual(ImageBitmaps.pixels(for: phone, in: thumb, scale: 1, fill: true), 143)
        // Fitting inside 220 × 186 at 2x is bound by the height: 372 px.
        XCTAssertEqual(ImageBitmaps.pixels(for: phone, in: CGSize(width: 220, height: 186), scale: 2, fill: false), 372)
        // A wide picture fills by its height.
        XCTAssertEqual(ImageBitmaps.pixels(for: CGSize(width: 2000, height: 500), in: thumb, scale: 2, fill: true), 704)
        // Never more than the picture has.
        XCTAssertEqual(ImageBitmaps.pixels(for: CGSize(width: 40, height: 30), in: thumb, scale: 2, fill: true), 40)
        XCTAssertEqual(ImageBitmaps.pixels(for: .zero, in: thumb, scale: 2, fill: true), 1)
        // A strip 300 px wide and three million tall fills the thumbnail by its width: capped, never decoded whole.
        XCTAssertEqual(ImageBitmaps.pixels(for: CGSize(width: 300, height: 3_000_000), in: thumb, scale: 2, fill: true),
                       ImageBitmaps.most)
        XCTAssertEqual(ImageBitmaps.pixels(for: CGSize(width: 1e12, height: 1e12), in: thumb, scale: 2, fill: true), 176)
    }

    func testDownsamplingReturnsAtMostTheAskedSize() throws {
        let url = try file(600, 1300)
        for asked in [16, 64, 143, 286, 572] {
            let bitmap = try XCTUnwrap(ImageBitmaps.downsampled(url, pixels: asked), "\(asked)")
            XCTAssertLessThanOrEqual(max(bitmap.width, bitmap.height), asked, "\(asked)")
            XCTAssertGreaterThan(min(bitmap.width, bitmap.height), 0)
        }
        let small = try XCTUnwrap(ImageBitmaps.downsampled(url, pixels: 286))
        XCTAssertEqual(small.height, 286)
        XCTAssertEqual(Double(small.width) / Double(small.height), 600.0 / 1300.0, accuracy: 0.01, "the same shape")
        let whole = try XCTUnwrap(ImageBitmaps.downsampled(url, pixels: ImageBitmaps.most))
        XCTAssertLessThanOrEqual(max(whole.width, whole.height), 1300, "never larger than the picture")
        XCTAssertNil(ImageBitmaps.downsampled(url, pixels: ImageBitmaps.most + 1), "nothing asks for more than the cap")
    }

    func testAFileThatIsNoPictureGivesNothing() throws {
        let text = root.appending(path: "notes.png")
        try Data("not a picture".utf8).write(to: text)
        XCTAssertNil(ImageBitmaps.downsampled(text, pixels: 100))
        XCTAssertNil(ImageBitmaps.downsampled(root.appending(path: "gone.png"), pixels: 100))
        XCTAssertNil(ImageBitmaps.downsampled(try file(10, 10), pixels: 0))
    }

    func testLoadedBitmapsAreKeptByFileAndSize() async throws {
        let url = try file(300, 400, name: "kept.png")
        XCTAssertNil(ImageBitmaps.cached(url, pixels: 120))
        let loaded = await ImageBitmaps.load(url, pixels: 120)
        XCTAssertEqual(loaded?.height, 120)
        XCTAssertNotNil(ImageBitmaps.cached(url, pixels: 120), "the next thumbnail of it shows at once")
        XCTAssertNil(ImageBitmaps.cached(url, pixels: 240), "another size is another bitmap")
        let missing = await ImageBitmaps.load(root.appending(path: "gone.png"), pixels: 120)
        XCTAssertNil(missing)
    }

    // MARK: Quick Look's list

    private func image(_ id: String, exists: Bool) throws -> PastedImage {
        let url = root.appending(path: "\(id).png")
        if exists { try TestImages.data(gray: 0.5).write(to: url) }
        return PastedImage(id: id, tab: "t", number: nil, session: nil, file: url, pixelSize: CGSize(width: 4, height: 6),
                           pastedAt: Date(timeIntervalSince1970: 0))
    }

    func testQuickLookSkipsFilesThatAreGone() throws {
        let a = try image("a", exists: true), b = try image("b", exists: false), c = try image("c", exists: true)
        let all = try XCTUnwrap(ImageQuickLook.present([a, b, c], at: 2))
        XCTAssertEqual(all.images.map(\.id), ["a", "c"])
        XCTAssertEqual(all.index, 1, "still on the image asked for")
        XCTAssertEqual(ImageQuickLook.present([a, b, c], at: 0)?.index, 0)
        XCTAssertEqual(ImageQuickLook.present([b, a, b, c, b], at: 3)?.images.map(\.id), ["a", "c"])
        XCTAssertEqual(ImageQuickLook.present([b, a, b, c, b], at: 3)?.index, 1)
        // Asked for the one that is gone: nothing opens, never a neighbour in its place.
        XCTAssertNil(ImageQuickLook.present([a, b, c], at: 1))
        XCTAssertNil(ImageQuickLook.present([a, b], at: 1))
        XCTAssertNil(ImageQuickLook.present([a, c], at: 9), "an index past the end doesn't crash")
        XCTAssertNil(ImageQuickLook.present([a, c], at: -3))
        XCTAssertNil(ImageQuickLook.present([b], at: 0), "nothing to show")
        XCTAssertNil(ImageQuickLook.present([], at: 0))
        XCTAssertFalse(ImageQuickLook.show([b], at: 0), "and no panel opens for it")
        XCTAssertFalse(ImageQuickLook.show([a, b], at: 1))
        // With no panel up, pruning touches nothing.
        ImageQuickLook.prune()
        ImageQuickLook.close()
    }
}
