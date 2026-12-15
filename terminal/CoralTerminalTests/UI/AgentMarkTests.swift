import SwiftUI
import XCTest
@testable import CoralTerminal

final class AgentMarkTests: XCTestCase {
    private func assertGeometry(_ size: CGFloat, logo: CGFloat, ringRadius: CGFloat, lineWidth: CGFloat,
                                file: StaticString = #filePath, line: UInt = #line) {
        let g = AgentMarkGeometry(size: size)
        XCTAssertEqual(g.logo, logo, accuracy: 0.0001, "logo at \(size)", file: file, line: line)
        XCTAssertEqual(g.ringRadius, ringRadius, accuracy: 0.0001, "ringRadius at \(size)", file: file, line: line)
        XCTAssertEqual(g.lineWidth, lineWidth, accuracy: 0.0001, "lineWidth at \(size)", file: file, line: line)
    }

    func testGeometryMatchesFigma() {
        assertGeometry(24, logo: 16, ringRadius: 11.25, lineWidth: 1.5)
        assertGeometry(22, logo: 14, ringRadius: 10.25, lineWidth: 1.5)
        assertGeometry(30, logo: 20, ringRadius: 16, lineWidth: 2)
        assertGeometry(34, logo: 24, ringRadius: 18, lineWidth: 2)
        XCTAssertEqual(AgentMarkGeometry(size: 24), AgentMarkGeometry(size: 24))
        XCTAssertNotEqual(AgentMarkGeometry(size: 24), AgentMarkGeometry(size: 22))
    }

    func testGeometryStaysSensibleOutsideFigmaSizes() {
        for size: CGFloat in [-10, 0, 8, 12, 16, 20, 21.9, 29.9, 30, 40, 48, 64, .infinity, .nan] {
            let g = AgentMarkGeometry(size: size)
            XCTAssertGreaterThanOrEqual(g.logo, 0, "logo at \(size)")
            XCTAssertGreaterThanOrEqual(g.ringRadius, 0, "ringRadius at \(size)")
            XCTAssertGreaterThanOrEqual(g.lineWidth, 0, "lineWidth at \(size)")
            XCTAssertGreaterThanOrEqual(g.size, 0, "size at \(size)")
            XCTAssertTrue(g.ringCanvas.isFinite, "canvas at \(size)")
            if g.size > 0 {
                // Clear space: Coral's ring never touches a maker's icon. From the tab size up at least 2.5pt
                // lies between the ring's inner edge and the icon's side.
                XCTAssertGreaterThan(g.ringRadius - g.lineWidth / 2, g.logo / 2, "gap at \(size)")
                if g.size >= 22 {
                    XCTAssertGreaterThanOrEqual(g.ringRadius - g.lineWidth / 2 - g.logo / 2, 2.5, "clear space at \(size)")
                }
            }
        }
    }

    func testNextCyclesAllFourStates() {
        XCTAssertEqual(AgentStatus.idle.next, .working)
        XCTAssertEqual(AgentStatus.working.next, .needsYou)
        XCTAssertEqual(AgentStatus.needsYou.next, .done)
        XCTAssertEqual(AgentStatus.done.next, .idle)
        var seen: [AgentStatus] = []
        var s = AgentStatus.idle
        for _ in 0..<4 { seen.append(s); s = s.next }
        XCTAssertEqual(s, .idle)
        XCTAssertEqual(Set(seen), Set(AgentStatus.allCases))
    }

    @MainActor
    func testEveryKindAndStatusRenders() {
        for kind in AgentKind.allCases {
            for status in AgentStatus.allCases {
                let image = ImageRenderer(content: AgentMark(kind: kind, status: status, size: 24)).nsImage
                XCTAssertNotNil(image, "\(kind) \(status)")
            }
        }
    }

    @MainActor
    func testGalleryRenders() {
        XCTAssertNotNil(ImageRenderer(content: AgentMarkGallery()).nsImage)
    }

    func testEveryGlyphSitsInsideItsViewBox() {
        for kind in AgentKind.allCases {
            let glyph = AgentGlyphs.glyph(kind)
            XCTAssertFalse(glyph.path.isEmpty, "\(kind)")
            let box = glyph.path.boundingRect
            let side = glyph.box
            // The drawn glyph fills most of its viewBox and stays inside it (a hair over for curve rounding).
            XCTAssertGreaterThan(box.width, side * 0.6, "\(kind)")
            XCTAssertGreaterThan(box.height, side * 0.6, "\(kind)")
            XCTAssertGreaterThanOrEqual(box.minX, -side * 0.01, "\(kind)")
            XCTAssertGreaterThanOrEqual(box.minY, -side * 0.01, "\(kind)")
            XCTAssertLessThanOrEqual(box.maxX, side * 1.01, "\(kind)")
            XCTAssertLessThanOrEqual(box.maxY, side * 1.01, "\(kind)")
        }
        // The registry's Copilot and OpenCode icons are even-odd; a nonzero fill would close their windows.
        XCTAssertTrue(AgentGlyphs.copilot.eoFill)
        XCTAssertTrue(AgentGlyphs.openCode.eoFill)
        XCTAssertNotNil(AgentGlyphs.shell.lineWidth)
        // Copilot's eyes are their own subpaths: a failed parse of either would leave a blank face.
        for eye in AgentGlyphs.copilotData.dropFirst() { XCTAssertFalse(SVGPath.parse(eye).isEmpty) }
        // pi's mark fills its whole 560 box, as its favicon does.
        XCTAssertEqual(SVGPath.parse(AgentGlyphs.piData).boundingBoxOfPath, CGRect(x: 0, y: 0, width: 560, height: 560))
    }

    func testIconAloneLandsOnWholePoints() {
        // The inset between a frame and its icon is even, so the centred icon never sits on a half point.
        for size: CGFloat in [22, 24, 30, 34] {
            XCTAssertEqual((size - AgentMarkGeometry(size: size).logo).truncatingRemainder(dividingBy: 2), 0)
        }
    }

    @MainActor
    func testIconAloneRendersForEveryKind() {
        for kind in AgentKind.allCases {
            XCTAssertNotNil(ImageRenderer(content: AgentIcon(kind: kind, size: 16)).nsImage, "\(kind)")
        }
    }
}
