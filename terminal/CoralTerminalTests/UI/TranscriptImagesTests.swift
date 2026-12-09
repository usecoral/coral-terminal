import CoralKit
import XCTest
@testable import CoralTerminal

/// The images under a sent message (T5.7): which picture each of a conversation's images is, when its bytes are
/// read, and that reading the same conversation again stores nothing twice. Over a temp folder; the "session
/// file" is the test's own closure.
@MainActor
final class TranscriptImagesTests: XCTestCase {
    /// What stands in for the session files: bytes by line offset, and how often each was read.
    private final class Files: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: [UInt64: Data] = [:]
        private var counts: [UInt64: Int] = [:]

        func put(_ data: Data?, at offset: UInt64) { lock.withLock { bytes[offset] = data } }
        func reads(at offset: UInt64) -> Int { lock.withLock { counts[offset] ?? 0 } }
        var allReads: Int { lock.withLock { counts.values.reduce(0, +) } }

        func read(_ image: ConversationImage) -> Data? {
            lock.withLock {
                counts[image.offset, default: 0] += 1
                return bytes[image.offset]
            }
        }
    }

    private var root: URL!
    private var store: PastedImageStore!
    private var ui: WorkspaceUI!
    private var files: Files!
    private var images: TranscriptImages!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let running = "0e1673a1-c404-46fe-9252-e135a5c76bbb"
    private let earlier = "509fafdb-8514-456b-99e3-897f78f0b562"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "TranscriptImagesTests-\(UUID().uuidString)")
        store = PastedImageStore(folder: root.appending(path: "Images"))
        ui = WorkspaceUI(defaults: UserDefaults(suiteName: "TranscriptImagesTests-\(UUID().uuidString)")!, images: store)
        files = Files()
        images = TranscriptImages()
        images.read = { [files] in files!.read($0) }
        SampleImages.State.shared.tabs = []
    }

    override func tearDownWithError() throws {
        SampleImages.State.shared.tabs = []
        try? FileManager.default.removeItem(at: root)
    }

    /// A reader of conversations as a window has one; a second one is the app after a relaunch.
    private func model() -> TranscriptImages {
        let model = TranscriptImages()
        model.read = { [files] in files!.read($0) }
        return model
    }

    private func claudeFile(_ session: String) -> String { "/Users/me/.claude/projects/-Users-me-app/\(session).jsonl" }
    private let codexFile = "/Users/me/.codex/sessions/2026/11/13/rollout-2026-11-13T09-38-00-0e1673a1-c404-46fe-9252-e135a5c76bbb.jsonl"

    /// One image of a message: `offset` tells the messages apart, as their lines' places in the file do.
    private func image(in file: String, at offset: UInt64, index: Int = 0, number: Int?) -> ConversationImage {
        ConversationImage(file: file, offset: offset, length: 100, index: index, number: number, mediaType: "image/png")
    }

    private func picture(_ shown: TranscriptImages.Shown) -> PastedImage? {
        if case .image(let picture) = shown { picture } else { nil }
    }

    // MARK: By number

    func testAnImageTheTabAlreadyHasIsNeverRead() async throws {
        ui.claudeSession = { [running] in $0 == "t" ? running : nil }
        let seven = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.7), number: 7, tab: "t", session: running))
        let asked = image(in: claudeFile(running), at: 10, number: 7)
        XCTAssertEqual(images.shown(asked, in: "t", ui: ui), .image(seven))
        // Asking to load it reads nothing either.
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        XCTAssertEqual(files.allReads, 0)
        XCTAssertEqual(store.images(for: "t"), [seven])
    }

    func testANumberCountsOnlyInTheSessionTheTabRuns() async throws {
        ui.claudeSession = { [running] in $0 == "t" ? running : nil }
        let mine = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.7), number: 7, tab: "t", session: running))
        // The Chat shows another session's file ("Open session file…"): its image 7 is another picture.
        let asked = image(in: claudeFile(earlier), at: 10, number: 7)
        XCTAssertEqual(images.shown(asked, in: "t", ui: ui), .loading, "never the running session's image 7")
        files.put(TestImages.data(gray: 0.2), at: 10)
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        let theirs = try XCTUnwrap(picture(images.shown(asked, in: "t", ui: ui)))
        XCTAssertNotEqual(theirs.id, mine.id)
        XCTAssertEqual(theirs.number, 7)
        XCTAssertEqual(theirs.session, earlier, "kept under the session that counted it")
        XCTAssertEqual(theirs.pastedAt, t0, "filed under its message's time")
        XCTAssertEqual(ui.pastedImage(number: 7, in: "t"), mine, "the terminal's [Image #7] is still the running session's")
        // A file that is no Claude Code session's names no session.
        XCTAssertNil(TranscriptImages.session(ofFile: codexFile))
        XCTAssertEqual(TranscriptImages.session(ofFile: claudeFile(running)), running)
        XCTAssertNil(TranscriptImages.session(ofFile: "/tmp/../etc/passwd"))
    }

    func testAClaudeImageTheTabLacksIsReadOnceAndKeptUnderItsNumber() async throws {
        ui.claudeSession = { [running] in $0 == "t" ? running : nil }
        let asked = image(in: claudeFile(running), at: 10, number: 3)
        XCTAssertEqual(images.shown(asked, in: "t", ui: ui), .loading)
        XCTAssertEqual(files.allReads, 0, "showing reads nothing")
        files.put(TestImages.data(5, 7, gray: 0.3), at: 10)
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        let kept = try XCTUnwrap(picture(images.shown(asked, in: "t", ui: ui)))
        XCTAssertEqual(kept.number, 3)
        XCTAssertEqual(kept.session, running)
        XCTAssertEqual(kept.pixelSize, CGSize(width: 5, height: 7))
        XCTAssertEqual(ui.pastedImage(number: 3, in: "t"), kept, "the terminal's placeholder finds it now too")
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        XCTAssertEqual(files.reads(at: 10), 1)
        // After a relaunch the number answers at once.
        XCTAssertEqual(model().shown(asked, in: "t", ui: ui), .image(kept))
        XCTAssertEqual(store.images(for: "t").count, 1)
    }

    // MARK: By bytes

    func testCodexNumbersStartOverSoItsPicturesAreKeptByTheirBytes() async throws {
        // Two messages, each with its own "[Image #1]".
        let first = image(in: codexFile, at: 10, number: 1), second = image(in: codexFile, at: 20, number: 1)
        files.put(TestImages.data(gray: 0.1), at: 10)
        files.put(TestImages.data(gray: 0.2), at: 20)
        XCTAssertEqual(images.shown(first, in: "t", ui: ui), .loading)
        await images.load(first, sentAt: t0, in: "t", ui: ui)
        await images.load(second, sentAt: t0 + 60, in: "t", ui: ui)
        let one = try XCTUnwrap(picture(images.shown(first, in: "t", ui: ui)))
        let two = try XCTUnwrap(picture(images.shown(second, in: "t", ui: ui)))
        XCTAssertNotEqual(one.id, two.id, "each message shows its own picture")
        XCTAssertEqual([one.number, two.number], [1, 1], "named as its message names it")
        XCTAssertEqual(store.images(for: "t").map(\.number), [nil, nil], "the store keeps no number that names two")
        XCTAssertEqual(store.images(for: "t").map(\.pastedAt), [t0, t0 + 60])
        XCTAssertNil(ui.pastedImage(number: 1, in: "t"), "and the terminal shows no card for it")
    }

    func testReadingTheSameConversationAgainStoresNothingTwice() async throws {
        // Codex Desktop: no number at all.
        let asked = image(in: codexFile, at: 10, number: nil)
        files.put(TestImages.data(gray: 0.4), at: 10)
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        let kept = try XCTUnwrap(picture(images.shown(asked, in: "t", ui: ui)))
        XCTAssertNil(kept.number)
        XCTAssertEqual(store.sentImages(for: "t").map(\.id), [kept.id], "it is in a sent message, so the inspector lists it")
        // The same window shows it again without a read.
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        XCTAssertEqual(files.reads(at: 10), 1)
        // A relaunch: the store kept which message the picture is, so it shows at once and nothing is read.
        let again = model()
        XCTAssertEqual(picture(again.shown(asked, in: "t", ui: ui))?.id, kept.id)
        await again.load(asked, sentAt: t0, in: "t", ui: ui)
        XCTAssertEqual(files.reads(at: 10), 1)
        XCTAssertEqual(store.images(for: "t").count, 1)
        XCTAssertEqual(TranscriptImages.message(asked).count, 16, "a short key, never the file's path")
        XCTAssertNotEqual(TranscriptImages.message(asked), TranscriptImages.message(image(in: codexFile, at: 20, number: nil)))
        // Another tab reading the same file keeps its own copy: a tab's images go with the tab.
        await images.load(asked, sentAt: t0, in: "u", ui: ui)
        XCTAssertEqual(store.images(for: "u").count, 1)
        XCTAssertEqual(store.images(for: "t").count, 1)
    }

    func testAskedTwiceAtOnceItIsReadOnce() async throws {
        let asked = image(in: codexFile, at: 10, number: nil)
        files.put(TestImages.data(gray: 0.4), at: 10)
        let (model, window, at) = (images!, ui!, t0)
        let a = Task { @MainActor in await model.load(asked, sentAt: at, in: "t", ui: window) }
        let b = Task { @MainActor in await model.load(asked, sentAt: at, in: "t", ui: window) }
        await a.value
        await b.value
        XCTAssertEqual(files.reads(at: 10), 1)
        XCTAssertNotNil(picture(images.shown(asked, in: "t", ui: ui)))
    }

    func testManyAreReadAFewAtATimeAndAllArrive() async throws {
        let asked = (0..<9).map { image(in: codexFile, at: UInt64($0 * 10), number: nil) }
        for (i, image) in asked.enumerated() { files.put(TestImages.data(gray: CGFloat(i + 1) / 12), at: image.offset) }
        let (model, window, at) = (images!, ui!, t0)
        let loads = asked.map { image in
            Task { @MainActor in await model.load(image, sentAt: at, in: "t", ui: window) }
        }
        for load in loads { await load.value }
        XCTAssertEqual(asked.compactMap { picture(images.shown($0, in: "t", ui: ui))?.id }.count, 9)
        XCTAssertEqual(store.images(for: "t").count, 9)
        XCTAssertEqual(files.allReads, 9)
    }

    // MARK: Gone

    func testWhatCannotBeReadOrIsNoPictureShowsNothingAndKeepsItsText() async throws {
        let missing = image(in: codexFile, at: 10, number: 1)
        let junk = image(in: codexFile, at: 10, index: 1, number: 2)
        let fine = image(in: codexFile, at: 30, number: 3)
        files.put(TestImages.data(gray: 0.5), at: 30)
        var entry = ConversationEntry(id: "p", kind: .prompt, at: t0, text: "[Image #1] [Image #2] [Image #3] match these")
        entry.images = [missing, junk, fine]
        let chat = ChatImages(ui: ui, tab: "t")
        ui.chats.transcriptImages.read = { [files] in files!.read($0) }
        XCTAssertEqual(chat.text(of: entry), "match these", "while they load their places are held, not their text")
        await chat.load(missing, sentAt: t0)
        XCTAssertEqual(chat.shown(missing), .gone)
        files.put(Data("not a picture".utf8), at: 10)
        await chat.load(junk, sentAt: t0)
        XCTAssertEqual(chat.shown(junk), .gone)
        await chat.load(fine, sentAt: t0)
        XCTAssertNotNil(picture(chat.shown(fine)))
        XCTAssertEqual(chat.text(of: entry), "[Image #1] [Image #2] match these")
        XCTAssertEqual(PromptImages.pictures(entry.images.map { chat.shown($0) }).map(\.number), [3],
                       "Quick Look moves among the ones that show")
        // Gone is not asked again on every draw.
        let before = files.allReads
        await chat.load(missing, sentAt: t0)
        XCTAssertEqual(files.allReads, before)
        XCTAssertEqual(store.images(for: "t").count, 1)
        // A message without images is its text.
        XCTAssertEqual(chat.text(of: ConversationEntry(id: "q", kind: .prompt, at: t0, text: "see [Image #9]")), "see [Image #9]")
    }

    func testAKeptPictureThatWasDeletedIsReadAgain() async throws {
        let asked = image(in: codexFile, at: 10, number: nil)
        files.put(TestImages.data(gray: 0.4), at: 10)
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        let kept = try XCTUnwrap(picture(images.shown(asked, in: "t", ui: ui)))
        store.remove(kept)
        XCTAssertEqual(images.shown(asked, in: "t", ui: ui), .loading)
        await images.load(asked, sentAt: t0, in: "t", ui: ui)
        XCTAssertNotNil(picture(images.shown(asked, in: "t", ui: ui)))
        XCTAssertEqual(files.reads(at: 10), 2)
    }

    // MARK: Layout

    func testTheRowsEndAtTheRightEdge() {
        // Two rows of thumbnails, three and one, laid out from the left in 240 pt.
        let frames = [CGRect(x: 0, y: 0, width: 72, height: 96), CGRect(x: 78, y: 0, width: 72, height: 96),
                      CGRect(x: 156, y: 0, width: 72, height: 96), CGRect(x: 0, y: 102, width: 72, height: 96)]
        let moved = ChipFlow.endingAt(240, frames)
        XCTAssertEqual(moved.map(\.minX), [12, 90, 168, 168])
        XCTAssertEqual(moved.map(\.minY), frames.map(\.minY))
        XCTAssertEqual(moved.prefix(3).map(\.maxX).max(), 240)
        XCTAssertEqual(ChipFlow.endingAt(240, []), [])
        XCTAssertEqual(PromptImages.thumb, CGSize(width: 72, height: 96))
        XCTAssertEqual(PromptImages.gap, 6)
    }
}
