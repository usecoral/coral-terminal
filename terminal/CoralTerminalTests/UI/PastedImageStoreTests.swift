import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import CoralTerminal

/// Small pictures made in memory, for the pasted image tests.
enum TestImages {
    /// A `width` × `height` picture of one gray, as `type` data. Different grays make different bytes.
    static func data(_ width: Int = 4, _ height: Int = 6, gray: CGFloat = 0.5, type: UTType = .png) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func isPNG(_ data: Data) -> Bool { data.starts(with: [0x89, 0x50, 0x4E, 0x47]) }

    /// A one-page PDF of one gray: a picture ImageIO reads, of a kind the store doesn't keep.
    static func pdf(gray: CGFloat = 0.5) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 20, height: 30)
        let context = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        return out as Data
    }
}

/// The store of pasted images (T5.7) over a temp folder: what is written and how, what is refused, how the
/// agent's own file finds its pasted image, the cap, and that a new store over the same folder reads it all back.
@MainActor
final class PastedImageStoreTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var store: PastedImageStore!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    /// The stores' clock: an hour after `t0`, so what a test pastes around then is fresh whenever the test runs.
    private nonisolated var clock: @Sendable () -> Date {
        let now = t0 + 3600
        return { now }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "PastedImageStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = root.appending(path: "Images")
        store = PastedImageStore(folder: folder, now: clock)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The agent's own file: `data` in a folder outside the store, written at `modified`.
    private func agentFile(_ name: String, _ data: Data, modified: Date) throws -> URL {
        let url = root.appending(path: "agent/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    // MARK: Saving

    func testSaveKeepsAPNGPrivatelyAndReadsItsSize() throws {
        let png = TestImages.data(4, 6)
        let image = try store.save(png, tab: "tab-1", at: t0)
        XCTAssertEqual(image.tab, "tab-1")
        XCTAssertNil(image.number)
        XCTAssertEqual(image.pixelSize, CGSize(width: 4, height: 6))
        XCTAssertEqual(image.pastedAt, t0)
        XCTAssertEqual(image.file.deletingLastPathComponent().path, folder.appending(path: "tab-1").path)
        XCTAssertEqual(image.file.pathExtension, "png")
        XCTAssertEqual(image.id, image.file.deletingPathExtension().lastPathComponent)
        XCTAssertTrue(image.id.hasPrefix("p-1790000000000-"), image.id)
        XCTAssertEqual(try Data(contentsOf: image.file), png, "a PNG is kept byte for byte")
        XCTAssertEqual(try mode(image.file), 0o600)
        XCTAssertEqual(try mode(folder.appending(path: "tab-1")), 0o700)
        XCTAssertEqual(try mode(folder.appending(path: "tab-1/index.json")), 0o600)
        XCTAssertEqual(store.images(for: "tab-1"), [image])
        XCTAssertEqual(store.images(for: "tab-2"), [])
    }

    func testSaveWritesATIFFAsAPNG() throws {
        let image = try store.save(TestImages.data(8, 3, type: .tiff), tab: "t", at: t0)
        XCTAssertEqual(image.file.pathExtension, "png")
        XCTAssertTrue(TestImages.isPNG(try Data(contentsOf: image.file)))
        XCTAssertEqual(image.pixelSize, CGSize(width: 8, height: 3))
    }

    func testImagesComeOldestFirst() throws {
        let late = try store.save(TestImages.data(gray: 0.1), tab: "t", at: t0 + 30)
        let early = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0)
        XCTAssertEqual(store.images(for: "t"), [early, late])
    }

    func testRefusesWhatIsNoImage() {
        XCTAssertThrowsError(try store.save(Data("not a picture".utf8), tab: "t")) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .notAnImage)
        }
        XCTAssertThrowsError(try store.save(Data(), tab: "t")) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .notAnImage)
        }
        XCTAssertFalse(exists(folder), "a refused paste writes nothing")
    }

    func testKeepsOnlyStillRasterPictures() throws {
        XCTAssertEqual(PastedImageStore.kinds, ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp",
                                                "public.tiff", "public.heic", "public.heif", "com.microsoft.bmp"])
        // ImageIO reads a PDF's page as a picture; the store still refuses it, pasted or from the agent.
        let pdf = TestImages.pdf()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(pdf as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "com.adobe.pdf")
        XCTAssertThrowsError(try store.save(pdf, tab: "t")) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .notAnImage)
        }
        XCTAssertNil(store.adopt(data: pdf, number: 1, tab: "t"))
        XCTAssertNil(store.adopt(data: pdf, tab: "t"))
        XCTAssertNil(store.adopt(file: try agentFile("1.pdf", pdf, modified: t0), number: 1, tab: "t"))
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><rect width="4" height="4"/></svg>"#.utf8)
        XCTAssertThrowsError(try store.save(svg, tab: "t"))
        XCTAssertNil(store.adopt(data: svg, number: 2, tab: "t"))
        XCTAssertFalse(exists(folder), "nothing was written for any of them")
        // The kinds a screenshot or a photo comes as are all kept: a paste as a PNG, the agent's copy as it is.
        for (i, type) in [UTType.png, .jpeg, .gif, .tiff, .bmp].enumerated() {
            let data = TestImages.data(gray: CGFloat(i + 1) / 10, type: type)
            XCTAssertEqual(try store.save(data, tab: "p").file.pathExtension, "png", type.identifier)
            let copy = try XCTUnwrap(store.adopt(data: data, number: i + 1, tab: "a"), type.identifier)
            XCTAssertEqual(try Data(contentsOf: copy.file), data, type.identifier)
        }
    }

    func testRefusesAnImageThatIsTooLarge() throws {
        XCTAssertEqual(PastedImageStore.Limits().bytes, 20 << 20)
        let png = TestImages.data(64, 64)
        let small = PastedImageStore(folder: folder, now: clock, limits: .init(bytes: png.count - 1))
        XCTAssertThrowsError(try small.save(png, tab: "t")) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .tooLarge)
        }
        // A TIFF is measured as the PNG it becomes, and before that by how much is read at all.
        let tiff = TestImages.data(64, 64, type: .tiff)
        XCTAssertGreaterThan(tiff.count, png.count)
        XCTAssertNoThrow(try PastedImageStore(folder: folder, now: clock, limits: .init(bytes: png.count + 200)).save(tiff, tab: "t"))
        let narrow = PastedImageStore(folder: folder, now: clock, limits: .init(sourceBytes: tiff.count - 1))
        XCTAssertThrowsError(try narrow.save(tiff, tab: "u")) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .tooLarge)
        }
        XCTAssertFalse(exists(folder.appending(path: "u")))
    }

    func testRefusesTabIDsThatAreNotAPlainName() throws {
        let bad = ["", ".", "..", "../up", "a/b", "/abs", ".hidden", "a b", "a:b", "tab\n", "é", String(repeating: "a", count: 129)]
        for tab in bad {
            XCTAssertFalse(PastedImageStore.isTabID(tab), tab)
            XCTAssertThrowsError(try store.save(TestImages.data(), tab: tab), tab) {
                XCTAssertEqual($0 as? PastedImageStore.SaveError, .badTab)
            }
            XCTAssertNil(store.adopt(data: TestImages.data(), number: 1, tab: tab), tab)
            XCTAssertEqual(store.images(for: tab), [], tab)
            store.forget(tab: tab)
        }
        XCTAssertFalse(exists(folder), "nothing was written for any of them")
        XCTAssertTrue(exists(root), "and forgetting '..' deleted nothing")
        for tab in ["claude-1", UUID().uuidString, "a.b_c", String(repeating: "a", count: 128)] {
            XCTAssertTrue(PastedImageStore.isTabID(tab), tab)
        }
    }

    // MARK: Adopting

    func testAdoptGivesTheNumberToThePastedImageWithTheSameBytes() throws {
        let first = try store.save(TestImages.data(gray: 0.1), tab: "t", at: t0)
        let second = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 + 1)
        // Written an hour later: only the bytes say it is the second.
        let file = try agentFile("7.png", TestImages.data(gray: 0.2), modified: t0 + 3600)
        let adopted = try XCTUnwrap(store.adopt(file: file, number: 7, tab: "t"))
        XCTAssertEqual(adopted.id, second.id)
        XCTAssertEqual(adopted.number, 7)
        XCTAssertEqual(store.images(for: "t").map(\.number), [nil, 7])
        XCTAssertEqual(store.image(tab: "t", number: 7)?.id, second.id)
        XCTAssertNil(store.image(tab: "t", number: 1))
        XCTAssertEqual(store.images(for: "t").first, first)
    }

    func testAFileOfTheAgentFindsTheImageHandedOverJustBefore() throws {
        // The agent scaled the picture down, so its file's bytes are its own: half the size, the same shape.
        let own = TestImages.data(2, 3, gray: 0.9)
        let long = try store.save(TestImages.data(gray: 0.1), tab: "t", at: t0 - 60)
        let a = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 5)
        let b = try store.save(TestImages.data(gray: 0.3), tab: "t", at: t0 - 3)
        let later = try store.save(TestImages.data(gray: 0.4), tab: "t", at: t0 + 30)
        store.handed([long], at: t0 - 60)
        store.handed([a, b], at: t0 - 2)
        store.handed([later], at: t0 + 30)
        XCTAssertEqual(store.adopt(file: try agentFile("1.png", own, modified: t0), number: 1, tab: "t")?.id, a.id)
        XCTAssertEqual(store.adopt(file: try agentFile("2.png", own, modified: t0), number: 2, tab: "t")?.id, b.id)
        XCTAssertEqual(store.images(for: "t").map(\.number), [nil, 1, 2, nil])
        // Nothing left that was handed over in the 10 seconds before: the agent's own picture is kept.
        let third = try XCTUnwrap(store.adopt(file: try agentFile("3.png", own, modified: t0), number: 3, tab: "t"))
        XCTAssertFalse([long.id, a.id, b.id, later.id].contains(third.id))
        XCTAssertEqual(store.images(for: "t").count, 5)
    }

    func testOnlyAnImageWhosePathWentInIsFoundByTime() throws {
        // X waits as a chip in Chat's message box; Y was pasted into the terminal a moment ago.
        let own = TestImages.data(2, 3, gray: 0.9)
        let x = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 4)
        let y = try store.save(TestImages.data(gray: 0.3), tab: "t", at: t0 - 2)
        store.handed([y], at: t0 - 2)
        XCTAssertEqual(store.adopt(file: try agentFile("1.png", own, modified: t0), number: 1, tab: "t")?.id, y.id,
                       "the one handed over, though the chip is older")
        XCTAssertNil(store.images(for: "t").first { $0.id == x.id }?.number)
        // Nothing handed over at all: a time alone matches nothing.
        let z = try store.save(TestImages.data(gray: 0.4), tab: "u", at: t0 - 2)
        let copy = try XCTUnwrap(store.adopt(file: try agentFile("2.png", own, modified: t0), number: 2, tab: "u"))
        XCTAssertNotEqual(copy.id, z.id)
    }

    func testAmongSeveralTheOneHandedOverClosestInTimeIsFound() throws {
        let own = TestImages.data(2, 3, gray: 0.9)
        let early = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 100)
        let close = try store.save(TestImages.data(gray: 0.3), tab: "t", at: t0 - 90)
        store.handed([early], at: t0 - 8)
        store.handed([close], at: t0 - 1)
        XCTAssertEqual(store.adopt(file: try agentFile("1.png", own, modified: t0), number: 1, tab: "t")?.id, close.id,
                       "not the oldest: the one whose path went in right before the file appeared")
        // Two handed over in one paste: the agent's files, in their order, find them in theirs.
        let a = try store.save(TestImages.data(gray: 0.4), tab: "u", at: t0 - 50)
        let b = try store.save(TestImages.data(gray: 0.5), tab: "u", at: t0 - 40)
        store.handed([a, b], at: t0 - 1)
        XCTAssertEqual(store.adopt(file: try agentFile("5.png", own, modified: t0), number: 5, tab: "u")?.id, a.id)
        XCTAssertEqual(store.adopt(file: try agentFile("6.png", own, modified: t0), number: 6, tab: "u")?.id, b.id)
    }

    func testAFileOfAnotherShapeOrLargerIsNotThatImage() throws {
        XCTAssertTrue(PastedImageStore.sameAgain(CGSize(width: 1170, height: 2532), CGSize(width: 1170, height: 2532)))
        XCTAssertTrue(PastedImageStore.sameAgain(CGSize(width: 2340, height: 5064), CGSize(width: 924, height: 2000)),
                      "scaled down, the same shape within a percent")
        XCTAssertFalse(PastedImageStore.sameAgain(CGSize(width: 1170, height: 2532), CGSize(width: 2340, height: 5064)),
                       "an agent never makes a picture larger")
        XCTAssertFalse(PastedImageStore.sameAgain(CGSize(width: 1170, height: 2532), CGSize(width: 1148, height: 354)))
        XCTAssertFalse(PastedImageStore.sameAgain(CGSize(width: 100, height: 100), CGSize(width: 100, height: 97)))
        XCTAssertFalse(PastedImageStore.sameAgain(.zero, CGSize(width: 4, height: 6)))
        let pasted = try store.save(TestImages.data(4, 6, gray: 0.2), tab: "t", at: t0 - 2)
        store.handed([pasted], at: t0 - 2)
        let wide = try XCTUnwrap(store.adopt(file: try agentFile("1.png", TestImages.data(6, 2, gray: 0.9), modified: t0),
                                             number: 1, tab: "t"))
        XCTAssertNotEqual(wide.id, pasted.id, "another shape: another picture, kept as the agent's own")
        let larger = try XCTUnwrap(store.adopt(file: try agentFile("2.png", TestImages.data(8, 12, gray: 0.9), modified: t0),
                                               number: 2, tab: "t"))
        XCTAssertNotEqual(larger.id, pasted.id)
        XCTAssertEqual(store.adopt(file: try agentFile("3.png", TestImages.data(2, 3, gray: 0.9), modified: t0),
                                   number: 3, tab: "t")?.id, pasted.id)
    }

    func testAFileThatWasThereBeforeThePasteIsNeverFoundByTime() throws {
        // A decoy 7.png lay in the agent's folder before Coral pasted, carrying a time just after the paste.
        let pasted = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 2)
        store.handed([pasted], at: t0 - 2, present: [3, 7])
        let decoy = try XCTUnwrap(store.adopt(file: try agentFile("7.png", TestImages.data(2, 3, gray: 0.9), modified: t0),
                                              number: 7, tab: "t"))
        XCTAssertNotEqual(decoy.id, pasted.id, "the number isn't the user's image: the decoy is only itself")
        XCTAssertNil(store.images(for: "t").first { $0.id == pasted.id }?.number)
        // The file the agent made after the paste is found.
        XCTAssertEqual(store.adopt(file: try agentFile("8.png", TestImages.data(2, 3, gray: 0.8), modified: t0),
                                   number: 8, tab: "t")?.id, pasted.id)
        // The same bytes are the same picture whenever the file was made.
        let other = try store.save(TestImages.data(gray: 0.6), tab: "u", at: t0 - 2)
        store.handed([other], at: t0 - 2, present: [1])
        XCTAssertEqual(store.adopt(file: try agentFile("1.png", TestImages.data(gray: 0.6), modified: t0 - 500),
                                   number: 1, tab: "u")?.id, other.id)
        XCTAssertEqual(store.handedInfo(pasted.id)?.at, nil, "found: its hand-over is done with")
    }

    func testAnImageHandedOverLaterIsFoundFromThen() throws {
        // Pasted into the message box, sent two minutes later: the agent's own (scaled) file is written then.
        let own = TestImages.data(2, 3, gray: 0.9)
        let a = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 120)
        let b = try store.save(TestImages.data(gray: 0.3), tab: "t", at: t0 - 90)
        let never = try store.save(TestImages.data(gray: 0.4), tab: "t", at: t0 - 60)
        store.handed([a, b], at: t0 - 1, placeholders: 2)
        XCTAssertEqual(store.handedInfo(a.id)?.placeholders, 2)
        XCTAssertEqual(store.adopt(file: try agentFile("1.png", own, modified: t0), number: 1, tab: "t")?.id, a.id)
        XCTAssertEqual(store.adopt(file: try agentFile("2.png", own, modified: t0), number: 2, tab: "t")?.id, b.id)
        // One that was never handed over is never found by time.
        let third = try XCTUnwrap(store.adopt(file: try agentFile("3.png", own, modified: t0), number: 3, tab: "t"))
        XCTAssertNotEqual(third.id, never.id)
        XCTAssertEqual(store.images(for: "t").map(\.number), [1, 2, nil, 3])
        // Handed over once, found once: the same image isn't given a second number by that time.
        store.handed([a], at: t0 + 100)
        let fourth = try XCTUnwrap(store.adopt(file: try agentFile("4.png", own, modified: t0 + 101), number: 4, tab: "t"))
        XCTAssertNotEqual(fourth.id, a.id)
    }

    func testAMessagesPictureIsThePastedImageItWasMadeFrom() throws {
        // Codex wrote the pasted screenshot into its file again as a JPEG, half the size: other bytes, no number.
        let pasted = try store.save(TestImages.data(40, 80, gray: 0.2), tab: "t", at: t0 - 120)
        let again = TestImages.data(20, 40, gray: 0.2, type: .jpeg)
        let found = try XCTUnwrap(store.adopt(data: again, tab: "t", at: t0, message: "m-1"))
        XCTAssertEqual(found.id, pasted.id, "the same picture: nothing new is stored, and it is listed once")
        XCTAssertEqual(found.message, "m-1")
        XCTAssertEqual(store.images(for: "t").count, 1)
        // Asked again, and after a relaunch, the message knows its image without a byte being compared.
        XCTAssertEqual(store.adopt(data: Data("gone".utf8), tab: "t", at: t0, message: "m-1")?.id, pasted.id)
        XCTAssertEqual(PastedImageStore(folder: folder, now: clock).known(message: "m-1", tab: "t")?.id, pasted.id)
        XCTAssertNil(store.known(message: "m-2", tab: "t"))
        XCTAssertNil(store.known(message: nil, tab: "t"))
        // Another message's picture of the same shape doesn't take the image that is tied already.
        let second = try XCTUnwrap(store.adopt(data: TestImages.data(20, 40, gray: 0.7, type: .jpeg), tab: "t", at: t0 + 5,
                                               message: "m-2"))
        XCTAssertNotEqual(second.id, pasted.id)
        XCTAssertTrue(second.id.hasPrefix("a-"))
        // Not the same picture: pasted more than ten minutes before, another shape, or smaller than the message's.
        let old = try store.save(TestImages.data(40, 80, gray: 0.3), tab: "u", at: t0 - 700)
        let wide = try store.save(TestImages.data(80, 40, gray: 0.4), tab: "u", at: t0 - 30)
        let small = try store.save(TestImages.data(10, 20, gray: 0.5), tab: "u", at: t0 - 20)
        let copy = try XCTUnwrap(store.adopt(data: again, tab: "u", at: t0, message: "m-3"))
        XCTAssertFalse([old.id, wide.id, small.id].contains(copy.id))
        // Of two that could be it, the one pasted last before the message. A chip sent later counts from its send.
        let first = try store.save(TestImages.data(40, 80, gray: 0.6), tab: "v", at: t0 - 300)
        let last = try store.save(TestImages.data(40, 80, gray: 0.7), tab: "v", at: t0 - 100)
        XCTAssertEqual(store.adopt(data: again, tab: "v", at: t0, message: "m-4")?.id, last.id)
        let chip = try store.save(TestImages.data(40, 80, gray: 0.8), tab: "w", at: t0 - 3000)
        store.handed([chip], at: t0 - 3)
        XCTAssertEqual(store.adopt(data: again, tab: "w", at: t0, message: "m-5")?.id, chip.id)
        _ = first
    }

    func testAPictureWithoutANumberIsKeptOnce() throws {
        let data = TestImages.data(gray: 0.6, type: .jpeg)
        let kept = try XCTUnwrap(store.adopt(data: data, tab: "t", at: t0))
        XCTAssertNil(kept.number)
        XCTAssertNil(kept.session)
        XCTAssertTrue(kept.sent, "a conversation's picture was in a sent message")
        XCTAssertEqual(kept.pastedAt, t0, "filed under the message's time")
        XCTAssertTrue(kept.id.hasPrefix("a-1790000000000-"), kept.id)
        XCTAssertEqual(try Data(contentsOf: kept.file), data)
        XCTAssertEqual(try mode(kept.file), 0o600)
        // Every reload of the conversation asks again: the same image answers and nothing is written.
        XCTAssertEqual(store.adopt(data: data, tab: "t", at: t0 + 500), kept)
        XCTAssertEqual(PastedImageStore(folder: folder, now: clock).adopt(data: data, tab: "t"), kept, "after a relaunch too")
        XCTAssertEqual(store.images(for: "t"), [kept])
        // The same bytes as an image that was pasted, or one the agent numbered: that one, as it is.
        let pasted = try store.save(TestImages.data(gray: 0.1), tab: "t", at: t0 + 1)
        XCTAssertEqual(store.adopt(data: TestImages.data(gray: 0.1), tab: "t")?.id, pasted.id)
        let numbered = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.2), number: 3, tab: "t", session: "s-1"))
        XCTAssertEqual(store.adopt(data: TestImages.data(gray: 0.2), tab: "t")?.id, numbered.id)
        XCTAssertEqual(store.images(for: "t").map(\.sent), [true, true, true], "each is in a sent message, so each is sent")
        XCTAssertEqual(store.images(for: "t").count, 3)
        XCTAssertNil(store.adopt(data: Data("nope".utf8), tab: "t"))
        XCTAssertNil(store.adopt(data: data, tab: "../up"))
        XCTAssertNil(PastedImageStore(folder: folder, now: clock, limits: .init(bytes: 10)).adopt(data: TestImages.data(gray: 0.7), tab: "t"))
    }

    func testACopyWithoutANumberNeverTakesOneByTime() throws {
        // A conversation's picture, kept a moment ago; then the agent writes its own (scaled) file for a new paste.
        let copy = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.6), tab: "t", at: t0 - 4))
        let pasted = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 2)
        store.handed([copy, pasted], at: t0 - 2)
        let own = try agentFile("1.png", TestImages.data(2, 3, gray: 0.9), modified: t0)
        XCTAssertEqual(store.adopt(file: own, number: 1, tab: "t")?.id, pasted.id, "the paste, though the copy is older")
        XCTAssertNil(store.images(for: "t").first { $0.id == copy.id }?.number)
        // By its bytes it is still found: the same picture is the same picture.
        XCTAssertEqual(store.adopt(data: TestImages.data(gray: 0.6), number: 2, tab: "t")?.id, copy.id)
    }

    func testANewCopyIsFiledUnderItsMessagesTime() throws {
        let pasted = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0 - 2)
        let copy = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.8), number: 5, tab: "t", session: "s-1", at: t0))
        XCTAssertEqual(copy.pastedAt, t0)
        XCTAssertNotEqual(copy.id, pasted.id, "the message's time matches no paste")
        XCTAssertNil(store.images(for: "t").first { $0.id == pasted.id }?.number)
    }

    func testAdoptTwiceChangesNothing() throws {
        let pasted = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0)
        let match = try agentFile("1.png", TestImages.data(gray: 0.2), modified: t0 + 1)
        let other = try agentFile("2.png", TestImages.data(gray: 0.7), modified: t0 + 500)
        for session in [nil, "s-1"] as [String?] {
            store.forget(tab: "t")
            _ = try store.save(TestImages.data(gray: 0.2), tab: "t", at: t0)
            let one = try XCTUnwrap(store.adopt(file: match, number: 1, tab: "t", session: session))
            let two = try XCTUnwrap(store.adopt(file: other, number: 2, tab: "t", session: session))
            let before = store.images(for: "t")
            XCTAssertEqual(before.count, 2)
            XCTAssertEqual(store.adopt(file: match, number: 1, tab: "t", session: session), one)
            XCTAssertEqual(store.adopt(file: other, number: 2, tab: "t", session: session), two)
            XCTAssertEqual(store.adopt(data: TestImages.data(gray: 0.7), number: 2, tab: "t", session: session), two)
            XCTAssertEqual(store.images(for: "t"), before)
        }
        XCTAssertFalse(exists(pasted.file), "the first round's folder went with forget")
    }

    func testAdoptWithoutASessionKnowsTheSamePictureAgain() throws {
        // The files said which session; a transcript's image block for the same number doesn't.
        let data = TestImages.data(gray: 0.6)
        let known = try XCTUnwrap(store.adopt(data: data, number: 4, tab: "t", session: "s-1"))
        XCTAssertEqual(store.adopt(data: data, number: 4, tab: "t"), known)
        XCTAssertEqual(store.images(for: "t").count, 1)
        // And the other way round the image learns its session.
        let loose = try XCTUnwrap(store.adopt(data: data, number: 5, tab: "u"))
        XCTAssertNil(loose.session)
        XCTAssertEqual(store.adopt(data: data, number: 5, tab: "u", session: "s-2")?.id, loose.id)
        XCTAssertEqual(store.images(for: "u").map(\.session), ["s-2"])
    }

    func testAdoptWithNoMatchKeepsACopy() throws {
        let data = TestImages.data(5, 7, gray: 0.8, type: .jpeg)
        let file = try agentFile("3.jpg", data, modified: t0)
        let copy = try XCTUnwrap(store.adopt(file: file, number: 3, tab: "t", session: "s-1"))
        XCTAssertEqual(copy.number, 3)
        XCTAssertEqual(copy.session, "s-1")
        XCTAssertEqual(copy.pixelSize, CGSize(width: 5, height: 7))
        XCTAssertEqual(copy.pastedAt, t0, "when the agent wrote it")
        XCTAssertTrue(copy.id.hasPrefix("a-1790000000000-"), copy.id)
        XCTAssertEqual(copy.file.deletingLastPathComponent().path, folder.appending(path: "t").path)
        XCTAssertEqual(copy.file.pathExtension, "jpeg")
        XCTAssertEqual(try Data(contentsOf: copy.file), data)
        XCTAssertEqual(try mode(copy.file), 0o600)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(store.image(tab: "t", number: 3), copy, "the copy outlives the agent's file")
        XCTAssertTrue(exists(copy.file))
    }

    func testAdoptRefusesWhatIsNoImageALinkOrTooLarge() throws {
        XCTAssertNil(store.adopt(data: Data("nope".utf8), number: 1, tab: "t"))
        XCTAssertNil(store.adopt(file: try agentFile("1.png", Data("nope".utf8), modified: t0), number: 1, tab: "t"))
        XCTAssertNil(store.adopt(file: root.appending(path: "agent/missing.png"), number: 1, tab: "t"))
        let real = try agentFile("real.png", TestImages.data(), modified: t0)
        let link = root.appending(path: "agent/2.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertNil(store.adopt(file: link, number: 2, tab: "t"), "never through a link")
        XCTAssertNil(store.adopt(file: real, number: -1, tab: "t"))
        let small = PastedImageStore(folder: folder, now: clock, limits: .init(bytes: 10))
        XCTAssertNil(small.adopt(file: real, number: 3, tab: "t"))
        XCTAssertNil(small.adopt(data: TestImages.data(), number: 3, tab: "t"))
        XCTAssertEqual(store.images(for: "t"), [])
    }

    func testEachSessionCountsItsOwnNumbers() throws {
        let old = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.1), number: 1, tab: "t", session: "s-old",
                                            written: t0))
        let new = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.9), number: 1, tab: "t", session: "s-new",
                                            written: t0 + 600))
        XCTAssertNotEqual(old.id, new.id)
        XCTAssertEqual(store.image(tab: "t", number: 1, session: "s-old"), old)
        XCTAssertEqual(store.image(tab: "t", number: 1, session: "s-new"), new)
        XCTAssertEqual(store.image(tab: "t", number: 1), new, "without a session, the newest")
        XCTAssertNil(store.image(tab: "t", number: 1, session: "s-other"))
        XCTAssertNil(store.image(tab: "t", number: 2, session: "s-new"))
    }

    // MARK: The cap

    func testPastTheCapTheAgentsOwnCopiesGoFirstAndTheUsersPastesNever() throws {
        XCTAssertEqual(PastedImageStore.Limits().perTab, 200)
        let small = PastedImageStore(folder: folder, now: clock, limits: .init(perTab: 3))
        let now = clock()
        let draft = try small.save(TestImages.data(gray: 0.1), tab: "t", at: now - 50)
        let sentCopy = try XCTUnwrap(small.adopt(data: TestImages.data(gray: 0.2), number: 1, tab: "t", written: now - 40))
        small.markSent([sentCopy])
        let copy = try XCTUnwrap(small.adopt(data: TestImages.data(gray: 0.3), number: 2, tab: "t", written: now - 30))
        // A new paste: the copy that was sent goes (the conversation still has it), never the waiting paste.
        let second = try small.save(TestImages.data(gray: 0.4), tab: "t", at: now - 20)
        XCTAssertEqual(small.images(for: "t").map(\.id), [draft.id, copy.id, second.id])
        XCTAssertFalse(exists(sentCopy.file), "its file went too")
        // Then the agent's other copy.
        let third = try small.save(TestImages.data(gray: 0.5), tab: "t", at: now - 10)
        XCTAssertEqual(small.images(for: "t").map(\.id), [draft.id, second.id, third.id])
        // Three pastes that weren't sent yet: nothing may go, so the new one isn't kept.
        XCTAssertThrowsError(try small.save(TestImages.data(gray: 0.6), tab: "t", at: now)) {
            XCTAssertEqual($0 as? PastedImageStore.SaveError, .full)
        }
        XCTAssertNil(small.adopt(data: TestImages.data(gray: 0.7), number: 9, tab: "t"), "nor a copy of the agent's")
        XCTAssertEqual(small.images(for: "t").map(\.id), [draft.id, second.id, third.id])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "t").path).count, 4,
                       "three images and the index: the refused ones left no file")
        // Once one of them was sent, it can make room.
        small.markSent([second])
        let fourth = try small.save(TestImages.data(gray: 0.8), tab: "t", at: now)
        XCTAssertEqual(small.images(for: "t").map(\.id), [draft.id, third.id, fourth.id])
    }

    func testWhatMayGoToMakeRoomAndInWhichOrder() throws {
        let now = Date()
        func image(_ id: String, sent: Bool, ago: TimeInterval) -> PastedImage {
            PastedImage(id: id, tab: "t", number: nil, session: nil, file: URL(fileURLWithPath: "/nowhere/\(id).png"),
                        pixelSize: CGSize(width: 4, height: 6), pastedAt: now - ago, sent: sent)
        }
        let day: TimeInterval = 24 * 3600
        let images = [
            image("p-1-draft", sent: false, ago: 60), image("p-2-chip", sent: true, ago: 50),
            image("p-3-abandoned", sent: false, ago: 8 * day), image("p-4-sent", sent: true, ago: 40),
            image("p-5-sentold", sent: true, ago: 2 * day), image("a-6-copy", sent: false, ago: 30),
            image("a-7-sent", sent: true, ago: 20), image("a-8-sentold", sent: true, ago: 3 * day),
            image("p-9-young", sent: false, ago: 6 * day),
        ]
        XCTAssertEqual(PastedImageStore.evictable(images, waiting: ["p-2-chip"], now: now).map(\.id), [
            "a-8-sentold", "a-7-sent",     // sent copies of the agent's files, oldest first
            "a-6-copy",                    // its other copies
            "p-5-sentold", "p-4-sent",     // sent pastes
            "p-3-abandoned",               // a paste never sent, older than a week
        ], "never one waiting in a message box, nor a paste not sent yet and younger than a week")
        XCTAssertEqual(PastedImageStore.orphanAge, 7 * day)
        XCTAssertEqual(PastedImageStore.evictable([], waiting: [], now: now), [])
    }

    // MARK: Removing

    func testRemoveForgetAndSweep() throws {
        let a1 = try store.save(TestImages.data(gray: 0.1), tab: "a", at: t0)
        let a2 = try store.save(TestImages.data(gray: 0.2), tab: "a", at: t0 + 1)
        let b = try store.save(TestImages.data(), tab: "b", at: t0)
        let c = try store.save(TestImages.data(), tab: "c", at: t0)
        try Data("x".utf8).write(to: folder.appending(path: "stray.txt"))

        store.remove(a1)
        XCTAssertEqual(store.images(for: "a"), [a2])
        XCTAssertFalse(exists(a1.file))

        store.forget(tab: "b")
        XCTAssertEqual(store.images(for: "b"), [])
        XCTAssertFalse(exists(folder.appending(path: "b")))
        XCTAssertTrue(exists(a2.file))
        store.forget(tab: "never-there")

        store.sweep(keeping: ["a", "gone-long-ago"])
        XCTAssertEqual(store.images(for: "c"), [])
        XCTAssertFalse(exists(c.file.deletingLastPathComponent()))
        XCTAssertEqual(store.images(for: "a"), [a2])
        XCTAssertTrue(exists(folder.appending(path: "stray.txt")), "only tabs' folders go")
        XCTAssertFalse(exists(b.file))

        store.sweep(keeping: [])
        XCTAssertEqual(store.images(for: "a"), [])
        // Over a folder that isn't there yet, nothing happens.
        PastedImageStore(folder: root.appending(path: "none")).sweep(keeping: [])
        XCTAssertFalse(exists(root.appending(path: "none")))
    }

    // MARK: Relaunch

    func testANewStoreOverTheFolderReadsTheSameImagesBack() throws {
        _ = try store.save(TestImages.data(gray: 0.1), tab: "t", at: t0)
        _ = try store.save(TestImages.data(9, 2, gray: 0.2), tab: "t", at: t0 + 2.5)
        store.adopt(data: TestImages.data(9, 2, gray: 0.2), number: 12, tab: "t", session: "s-1")
        store.adopt(data: TestImages.data(3, 3, gray: 0.3, type: .jpeg), number: 13, tab: "t", session: "s-1", written: t0 + 60)
        _ = try store.save(TestImages.data(), tab: "other", at: t0)
        let before = store.images(for: "t")
        XCTAssertEqual(before.map(\.number), [nil, 12, 13])

        let again = PastedImageStore(folder: folder, now: clock)
        XCTAssertEqual(again.images(for: "t"), before)
        XCTAssertEqual(again.image(tab: "t", number: 12, session: "s-1"), before[1])
        XCTAssertEqual(again.images(for: "other").count, 1)
    }

    func testAFolderWithoutItsIndexStillShowsItsImages() throws {
        let image = try store.save(TestImages.data(7, 5), tab: "t", at: t0)
        store.adopt(data: TestImages.data(7, 5), number: 2, tab: "t")
        let dir = folder.appending(path: "t")
        try FileManager.default.removeItem(at: dir.appending(path: "index.json"))
        // Not the store's: another file, a folder, a link to a picture elsewhere.
        try Data("x".utf8).write(to: dir.appending(path: "notes.txt"))
        try FileManager.default.createDirectory(at: dir.appending(path: "p-1-aa.png"), withIntermediateDirectories: true)
        let outside = try agentFile("o.png", TestImages.data(), modified: t0)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "p-2-bb.png"), withDestinationURL: outside)

        let again = PastedImageStore(folder: folder, now: clock).images(for: "t")
        XCTAssertEqual(again.map(\.id), [image.id])
        XCTAssertEqual(again.first?.pixelSize, CGSize(width: 7, height: 5), "measured again")
        XCTAssertNil(again.first?.number, "the number was only in the index")
    }

    // MARK: Claude Code's files

    /// A made-up folder of Claude Code's own image files for one session.
    private func claudeFolder(_ session: String) throws -> (files: ClaudeImageFiles, images: URL) {
        let base = root.appending(path: "claude-tmp")
        let images = base.appending(path: "-Users-me-app/\(session)/images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        return (ClaudeImageFiles(base: base), images)
    }

    private let session = "0e1673a1-c404-46fe-9252-e135a5c76bbb"

    func testRefreshClaudeTakesInEveryFileOfTheSession() async throws {
        let (files, images) = try claudeFolder(session)
        let pasted = try store.save(TestImages.data(gray: 0.3), tab: "t", at: t0)
        try TestImages.data(gray: 0.3).write(to: images.appending(path: "4.png"))
        try TestImages.data(gray: 0.6).write(to: images.appending(path: "6.png"))
        XCTAssertEqual(files.numbers(session: session), [4, 6])

        var taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 2)
        XCTAssertEqual(store.image(tab: "t", number: 4, session: session)?.id, pasted.id)
        XCTAssertEqual(store.images(for: "t").map(\.number), [4, 6])
        XCTAssertEqual(store.images(for: "t").map(\.session), [session, session])
        taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 0, "nothing new")
        taken = await store.refreshClaude(tab: "t", session: "not a session", files: files)
        XCTAssertEqual(taken, 0)

        // On a miss: at most once a second per tab, and never waited for.
        try TestImages.data(gray: 0.9).write(to: images.appending(path: "7.png"))
        store.refreshClaudeIfDue(tab: "t", session: session, now: t0, files: files)
        try await until { self.store.images(for: "t").count == 3 }
        try TestImages.data(gray: 0.95).write(to: images.appending(path: "8.png"))
        store.refreshClaudeIfDue(tab: "t", session: session, now: t0 + 0.5, files: files)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(store.images(for: "t").count, 3, "asked again within the second: not looked at")
        store.refreshClaudeIfDue(tab: "t", session: session, now: t0 + 1.5, files: files)
        try await until { self.store.images(for: "t").count == 4 }
        XCTAssertEqual(store.images(for: "t").compactMap(\.number), [4, 6, 7, 8])
    }

    /// Waits for something a background pass does, a few seconds at most.
    private func until(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    func testAPassTakesAFewFilesAndRemembersTheOnesItCannotUse() async throws {
        let (files, images) = try claudeFolder(session)
        XCTAssertEqual(PastedImageStore.perPass, 8)
        for n in 1...11 { try TestImages.data(gray: CGFloat(n) / 20).write(to: images.appending(path: "\(n).png")) }
        var taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 8, "a session with many images never holds the app up in one go")
        XCTAssertEqual(store.images(for: "t").compactMap(\.number).sorted(), Array(1...8))
        taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 3)

        // A file that is no picture: looked at once, then left alone for as long as it stays as it is.
        let valid = TestImages.data(gray: 0.99)
        let junk = Data(repeating: 0x41, count: valid.count)
        let file = images.appending(path: "20.png")
        try junk.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: file.path)
        taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 0)
        // The same size and time, now a real picture: were it read again it would be taken. It isn't.
        try valid.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: file.path)
        taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 0, "remembered by its path, size and time")
        // It changed: read again.
        try FileManager.default.setAttributes([.modificationDate: t0 + 5], ofItemAtPath: file.path)
        taken = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(taken, 1)
        XCTAssertNotNil(store.image(tab: "t", number: 20, session: session))
    }

    // MARK: Files from outside

    func testAFileReachedThroughALinkedFolderOrWithAnotherNameIsRefused() async throws {
        let (files, images) = try claudeFolder(session)
        // A real file in the session's folder is read.
        let real = images.appending(path: "1.png")
        try TestImages.data(gray: 0.1).write(to: real)
        XCTAssertNotNil(PastedImageStore.read(real, limit: 1 << 20, under: files.base))
        XCTAssertNil(PastedImageStore.read(real, limit: 1 << 20, under: root.appending(path: "elsewhere")),
                     "not under that folder at all")
        // A hard link: the file has another name somewhere, so it is not the agent's alone.
        let outside = root.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appending(path: "secret.png")
        try TestImages.data(gray: 0.5).write(to: secret)
        let hard = images.appending(path: "2.png")
        XCTAssertEqual(link(secret.path, hard.path), 0)
        XCTAssertNil(PastedImageStore.read(hard, limit: 1 << 20, under: files.base))
        XCTAssertNil(store.adopt(file: hard, number: 2, tab: "t", session: session, under: files.base))
        // Another session whose `images` folder is a link to somewhere else: its path lies under the base, the
        // file doesn't.
        let other = "509fafdb-8514-456b-99e3-897f78f0b562"
        let linked = files.base.appending(path: "-Users-me-app/\(other)")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try TestImages.data(gray: 0.7).write(to: outside.appending(path: "3.png"))
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "images"), withDestinationURL: outside)
        XCTAssertNil(PastedImageStore.read(linked.appending(path: "images/3.png"), limit: 1 << 20, under: files.base))
        let taken = await store.refreshClaude(tab: "u", session: other, files: files)
        XCTAssertEqual(taken, 0)
        XCTAssertEqual(store.images(for: "u"), [])
        // The one honest file is still taken.
        let honest = await store.refreshClaude(tab: "t", session: session, files: files)
        XCTAssertEqual(honest, 1)
        XCTAssertEqual(store.images(for: "t").map(\.number), [1])
    }

    func testAPictureWithTooManyPixelsIsNeverKeptOrShown() throws {
        let limits = PastedImageStore.Limits()
        XCTAssertEqual(limits.pixels, 64_000_000)
        XCTAssertEqual(limits.side, 16_384)
        XCTAssertTrue(limits.fits(CGSize(width: 8000, height: 8000)))
        XCTAssertFalse(limits.fits(CGSize(width: 8001, height: 8000)), "over 64 megapixels")
        XCTAssertFalse(limits.fits(CGSize(width: 16_385, height: 10)), "one side too long, however few pixels")
        XCTAssertTrue(limits.fits(CGSize(width: 16_384, height: 3906)))
        XCTAssertFalse(limits.fits(.zero))
        // Read from the header, in every way in: the clipboard, the agent's file, a conversation's bytes.
        let strict = PastedImageStore(folder: folder, now: clock, limits: .init(pixels: 20, side: 10))
        let large = TestImages.data(4, 6), long = TestImages.data(12, 1), fine = TestImages.data(4, 5)
        for data in [large, long, TestImages.data(4, 6, type: .tiff)] {
            XCTAssertThrowsError(try strict.save(data, tab: "t")) {
                XCTAssertEqual($0 as? PastedImageStore.SaveError, .notAnImage)
            }
            XCTAssertNil(strict.adopt(data: data, number: 1, tab: "t"))
            XCTAssertNil(strict.adopt(data: data, tab: "t"))
            XCTAssertNil(strict.adopt(file: try agentFile("1.png", data, modified: t0), number: 1, tab: "t"))
            XCTAssertNil(PastedImageStore.prepare(data, among: [], limits: strict.limits))
        }
        XCTAssertFalse(exists(folder), "nothing was written for any of them")
        XCTAssertNoThrow(try strict.save(fine, tab: "t"))
        // One kept before the limit was checked: dropped, with its file, when the tab's images are read.
        let old = try store.save(large, tab: "u")
        XCTAssertTrue(exists(old.file))
        XCTAssertEqual(PastedImageStore(folder: folder, now: clock, limits: .init(pixels: 20, side: 10)).images(for: "u"), [],
                       "no thumbnail, card, Quick Look or copy is ever handed it")
        XCTAssertFalse(exists(old.file))
    }

    func testFilesAndFoldersAreMadeWithTheirFinalModes() throws {
        // With no mask at all, anything made without its mode would be open to everyone.
        let mask = umask(0)
        defer { umask(mask) }
        let image = try store.save(TestImages.data(), tab: "t", at: t0)
        let copy = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.9), number: 1, tab: "t"))
        XCTAssertEqual(try mode(image.file), 0o600)
        XCTAssertEqual(try mode(copy.file), 0o600)
        XCTAssertEqual(try mode(folder.appending(path: "t/index.json")), 0o600)
        XCTAssertEqual(try mode(folder.appending(path: "t")), 0o700)
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "t").path).sorted(),
                       ["\(copy.id).png", "\(image.id).png", "index.json"].sorted(), "no temporary file is left behind")
    }

    func testAPasteNeverSentIsDeletedAfterAWeek() throws {
        let now = clock(), day: TimeInterval = 24 * 3600
        let orphan = try store.save(TestImages.data(gray: 0.1), tab: "t", at: now - 8 * day)
        let sent = try store.save(TestImages.data(gray: 0.2), tab: "t", at: now - 9 * day)
        store.markSent([sent])
        let young = try store.save(TestImages.data(gray: 0.3), tab: "t", at: now - 6 * day)
        let copy = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.4), tab: "t", at: now - 30 * day))
        XCTAssertEqual(store.images(for: "t").count, 4, "while the app runs nothing is taken away")
        // The next launch reads the tab's images: the abandoned draft goes, with its file.
        let relaunched = PastedImageStore(folder: folder, now: clock)
        XCTAssertEqual(Set(relaunched.images(for: "t").map(\.id)), [sent.id, young.id, copy.id])
        XCTAssertFalse(exists(orphan.file))
        XCTAssertTrue(exists(sent.file) && exists(young.file) && exists(copy.file))
        // The launch sweep reads every tab that stays, so a tab nobody opens loses its orphans too.
        let other = try store.save(TestImages.data(gray: 0.5), tab: "u", at: now - 8 * day)
        PastedImageStore(folder: folder, now: clock).sweep(keeping: ["t", "u"])
        XCTAssertFalse(exists(other.file))
        XCTAssertTrue(exists(folder.appending(path: "u")), "the tab's folder stays")
    }
}
