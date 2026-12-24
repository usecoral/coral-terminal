import XCTest
@testable import CoralTerminal

/// Every icon in the app is a Hugeicon (`Icon`, `HugeIcon`): no SF Symbols, so the app draws one icon family.
final class IconUsageTests: XCTestCase {
    /// Files allowed to use an SF Symbol, with why. Empty: nothing needs one today.
    private static let allowlist: [String: String] = [:]

    private static let banned = ["Image(systemName:", "NSImage(systemSymbolName:", "Label(systemImage:",
                                 "systemImage:"]

    func testNoSFSymbolsInTheApp() throws {
        // terminal/CoralTerminalTests/UI/IconUsageTests.swift → terminal/CoralTerminal
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CoralTerminal").resolvingSymlinksInPath()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var checked = 0
        var found: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(app.path.count + 1))
            checked += 1
            guard Self.allowlist[relative] == nil else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                if Self.banned.contains(where: { line.contains($0) }) {
                    found.append("\(relative):\(number + 1)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 50, "the app's sources weren't found at \(app.path)")
        XCTAssertEqual(found, [], "SF Symbols used; draw a Hugeicon with Icon(...) instead")
    }

    /// The named sizes are the numbers they replaced, so a rename never changes how an icon looks.
    func testNamedSizes() {
        XCTAssertEqual(Icon.Size.small.points, 11)
        XCTAssertEqual(Icon.Size.caption.points, 12)
        XCTAssertEqual(Icon.Size.regular.points, 13)
        XCTAssertEqual(Icon.Size.body.points, 14)
        XCTAssertEqual(Icon.Size.large.points, 18)
        XCTAssertEqual(Icon.Line.regular.points, 1.5)
        XCTAssertEqual(Icon.Line.medium.points, 1.75)
        XCTAssertEqual(Icon.Line.bold.points, 2)
    }

    /// Every icon's path data parses to something drawable.
    func testEveryIconParses() {
        for icon in HugeIcon.allCases {
            XCTAssertFalse(icon.shapes.isEmpty, "\(icon)")
            for shape in icon.shapes {
                XCTAssertFalse(SVGPath.parse(shape.d).isEmpty, "\(icon)")
            }
        }
    }
}
