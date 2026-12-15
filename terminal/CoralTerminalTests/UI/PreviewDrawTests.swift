import AppKit
import AVFoundation
import WebKit
import XCTest
@testable import CoralTerminal

/// T5.21 phase 5: Draw on a mark (Figma LP5) and Record and Instant replay (LP6).
@MainActor
final class PreviewDrawTests: XCTestCase {
    private let url = URL(string: "http://localhost:3000/checkout")!

    private func mark(rect: CGRect = CGRect(x: 23, y: 401, width: 258, height: 55), scroll: CGPoint = CGPoint(x: 0, y: 300)) -> PreviewMark {
        PreviewMark(id: UUID(), number: 1, kind: .element, rect: rect, page: rect.offsetBy(dx: scroll.x, dy: scroll.y),
                    role: "button", text: "Pay $49", selector: "button.pay")
    }

    // MARK: Draw on a mark

    func testMappingRoundTripsThroughZoomScrollAndInset() {
        let mapping = PreviewDrawMapping(zoom: 0.5, x: 40, mark: mark())
        let page = CGPoint(x: 200, y: 750)
        let pane = page.applying(mapping.toPane)
        // (200 - 0) * 0.5 + 40, (750 - 300) * 0.5.
        XCTAssertEqual(pane.x, 140, accuracy: 0.001)
        XCTAssertEqual(pane.y, 225, accuracy: 0.001)
        let back = pane.applying(mapping.toPage)
        XCTAssertEqual(back.x, page.x, accuracy: 0.001)
        XCTAssertEqual(back.y, page.y, accuracy: 0.001)
    }

    func testShapesMoveAndScaleWhole() {
        let move = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 10, ty: -4)
        XCTAssertEqual(ScreenshotShape.Kind.rectangle(CGRect(x: 1, y: 2, width: 3, height: 4)).applying(move),
                       .rectangle(CGRect(x: 12, y: 0, width: 6, height: 8)))
        XCTAssertEqual(ScreenshotShape.Kind.arrow(from: .zero, to: CGPoint(x: 5, y: 5)).applying(move),
                       .arrow(from: CGPoint(x: 10, y: -4), to: CGPoint(x: 20, y: 6)))
        XCTAssertEqual(ScreenshotShape.Kind.pen([CGPoint(x: 1, y: 1)]).applying(move), .pen([CGPoint(x: 12, y: -2)]))
        XCTAssertEqual(ScreenshotShape.Kind.text(at: CGPoint(x: 3, y: 3), "hi").applying(move), .text(at: CGPoint(x: 16, y: 2), "hi"))
    }

    func testBoundsCoverEachShape() {
        let arrow = ScreenshotShape.Kind.arrow(from: CGPoint(x: 160, y: 440), to: CGPoint(x: 576, y: 440)).bounds
        XCTAssertTrue(arrow.contains(CGPoint(x: 160, y: 440)) && arrow.contains(CGPoint(x: 576, y: 440)))
        let pen = ScreenshotShape.Kind.pen([CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 30)]).bounds
        XCTAssertTrue(pen.contains(CGPoint(x: 50, y: 30)))
        XCTAssertEqual(ScreenshotShape.Kind.pen([]).bounds, .null)
        XCTAssertGreaterThan(ScreenshotShape.Kind.text(at: .zero, "this wide").bounds.width, 60)
    }

    func testMessageSaysWhereTheDrawingIsInPagePixels() {
        var pay = mark()
        pay.image = Data([1])
        pay.drawnIn = true
        pay.note = "As wide as the card fields."
        pay.drawings = [ScreenshotShape(kind: .arrow(from: CGPoint(x: 160, y: 740.4), to: CGPoint(x: 576, y: 740))),
                        ScreenshotShape(kind: .text(at: CGPoint(x: 338, y: 710), "this \"wide\""))]
        let text = PreviewMarkMessage.text([pay], url: url)
        XCTAssertTrue(text.contains("""
            Drawn on it (page pixels from the top left, also drawn into its picture): an arrow from 160, 740 to 576, 740; \
            the words "this 'wide'" at 338, 710.
            """), text)
        XCTAssertTrue(text.hasSuffix("As wide as the card fields."))
    }

    func testAPictureWithoutTheDrawingDoesntClaimIt() {
        var pay = mark()
        pay.image = Data([1])
        pay.drawings = [ScreenshotShape(kind: .circle(CGRect(x: 1, y: 2, width: 3, height: 4)))]
        let text = PreviewMarkMessage.text([pay], url: url)
        XCTAssertTrue(text.contains("Drawn on it (page pixels from the top left): a circle in 1, 2, 3 × 4."), text)
    }

    func testScrollFromThePageIsChecked() {
        XCTAssertEqual(PreviewModel.scrollPoint([10, 300]), CGPoint(x: 10, y: 300))
        XCTAssertNil(PreviewModel.scrollPoint([.nan, 0]))
        XCTAssertNil(PreviewModel.scrollPoint([0, 1e12]))
        XCTAssertNil(PreviewModel.scrollPoint([1]))
        XCTAssertNil(PreviewModel.scrollPoint(nil))
    }

    func testMappingUsesTheScrollNowWhenKnown() {
        let mapping = PreviewDrawMapping(zoom: 1, x: 0, mark: mark(), scroll: CGPoint(x: 0, y: 600))
        XCTAssertEqual(CGPoint(x: 10, y: 20).applying(mapping.toPage).y, 620, accuracy: 0.001)
    }

    func testClipErrorsOutliveAPageLoad() {
        let model = PreviewModel(url: url, projectID: nil)
        model.log.add([#"{"t":"con","level":"error","text":"before the redirect"}"#], drawerOpen: true)
        model.log.clear()
        let now = Date()
        let clip = PreviewClip(file: URL(fileURLWithPath: "/tmp/x.mp4"), from: now.addingTimeInterval(-5), to: now.addingTimeInterval(1),
                               keyFrames: [], pages: 2, replay: false)
        XCTAssertEqual(model.logged(during: clip).lines.map(\.text), ["before the redirect"])
    }

    func testMessageSaysTheWidthThePageWasLaidOutAt() {
        let parsed = PreviewMark.parse(["kind": "area", "x": 1.0, "y": 2.0, "w": 30.0, "h": 40.0, "vw": 390.0, "vh": 844.0], number: 1)
        XCTAssertEqual(parsed?.viewport, CGSize(width: 390, height: 844))
        XCTAssertTrue(PreviewMarkMessage.text([parsed!], url: url).hasPrefix("Marked on the preview of localhost:3000/checkout at a 390 × 844 viewport ("))
        XCTAssertNil(PreviewMark.parse(["kind": "area", "x": 1.0, "y": 2.0, "w": 30.0, "h": 40.0, "vw": Double.nan, "vh": 844.0], number: 1)?.viewport)
    }

    func testShapesAreHitOnTheirLineNotInside() {
        let box = ScreenshotShape.Kind.rectangle(CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertTrue(box.hit(CGPoint(x: 2, y: 50), slop: 8))
        XCTAssertFalse(box.hit(CGPoint(x: 50, y: 50), slop: 8))
        let ring = ScreenshotShape.Kind.circle(CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertTrue(ring.hit(CGPoint(x: 100, y: 3), slop: 8))
        XCTAssertFalse(ring.hit(CGPoint(x: 100, y: 50), slop: 8))
        let arrow = ScreenshotShape.Kind.arrow(from: .zero, to: CGPoint(x: 100, y: 0))
        XCTAssertTrue(arrow.hit(CGPoint(x: 50, y: 5), slop: 8))
        XCTAssertFalse(arrow.hit(CGPoint(x: 150, y: 0), slop: 8))
        XCTAssertTrue(ScreenshotShape.Kind.text(at: .zero, "vxccxv").hit(CGPoint(x: 20, y: 10), slop: 8))
    }

    func testDraggingKeepsTheShapesOrder() {
        let model = PreviewModel(url: url, projectID: nil)
        var draft = mark()
        draft.drawings = [ScreenshotShape(kind: .circle(CGRect(x: 0, y: 0, width: 10, height: 10))),
                          ScreenshotShape(kind: .arrow(from: .zero, to: CGPoint(x: 5, y: 5)))]
        model.setMarksForTesting([draft])
        model.moveDrawing(0, of: draft.id, to: .circle(CGRect(x: 40, y: 0, width: 10, height: 10)))
        XCTAssertEqual(model.marks[0].drawings.map(\.kind), [.circle(CGRect(x: 40, y: 0, width: 10, height: 10)),
                                                              .arrow(from: .zero, to: CGPoint(x: 5, y: 5))])
    }

    func testButtonsNameTheAgentNotItsNumber() {
        XCTAssertEqual(PreviewPolicy.agentWord("Claude 1"), "Claude")
        XCTAssertEqual(PreviewPolicy.agentWord("Codex 12"), "Codex")
        XCTAssertEqual(PreviewPolicy.agentWord("Claude"), "Claude")
        XCTAssertEqual(PreviewPolicy.agentWord("Fix bug 2a"), "Fix bug 2a")
    }

    func testATextEditTellsTheOldAndNewWords() {
        var heading = mark()
        heading.textChange = PreviewMark.textChange(old: "Choose your \"plan\"", new: "Pick your plan\nnow")
        let text = PreviewMarkMessage.text([heading], url: url)
        XCTAssertTrue(text.contains("Change its text from \"Choose your 'plan'\" to \"Pick your plan now\"."), text)
        XCTAssertNil(PreviewMark.textChange(old: "Same", new: " Same "))
        XCTAssertNil(PreviewMark.textChange(old: 3, new: "x"))
        XCTAssertEqual(PreviewMark.textChange(old: String(repeating: "a", count: 900), new: "b")?.old.count, 500)
    }

    func testMessageWithoutDrawingsIsUnchanged() {
        XCTAssertFalse(PreviewMarkMessage.text([mark()], url: url).contains("Drawn on it"))
    }

    func testDrawnWordsAreOneLine() {
        let words = PreviewDrawingText.describe(.text(at: .zero, "one\ntwo\u{7}"))
        XCTAssertFalse(words.contains("\n"))
        XCTAssertTrue(words.contains("one two"))
    }

    func testDrawingsAreCappedAndUndone() {
        let model = PreviewModel(url: url, projectID: nil)
        let draft = mark()
        model.setMarksForTesting([draft])
        for i in 0..<(PreviewMark.maxDrawings + 5) {
            model.addDrawing(ScreenshotShape(kind: .rectangle(CGRect(x: i, y: 0, width: 10, height: 10))), to: draft.id)
        }
        XCTAssertEqual(model.marks[0].drawings.count, PreviewMark.maxDrawings)
        XCTAssertTrue(model.undoDrawing(of: draft.id))
        XCTAssertEqual(model.marks[0].drawings.count, PreviewMark.maxDrawings - 1)
        // A sent mark takes no more drawing.
        model.sent([draft.id])
        model.addDrawing(ScreenshotShape(kind: .circle(.zero)), to: draft.id)
        XCTAssertEqual(model.marks[0].drawings.count, PreviewMark.maxDrawings - 1)
    }

    func testTheBarHasNoBlur() {
        XCTAssertEqual(PreviewDrawTools.all, [.rectangle, .circle, .arrow, .pen, .text])
    }

    // MARK: Record and Instant replay

    private func frame(_ seconds: TimeInterval, _ byte: UInt8, from start: Date) -> PreviewFrame {
        PreviewFrame(at: start.addingTimeInterval(seconds), jpeg: Data(repeating: byte, count: 10))
    }

    func testReplayKeepsTheLast30SecondsAndThePictureShowingAtTheCut() {
        let start = Date(timeIntervalSince1970: 1_000)
        let replay = PreviewReplay()
        for second in 0..<40 { replay.add(frame(TimeInterval(second), UInt8(second), from: start)) }
        let now = start.addingTimeInterval(39)
        // 9 is the picture showing at 39 - 30.
        XCTAssertEqual(replay.frames.first?.at, start.addingTimeInterval(9))
        let last = replay.last(at: now)
        XCTAssertEqual(last.first?.at, start.addingTimeInterval(9))
        XCTAssertEqual(last.count, 31)
    }

    func testAPageThatDoesntChangeKeepsOnePicture() {
        let start = Date(timeIntervalSince1970: 1_000)
        let replay = PreviewReplay()
        for second in 0..<10 { replay.add(frame(TimeInterval(second), 7, from: start)) }
        XCTAssertEqual(replay.frames.count, 1)
    }

    func testRecordingKeepsEverythingSinceItsStart() {
        let start = Date(timeIntervalSince1970: 1_000)
        let replay = PreviewReplay()
        replay.add(frame(0, 0, from: start))
        replay.startRecording(at: start.addingTimeInterval(0.5))
        for second in 1..<60 { replay.add(frame(TimeInterval(second), UInt8(second), from: start)) }
        let clip = replay.stopRecording(at: start.addingTimeInterval(60))
        // The picture showing at Record opens the clip, retimed to it.
        XCTAssertEqual(clip.first?.at, start.addingTimeInterval(0.5))
        XCTAssertEqual(clip.first?.jpeg, Data(repeating: 0, count: 10))
        XCTAssertEqual(clip.count, 60)
        XCTAssertNil(replay.recordingSince)
        // Back to 30 s once it stopped.
        XCTAssertLessThanOrEqual(replay.frames.count, 31)
    }

    func testMemoryCapLetsTheOldestGo() {
        let start = Date(timeIntervalSince1970: 1_000)
        let replay = PreviewReplay()
        let big = PreviewReplay.maxBytes / 4 + 1
        for i in 0..<6 {
            replay.add(PreviewFrame(at: start.addingTimeInterval(Double(i) / 10), jpeg: Data(repeating: UInt8(i), count: big)))
        }
        XCTAssertLessThanOrEqual(replay.frames.reduce(0) { $0 + $1.jpeg.count }, PreviewReplay.maxBytes)
        XCTAssertEqual(replay.frames.last?.jpeg.first, 5)
    }

    func testPauseDropsTheReplayButNotARecording() {
        let start = Date(timeIntervalSince1970: 1_000)
        let replay = PreviewReplay()
        replay.add(frame(0, 1, from: start))
        replay.pause()
        XCTAssertTrue(replay.frames.isEmpty)
        replay.startRecording(at: start)
        replay.add(frame(1, 2, from: start))
        replay.pause()
        XCTAssertFalse(replay.frames.isEmpty)
    }

    func testMovingThePaneKeepsTheReplayRunning() {
        let replay = PreviewReplay()
        let view = WKWebView()
        // The new pane appears before the old one goes.
        replay.run(view)
        replay.run(view)
        replay.pause()
        XCTAssertTrue(replay.running)
        replay.pause()
        XCTAssertFalse(replay.running)
    }

    func testKeyFramesTakeTheFirstAndLast() {
        let start = Date(timeIntervalSince1970: 1_000)
        let frames = (0..<13).map { frame(TimeInterval($0), UInt8($0), from: start) }
        let keys = PreviewClip.keyFrames(frames)
        XCTAssertEqual(keys.map(\.at), [0, 4, 8, 12])
        XCTAssertEqual(PreviewClip.keyFrames(Array(frames.prefix(2))).count, 2)
        XCTAssertTrue(PreviewClip.keyFrames([]).isEmpty)
    }

    func testClipTimes() {
        XCTAssertEqual(PreviewClip.time(7.4), "0:07")
        XCTAssertEqual(PreviewClip.time(65), "1:05")
        XCTAssertEqual(PreviewClip.time(-3), "0:00")
    }

    func testClipMessageNamesTheFileFramesAndWhatFailed() {
        let start = Date(timeIntervalSince1970: 1_000)
        var clip = PreviewClip(file: URL(fileURLWithPath: "/tmp/clip.mp4"), from: start, to: start.addingTimeInterval(12),
                               keyFrames: [(0, Data()), (4, Data()), (8, Data()), (12, Data())], pages: 1, replay: false)
        clip.note = "After Pay the spinner never stops."
        let error = PreviewConsoleLine(id: 1, level: .error, text: "TypeError: x is undefined\n    at pay (app.js:3)", source: "app.js:3")
        let warn = PreviewConsoleLine(id: 2, level: .warn, text: "slow")
        let failed = PreviewRequest(id: 3, kind: "fetch", method: "POST", url: "http://localhost:3000/api/pay", status: 500)
        let ok = PreviewRequest(id: 4, kind: "fetch", method: "GET", url: "http://localhost:3000/api/me", status: 200)
        let text = PreviewClipMessage.text(clip, url: url, requests: [failed, ok], lines: [error, warn], images: 4)
        XCTAssertEqual(text, """
            A 0:12 recording of the preview of localhost:3000/checkout (4 key frames attached, in order, at 0:00, 0:04, 0:08, 0:12).
            The whole clip, if you can watch video: /tmp/clip.mp4

            After Pay the spinner never stops.

            Console errors in that time:
            - TypeError: x is undefined (app.js:3)

            Failed requests in that time:
            - POST /api/pay → 500
            """)
        clip.replay = true
        XCTAssertTrue(PreviewClipMessage.text(clip, url: url, requests: [], lines: [], images: 0)
            .hasPrefix("The last 0:12 of the preview of localhost:3000/checkout (no pictures attached)."))
    }

    func testClipErrorsComeFromItsTimeOnly() {
        let model = PreviewModel(url: url, projectID: nil)
        model.log.add([#"{"t":"con","level":"error","text":"now"}"#], drawerOpen: true)
        let now = Date()
        let clip = PreviewClip(file: URL(fileURLWithPath: "/tmp/x.mp4"), from: now.addingTimeInterval(-5), to: now.addingTimeInterval(1),
                               keyFrames: [], pages: 1, replay: true)
        XCTAssertEqual(model.logged(during: clip).lines.map(\.text), ["now"])
        let old = PreviewClip(file: URL(fileURLWithPath: "/tmp/x.mp4"), from: now.addingTimeInterval(-100), to: now.addingTimeInterval(-60),
                              keyFrames: [], pages: 1, replay: true)
        XCTAssertTrue(model.logged(during: old).lines.isEmpty)
    }

    func testWriterMakesAPlayableClipAsLongAsTheRecording() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_000)
        let frames = try [NSColor.red, .green, .blue].enumerated().map { index, color in
            PreviewFrame(at: start.addingTimeInterval(Double(index)), jpeg: try XCTUnwrap(Self.jpeg(color, width: 321, height: 200)))
        }
        let file = try PreviewClipWriter.newFile(in: folder, now: start)
        XCTAssertEqual(file.pathExtension, "mp4")
        XCTAssertFalse(file.lastPathComponent.contains(":"))
        try await PreviewClipWriter.write(frames, until: start.addingTimeInterval(5), to: file)
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 5, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        // Even sides for H.264.
        XCTAssertEqual(size, CGSize(width: 320, height: 200))
    }

    func testNewFileClearsClipsOlderThanAWeek() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("old.mp4"), fresh = folder.appendingPathComponent("fresh.mp4"),
            other = folder.appendingPathComponent("keep.txt")
        for file in [old, fresh, other] { try Data([1]).write(to: file) }
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: other.path)
        _ = try PreviewClipWriter.newFile(in: folder, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertNotNil(mode)
    }

    private static func jpeg(_ color: NSColor, width: Int, height: Int) -> Data? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().flatMap(PreviewClipWriter.jpeg)
    }
}
