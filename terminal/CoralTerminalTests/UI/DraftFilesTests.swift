import AppKit
import XCTest
@testable import CoralTerminal

/// Files in Chat's box: a dropped PDF is a chip, its path goes with the message, and one that comes back is a chip again.
@MainActor
final class DraftFilesTests: XCTestCase {
    private let pdf = URL(fileURLWithPath: "/Users/me/Downloads/my spec.pdf")
    private let notes = URL(fileURLWithPath: "/Users/me/notes.txt")

    func testEachFileOncePerTab() {
        let drafts = DraftFiles()
        XCTAssertEqual(drafts.add([pdf, notes, pdf], tab: "t").added, 2)
        XCTAssertEqual(drafts.add([pdf], tab: "t").added, 0)
        XCTAssertEqual(drafts.files(for: "t").map(\.name), ["my spec.pdf", "notes.txt"])
        XCTAssertEqual(drafts.files(for: "u"), [])
        XCTAssertEqual(drafts.removeLast(tab: "t")?.file, notes)
        drafts.remove(drafts.files(for: "t")[0], tab: "t")
        XCTAssertEqual(drafts.files(for: "t"), [])
        XCTAssertNil(drafts.removeLast(tab: "t"))
    }

    func testRefusesTooManyAndNamesWithALineBreak() {
        let drafts = DraftFiles()
        XCTAssertEqual(drafts.add([URL(fileURLWithPath: "/a/bad\nname.pdf")], tab: "t").refused, .name)
        let many = (0...StartFiles.limit).map { URL(fileURLWithPath: "/a/\($0).pdf") }
        let result = drafts.add(many, tab: "t")
        XCTAssertEqual(result.added, StartFiles.limit)
        XCTAssertEqual(result.refused, .limit)
    }

    func testACommandTakesNoFiles() {
        let drafts = DraftFiles()
        drafts.add([pdf], tab: "t")
        XCTAssertEqual(drafts.riding(with: " !ls", tab: "t"), [])
        XCTAssertEqual(drafts.riding(with: "/compact", tab: "t"), [])
        XCTAssertEqual(drafts.riding(with: "/clear now", tab: "t"), [])
        XCTAssertEqual(drafts.riding(with: "/my-skill", tab: "t").count, 1)
        XCTAssertEqual(drafts.riding(with: "Read this!", tab: "t").count, 1)
        XCTAssertEqual(drafts.riding(with: "", tab: "t").count, 1)
    }

    func testAMessageThatComesBackIsWordsAndChips() {
        let drafts = DraftFiles()
        let sent = StartFiles.task("Read it\n\nthen sum up", paths: [pdf.path])
        let behind = StartFiles.task("", paths: [notes.path])
        XCTAssertEqual(drafts.takeBack(sent + "\n\n" + behind + "\n\nlast", tab: "t"), "Read it\n\nthen sum up\n\nlast")
        XCTAssertEqual(drafts.files(for: "t").map(\.file.path), [pdf.path, notes.path])
        XCTAssertEqual(drafts.takeBack("Attached:\nsee below", tab: "t"), "Attached:\nsee below", "only paths are files")
        XCTAssertEqual(StartFiles.split(StartFiles.task("Read it\n", paths: [pdf.path])).paths, [pdf.path], "a line break at the end")
    }

    func testDroppedFileGoesToTheBoxNotIntoItsText() {
        let board = NSPasteboard(name: .init("DraftFilesTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([pdf as NSURL])
        XCTAssertEqual(ComposerTextView.fileURLs(on: board).map(\.path), [pdf.path])
    }
}
