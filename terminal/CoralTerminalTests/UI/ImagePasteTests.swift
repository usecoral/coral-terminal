import AppKit
import XCTest
@testable import CoralTerminal

/// ⌘V with an image (T5.7): which clipboards count as "an image alone", and how the saved file's path is written.
/// A made-up clipboard stands in: the real one is never read or written.
final class ImagePasteTests: XCTestCase {
    private struct Clipboard: PasteClipboard {
        var items: [NSPasteboard.PasteboardType: Data] = [:]
        /// Types the clipboard lists but hands no data for.
        var empty: [NSPasteboard.PasteboardType] = []

        var types: [NSPasteboard.PasteboardType]? { Array(items.keys) + empty }
        func string(forType type: NSPasteboard.PasteboardType) -> String? {
            items[type].flatMap { String(data: $0, encoding: .utf8) }
        }
        func data(forType type: NSPasteboard.PasteboardType) -> Data? { items[type] }
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 1])
    private let tiff = Data([0x4D, 0x4D, 0x00, 0x2A, 2])

    // MARK: What the clipboard holds

    func testAnImageAloneIsAnImagePaste() {
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.png: png])), png)
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.tiff: tiff])), tiff)
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.tiff: tiff, .png: png])), png, "the PNG when both are there")
        // A browser's Copy Image: the picture with its page's HTML, and no plain text.
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.png: png, .html: Data("<img>".utf8)])), png)
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.png: png, .string: Data()])), png, "empty text is no text")
    }

    func testTextOrAFilePastesAsEver() {
        let text = Data("ls -la".utf8)
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.string: text])))
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.string: text, .png: png, .tiff: tiff])))
        // A file copied in Finder: its URL, its name as text, its icon as the image.
        let url = Data("file:///Users/me/shot.png".utf8)
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.fileURL: url, .tiff: tiff])))
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.fileURL: url, .string: Data("shot.png".utf8), .tiff: tiff])))
        let names = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [names: Data("x".utf8), .png: png])))
    }

    func testNoImageIsNoImagePaste() {
        XCTAssertNil(ImagePaste.image(on: Clipboard()))
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.pdf: Data([1])])))
        XCTAssertNil(ImagePaste.image(on: Clipboard(items: [.png: Data()])))
        XCTAssertNil(ImagePaste.image(on: Clipboard(empty: [.png, .tiff])), "listed, but nothing behind it")
        XCTAssertEqual(ImagePaste.image(on: Clipboard(items: [.tiff: tiff], empty: [.png])), tiff)
    }

    // MARK: The text that goes in

    func testTheSavedFilesEscapedPathIsWhatGetsPasted() {
        var saved: [Data] = []
        let file = URL(fileURLWithPath: "/Users/me/Library/Application Support/Coral Terminal/Images/tab-1/p-1-ab.png")
        let text = ImagePaste.text(on: Clipboard(items: [.png: png])) { data in
            saved.append(data)
            return file
        }
        XCTAssertEqual(text, #"/Users/me/Library/Application\ Support/Coral\ Terminal/Images/tab-1/p-1-ab.png"#)
        XCTAssertEqual(saved, [png])
    }

    func testAFailedSaveOrNoImagePastesNothingOfItsOwn() {
        struct Full: Error {}
        XCTAssertNil(ImagePaste.text(on: Clipboard(items: [.png: png])) { _ in throw Full() })
        var asked = false
        XCTAssertNil(ImagePaste.text(on: Clipboard(items: [.string: Data("hi".utf8), .png: png])) { _ in
            asked = true
            return URL(fileURLWithPath: "/x.png")
        })
        XCTAssertFalse(asked, "text on the clipboard: nothing is saved")
        // A path no backslash makes safe: a line break would run what follows it, an escape could end the paste.
        for path in ["/tmp/a\nrm -rf x/p.png", "/tmp/a\u{1B}[201~/p.png", "/tmp/a\r/p.png", "/tmp/a\u{85}/p.png"] {
            XCTAssertNil(ImagePaste.text(on: Clipboard(items: [.png: png])) { _ in URL(fileURLWithPath: path) }, path)
        }
    }

    // MARK: Escaping

    func testEscapesEveryCharacterAShellReads() {
        let cases: [(String, String)] = [
            ("a b", #"a\ b"#), (#"a\b"#, #"a\\b"#), ("a'b", #"a\'b"#), (#"a"b"#, #"a\"b"#), ("a(b)", #"a\(b\)"#),
            ("a&b", #"a\&b"#), ("a;b", #"a\;b"#), ("a$b", #"a\$b"#), ("a`b", #"a\`b"#), ("a!b", #"a\!b"#),
            ("a*b", #"a\*b"#), ("a?b", #"a\?b"#), ("a<b>", #"a\<b\>"#), ("a|b", #"a\|b"#), ("a#b", ##"a\#b"##),
            ("~a", #"\~a"#), ("a[b]", #"a\[b\]"#), ("a{b}", #"a\{b\}"#), ("a^b", #"a\^b"#), ("a\tb", "a\\\tb"),
        ]
        for (path, escaped) in cases { XCTAssertEqual(ImagePaste.escaped(path), escaped, path) }
    }

    func testLeavesPlainPathsAndNonASCIIAlone() {
        let plain = "/Users/me/Images/0E1673A1-c404_x/p-1790000000000-9f8e7d6c.png"
        XCTAssertEqual(ImagePaste.escaped(plain), plain)
        XCTAssertEqual(ImagePaste.escaped("/a+b,c:d@e%f=g"), "/a+b,c:d@e%f=g")
        XCTAssertEqual(ImagePaste.escaped("/Users/ליאור/תמונות/צילום מסך.png"), #"/Users/ליאור/תמונות/צילום\ מסך.png"#)
        XCTAssertEqual(ImagePaste.escaped("/tmp/日本語/🙂 é.png"), #"/tmp/日本語/🙂\ é.png"#)
        XCTAssertEqual(ImagePaste.escaped(""), "")
    }
}
