import AppKit
import Carbon.HIToolbox
import XCTest
@testable import CoralTerminal

/// Screenshot anywhere (T5.21 phase 4, Figma LP8 to LP10): the key and its action, where an area lands in the
/// screen's picture, where the card goes, the tools and what they draw, and who a screenshot goes to.
@MainActor
final class ScreenshotTests: XCTestCase {
    // MARK: The key and the action

    func testItIsAWindowCommandOnlyThePersonStarts() {
        XCTAssertEqual(CoralAction.Name.screenshotTake.rawValue, "screenshot.take")
        XCTAssertEqual(CoralAction.Name.screenshotTake.arguments, [])
        XCTAssertFalse(CoralAction.Name.screenshotTake.byName, "no agent, mod or CLI starts a look at the screen")
        XCTAssertEqual(CoralAction.Name.screenshotTake.fromViews, .never)
        XCTAssertThrowsError(try CoralAction(name: "screenshot.take"))
        XCTAssertEqual(CommandList.entry(for: .screenshotTake)?.title, "Take a screenshot")
    }

    func testItsKeyIsControlShiftCommandSAndSettable() {
        XCTAssertTrue(ShortcutCommand.allCases.contains(.screenshot), "in every build")
        XCTAssertEqual(ShortcutCommand.screenshot.action, .screenshotTake)
        XCTAssertEqual(ShortcutCommand.screenshot.title, "Take a screenshot")
        XCTAssertEqual(ShortcutCommand.screenshot.section, "Window")
        let combo = ShortcutCommand.screenshot.defaultCombo
        XCTAssertEqual(combo.shown, "⌃⇧⌘S")
        XCTAssertEqual(ShortcutMap.clash(combo, except: .screenshot, overrides: [:]), .none)
        XCTAssertNotEqual(combo, ShortcutCommand.toggleSidebar.defaultCombo, "⌃⌘S stays the sidebar's")
        XCTAssertEqual(ShortcutKeys.keyCode(combo.key), 1)
        XCTAssertEqual(ScreenshotKey.modifiers(combo), UInt32(cmdKey | shiftKey | controlKey))
        XCTAssertEqual(ScreenshotKey.modifiers(.cmd("4", shift: true)), UInt32(cmdKey | shiftKey))
    }

    func testTheConsentCardSaysWhatCoralSeesInPlainWords() {
        for asked in [false, true] {
            let words = ScreenshotConsent.words(asked: asked, key: "⌃⇧⌘S")
            XCTAssertTrue(words.body.contains("⌃⇧⌘S"), "names the key it waits for")
            XCTAssertTrue(words.body.lowercased().contains("nothing leaves your mac"))
            XCTAssertFalse((words.title + words.body + words.yes).contains("\u{2014}"), "no long dashes")
        }
        XCTAssertEqual(ScreenshotConsent.words(asked: false, key: "").yes, "Continue")
        XCTAssertEqual(ScreenshotConsent.words(asked: true, key: "").yes, "Open System Settings")
    }

    // MARK: Areas and the card

    func testAnAreaIsCutFromItsScreensPicture() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // 100 points up from the bottom is 900 - 100 - 50 = 750 points down from the top.
        XCTAssertEqual(ScreenCapture.pixels(of: CGRect(x: 10, y: 100, width: 200, height: 50), in: frame, scale: 2),
                       CGRect(x: 20, y: 1500, width: 400, height: 100))
        // A second screen to the right: its own corner is zero.
        let right = CGRect(x: 1440, y: 0, width: 1000, height: 800)
        XCTAssertEqual(ScreenCapture.pixels(of: CGRect(x: 1450, y: 700, width: 100, height: 100), in: right, scale: 1),
                       CGRect(x: 10, y: 0, width: 100, height: 100))
        // Only the part on the screen counts; nothing on it is nothing.
        XCTAssertEqual(ScreenCapture.pixels(of: CGRect(x: -50, y: 0, width: 100, height: 100), in: frame, scale: 1),
                       CGRect(x: 0, y: 800, width: 50, height: 100))
        XCTAssertNil(ScreenCapture.pixels(of: CGRect(x: 2000, y: 0, width: 10, height: 10), in: frame, scale: 1))
    }

    func testTheCardGoesUnderTheAreaElseAboveAndStaysOnScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let card = CGSize(width: 460, height: 400)
        // Room below.
        let below = ScreenshotGeometry.cardOrigin(area: CGRect(x: 500, y: 500, width: 300, height: 100), card: card, visible: visible)
        XCTAssertEqual(below, CGPoint(x: 420, y: 88))
        // No room below: above.
        let above = ScreenshotGeometry.cardOrigin(area: CGRect(x: 500, y: 100, width: 300, height: 100), card: card, visible: visible)
        XCTAssertEqual(above.y, 212)
        // Near the right edge: pulled in.
        let edge = ScreenshotGeometry.cardOrigin(area: CGRect(x: 1400, y: 500, width: 40, height: 40), card: card, visible: visible)
        XCTAssertEqual(edge.x, 1440 - 460 - 12)
        // A whole screen: over the area, still inside.
        let full = ScreenshotGeometry.cardOrigin(area: visible, card: card, visible: visible)
        XCTAssertTrue(visible.contains(CGRect(origin: full, size: card)))
    }

    func testArrowsNudgeAndResizeInsideTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        let area = CGRect(x: 80, y: 10, width: 20, height: 20)
        XCTAssertEqual(ScreenshotGeometry.nudged(area, by: CGVector(dx: 10, dy: 0), in: screen).minX, 80, "kept on screen")
        XCTAssertEqual(ScreenshotGeometry.nudged(area, by: CGVector(dx: -10, dy: 5), in: screen), CGRect(x: 70, y: 15, width: 20, height: 20))
        XCTAssertEqual(ScreenshotGeometry.resized(area, by: CGVector(dx: -30, dy: 0), in: screen).width, 8, "never under 8")
        XCTAssertEqual(ScreenshotGeometry.resized(area, by: CGVector(dx: 50, dy: 10), in: screen), CGRect(x: 80, y: 10, width: 20, height: 30))
    }

    // MARK: The tools

    func testEachToolHasItsOwnKey() {
        XCTAssertEqual(ScreenshotTool.allCases.map(\.title), ["Rectangle", "Circle", "Arrow", "Pen", "Text", "Blur"])
        XCTAssertEqual(String(ScreenshotTool.allCases.map(\.key)), "rcaptb")
        XCTAssertEqual(ScreenshotTool.forKey("B"), .blur)
        XCTAssertNil(ScreenshotTool.forKey("x"))
    }

    func testADragMakesAShapeAndAClickMakesNone() {
        XCTAssertNil(ScreenshotShape.dragged(.rectangle, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 6, y: 6), minimum: 8))
        XCTAssertEqual(ScreenshotShape.dragged(.rectangle, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 10, y: 10), minimum: 8)?.kind,
                       .rectangle(CGRect(x: 10, y: 10, width: 40, height: 30)), "either way the drag went")
        XCTAssertNil(ScreenshotShape.dragged(.blur, from: .zero, to: CGPoint(x: 40, y: 2), minimum: 8), "Blur needs both sides")
        XCTAssertEqual(ScreenshotShape.dragged(.arrow, from: .zero, to: CGPoint(x: 30, y: 40), minimum: 8)?.kind,
                       .arrow(from: .zero, to: CGPoint(x: 30, y: 40)))
        XCTAssertNil(ScreenshotShape.dragged(.pen, from: .zero, to: CGPoint(x: 30, y: 40), minimum: 8))
    }

    private func picture(_ width: Int, _ height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    /// The color at (x, y), y from the top.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let rep = NSBitmapImageRep(cgImage: image)
        let color = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
    }

    func testShapesAreBurnedIntoThePictureAtFullSize() throws {
        let base = try picture(200, 100) { $0.setFillColor(.white); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 100)) }
        let shapes = [ScreenshotShape(kind: .rectangle(CGRect(x: 20, y: 10, width: 100, height: 50)))]
        let out = try XCTUnwrap(ScreenshotRender.render(base, blurred: nil, shapes: shapes, scale: 2))
        XCTAssertEqual(out.width, 200)
        XCTAssertEqual(out.height, 100)
        let edge = pixel(out, 20, 35)
        XCTAssertGreaterThan(edge.r, 200)
        XCTAssertLessThan(edge.g, 120, "red on the rectangle's left side, counted from the top")
        let inside = pixel(out, 70, 35)
        XCTAssertGreaterThan(inside.g, 250, "the inside stays as it was")
        XCTAssertNotNil(ScreenshotRender.png(out))
    }

    func testBlurLeavesNoLetterReadable() throws {
        // Black and white stripes one pixel wide: text-like detail.
        let base = try picture(120, 60) { context in
            for x in stride(from: 0, to: 120, by: 2) {
                context.setFillColor(.black)
                context.fill(CGRect(x: x, y: 0, width: 1, height: 60))
                context.setFillColor(.white)
                context.fill(CGRect(x: x + 1, y: 0, width: 1, height: 60))
            }
        }
        let blurred = try XCTUnwrap(ScreenshotRender.blurred(base, blocks: ScreenshotRender.blockSize([], scale: 2)))
        let shapes = [ScreenshotShape(kind: .blur(CGRect(x: 0, y: 0, width: 60, height: 60)))]
        let out = try XCTUnwrap(ScreenshotRender.render(base, blurred: blurred, shapes: shapes, scale: 2))
        let a = pixel(out, 30, 30), b = pixel(out, 31, 30)
        XCTAssertLessThan(abs(a.r - b.r), 40, "neighboring stripes merge under Blur")
        let c = pixel(out, 90, 30), d = pixel(out, 91, 30)
        XCTAssertGreaterThan(abs(c.r - d.r), 200, "outside Blur the stripes stay")
    }

    func testBigTextUnderATallBlurGetsBigBlocks() {
        let small = [ScreenshotShape(kind: .blur(CGRect(x: 0, y: 0, width: 100, height: 30)))]
        XCTAssertEqual(ScreenshotRender.blockSize(small, scale: 2), 32, "16 points at least")
        let tall = small + [ScreenshotShape(kind: .blur(CGRect(x: 0, y: 0, width: 300, height: 61)))]
        XCTAssertEqual(ScreenshotRender.blockSize(tall, scale: 2), 64, "as tall as the tallest, in steps of 8")
        XCTAssertEqual(ScreenshotRender.blockSize([], scale: 1), 16)
    }

    // MARK: Who it goes to

    func testTheFirstPickIsTheLastAgentElseTheOpenTabElseTheFirst() {
        let list = [ScreenshotTarget(id: "a", name: "Claude 1", project: "core-api", status: .idle),
                    ScreenshotTarget(id: "b", name: "Codex 1", project: "web", status: .working)]
        XCTAssertEqual(ScreenshotFlow.firstPick(list, last: "b", open: "a"), "b")
        XCTAssertEqual(ScreenshotFlow.firstPick(list, last: "gone", open: "a"), "a")
        XCTAssertEqual(ScreenshotFlow.firstPick(list, last: nil, open: "shell"), "a")
        XCTAssertNil(ScreenshotFlow.firstPick([], last: "a", open: "a"))
        XCTAssertEqual(list[0].title, "Claude 1 · core-api")
    }

    func testASendWithNoNoteSaysWhatItIs() {
        XCTAssertEqual(WorkspaceWindowController.screenshotWords(source: "Safari"), "A screenshot of Safari.")
        XCTAssertEqual(WorkspaceWindowController.screenshotWords(source: nil), "A screenshot.")
    }

    func testSaveNamesTheFileAsMacOSDoes() {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 12, 15, 14, 5, 9)
        let date = Calendar.current.date(from: parts)!
        XCTAssertEqual(ScreenshotFlow.fileName(date), "Screenshot 2026-12-15 at 14.05.09.png")
    }
}
