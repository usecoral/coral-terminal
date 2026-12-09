import XCTest
@testable import CoralTerminal

/// T1.7: the manifest the app carries and what About makes of it. Whether it matches a built app is
/// `terminal/scripts/acknowledgements-check.py`'s job.
final class AcknowledgementsTests: XCTestCase {
    func testEveryPartLoadsWithItsLicenseText() throws {
        let parts = Acknowledgement.all
        XCTAssertEqual(parts.count, 29)
        XCTAssertEqual(Set(parts.map(\.id)).count, parts.count)
        for part in parts {
            let text = try XCTUnwrap(part.text(), part.id)
            XCTAssertGreaterThan(text.count, 200, part.id)
            XCTAssertFalse(part.holder.isEmpty, part.id)
            XCTAssertTrue(["https", "http"].contains(part.source.scheme), part.id)
        }
        // What the licenses ask for: z2d's MPL names its source; FreeType's credit line is there.
        XCTAssertEqual(parts.first { $0.id == "z2d" }?.license, "MPL 2.0")
        XCTAssertTrue(try XCTUnwrap(parts.first { $0.id == "freetype" }?.text())
            .hasPrefix("Portions of this software are copyright \u{00A9} 2023 The FreeType Project"))
        // Not shipped, so not listed.
        XCTAssertNil(parts.first { $0.id == "bashPreexec" })
    }

    func testAboutsShortListOpensTheirPartsAndCountsWhatsInsideGhostty() {
        let rows = AboutHeadline.make()
        XCTAssertEqual(rows.map(\.id), ["ghostty", "fonts", "grdb", "sparkle", "hugeicons", "libgit2", "mods"])
        XCTAssertEqual(rows.last?.name, "QuickJS, Sucrase and acorn")
        XCTAssertEqual(rows.last?.license, "MIT")
        XCTAssertEqual(rows.last?.opens, "quickjs")
        let inside = Acknowledgement.all.filter { $0.group == .engine }.count - 1
        XCTAssertEqual(rows[0].role, "The terminal engine, with \(inside) open source parts inside")
        XCTAssertEqual(rows[1].name, "Hack, JetBrains Mono and Symbols Nerd Font")
        XCTAssertEqual(rows[1].license, "MIT, Bitstream Vera, OFL 1.1")
        XCTAssertEqual(rows[1].opens, "hack")
        let ids = Set(Acknowledgement.all.map(\.id))
        XCTAssertTrue(rows.allSatisfy { ids.contains($0.opens) })
    }

    func testAMissingOrOtherVersionManifestLoadsNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(Acknowledgement.load(folder: folder), [])
        try #"{"version":2,"parts":[]}"#.write(to: folder.appendingPathComponent("acknowledgements.json"),
                                               atomically: true, encoding: .utf8)
        XCTAssertEqual(Acknowledgement.load(folder: folder), [])
    }
}
