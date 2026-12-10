import CoralHistory
import ImageIO
import XCTest
@testable import CoralTerminal

/// The sample images (T5.7): three different screenshots drawn in code, saved into a tab as images 1 to 3, in a
/// temp folder.
@MainActor
final class SampleImagesTests: XCTestCase {
    private var root: URL!
    private var store: PastedImageStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SampleImagesTests-\(UUID().uuidString)")
        store = PastedImageStore(folder: root.appending(path: "Images"))
        SampleImages.State.shared.tabs = []
    }

    override func tearDownWithError() throws {
        SampleImages.State.shared.tabs = []
        try? FileManager.default.removeItem(at: root)
    }

    /// The picture's size in pixels and how bright its top-left corner is, 0 to 1.
    private func look(_ data: Data) throws -> (size: CGSize, corner: CGFloat) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // The image's top-left pixel, drawn over the one pixel there is.
        context.draw(image, in: CGRect(x: 0, y: 1 - image.height, width: image.width, height: image.height))
        return (CGSize(width: image.width, height: image.height), CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 765)
    }

    func testThreeDifferentTallScreenshotsOneOfThemDark() throws {
        let shots = try SampleImages.Shot.allCases.map { try XCTUnwrap(SampleImages.png($0)) }
        XCTAssertEqual(shots.count, 3)
        XCTAssertEqual(Set(shots).count, 3, "each its own picture")
        for data in shots {
            XCTAssertTrue(TestImages.isPNG(data))
            XCTAssertEqual(try look(data).size, CGSize(width: 585, height: 1266))
            XCTAssertLessThan(data.count, 400_000, "light enough to write three per tab")
        }
        XCTAssertEqual(try shots.map { try look($0).corner > 0.5 }, [true, false, true], "the conversation is the dark one")
    }

    func testFillPutsThemOnTheTabAsImagesOneToThree() throws {
        let own = try store.save(TestImages.data(), tab: "claude-1", at: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertTrue(SampleImages.fill(store, tab: "claude-1"))
        let images = store.images(for: "claude-1")
        XCTAssertEqual(images.map(\.number), [nil, 1, 2, 3], "oldest first, in the order they were pasted")
        XCTAssertEqual(images.dropFirst().map(\.pixelSize), Array(repeating: SampleImages.size, count: 3))
        XCTAssertEqual(store.image(tab: "claude-1", number: 2)?.id, images[2].id)
        XCTAssertTrue(SampleImages.State.shared.on)
        XCTAssertEqual(SampleImages.State.shared.tabs, ["claude-1"])

        // Again: the same three, not six.
        XCTAssertTrue(SampleImages.fill(store, tab: "claude-1"))
        XCTAssertEqual(store.images(for: "claude-1").map(\.number), [nil, 1, 2, 3])

        // A real session's numbers never find them.
        XCTAssertNil(store.image(tab: "claude-1", number: 1, session: "0e1673a1-c404-46fe-9252-e135a5c76bbb"))

        SampleImages.clear(store, tab: "claude-1")
        XCTAssertEqual(store.images(for: "claude-1"), [own], "the tab's own image stays")
        XCTAssertFalse(SampleImages.State.shared.on)
    }

    func testTheSampleConversationCarriesTwoOfThemWhileTheTabHoldsThem() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SampleImagesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines: [SampleChats.Line] = [(true, 30, "Search is slow."), (false, 28, "p95 is 412 ms now.")]
        let url = try SampleChats.write(lines, to: folder.appending(path: "claude-1.jsonl"), extra: SampleImages.chatLines())
        let page = try XCTUnwrap(ChatSession.read(url.path, before: nil, working: false).page)
        let prompts = page.items.map(\.entry).filter { $0.kind == .prompt }
        XCTAssertEqual(prompts.count, 2)
        let sent = try XCTUnwrap(prompts.last)
        XCTAssertEqual(sent.images.map(\.number), [1, 2], "numbered as the sample images are, so they show at once")
        XCTAssertEqual(sent.textWithoutImages, SampleImages.chatPrompt)
        XCTAssertEqual(page.items.last { $0.entry.kind == .reply }?.entry.text, SampleImages.chatReply)
        XCTAssertEqual(CoralHistory.ConversationReader.imageData(sent.images[0]), SampleImages.png(.inbox), "the picture itself is in the file")
        // Without them the conversation is as it always was.
        let plain = try SampleChats.write(lines, to: folder.appending(path: "plain.jsonl"))
        XCTAssertEqual(ChatSession.read(plain.path, before: nil, working: false).page?.items
            .filter { $0.entry.kind == .prompt || $0.entry.kind == .reply }.count, 2)
        for text in [SampleImages.chatPrompt, SampleImages.chatReply] {
            XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
        }
    }

    func testFillSaysWhenTheTabCantHoldThem() {
        XCTAssertFalse(SampleImages.fill(store, tab: "../up"))
        XCTAssertFalse(SampleImages.State.shared.on)
    }
}
