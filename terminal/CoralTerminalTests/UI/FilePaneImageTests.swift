import AppKit
import PDFKit
import XCTest
@testable import CoralTerminal

/// A picture opened on the right shows as a picture with its size; other non-text files say so instead of
/// drawing their bytes as text.
@MainActor
final class FilePaneImageTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    func testAPNGShowsAsAPictureWithItsSize() async throws {
        let path = dir.appendingPathComponent("shot.png").path
        try png(width: 30, height: 64).write(to: URL(filePath: path))
        let doc = FileDoc(path: path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertEqual(doc.state, .loaded)
        XCTAssertNotNil(doc.image)
        XCTAssertEqual(doc.pixelSize, CGSize(width: 30, height: 64))
        XCTAssertFalse(doc.canEdit)
        XCTAssertEqual(doc.lines.count, 0, "no bytes drawn as text")
        let count = FileSource.tree(doc).node("@count")
        XCTAssertEqual(count?.value, .note(text: "30 × 64", style: .small, numeric: true))
    }

    func testAPictureThatDoesNotDecodeSaysSo() async throws {
        let path = dir.appendingPathComponent("broken.png").path
        try Data("not a picture".utf8).write(to: URL(filePath: path))
        let doc = FileDoc(path: path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertEqual(doc.state, .loaded)
        XCTAssertNil(doc.image)
        XCTAssertTrue(doc.binary)
    }

    func testABinaryFileIsNotDrawnAsText() async throws {
        let path = dir.appendingPathComponent("archive.bin").path
        try Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x41]).write(to: URL(filePath: path))
        let doc = FileDoc(path: path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertEqual(doc.state, .loaded)
        XCTAssertTrue(doc.binary)
        XCTAssertFalse(doc.canEdit)
        XCTAssertEqual(doc.fileSize, 7)
        XCTAssertFalse(doc.opensInOwnApp, "an unknown binary is only revealed, never run")
    }

    func testAPDFShowsWithItsPagesWithoutReadingItAsText() async throws {
        let path = dir.appendingPathComponent("report.pdf").path
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        pdf.insert(PDFPage(), at: 1)
        XCTAssertTrue(pdf.write(toFile: path))
        let doc = FileDoc(path: path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertEqual(doc.state, .loaded)
        XCTAssertTrue(doc.binary)
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue(doc.opensInOwnApp)
        XCTAssertFalse(doc.canEdit)
        XCTAssertEqual(doc.lines.count, 0)
        XCTAssertTrue(doc.kindLine.hasSuffix("2 pages"), doc.kindLine)
    }

    func testTypeScriptIsTextNotVideo() {
        XCTAssertFalse(FileDoc.isPreviewType("/x/app.ts"))
        XCTAssertFalse(FileDoc.isPreviewType("/x/app.mts"))
        XCTAssertTrue(FileDoc.isPreviewType("/x/clip.mp4"))
    }

    func testTextStillShowsAsText() async throws {
        let path = dir.appendingPathComponent("notes.txt").path
        try Data("one\ntwo\n".utf8).write(to: URL(filePath: path))
        let doc = FileDoc(path: path, agentName: "Claude 1")
        await doc.refresh()
        XCTAssertFalse(doc.binary)
        XCTAssertNil(doc.image)
        XCTAssertTrue(doc.canEdit)
        XCTAssertEqual(doc.text, "one\ntwo\n")
    }
}
