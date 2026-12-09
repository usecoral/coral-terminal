import CoralKit
import XCTest

final class DiffTests: XCTestCase {
    let toggle = """
    diff --git a/src/Toggle.tsx b/src/Toggle.tsx
    index 1111111..2222222 100644
    --- a/src/Toggle.tsx
    +++ b/src/Toggle.tsx
    @@ -18,3 +18,5 @@ function Settings()
     <Row label="Appearance">
    -  <Toggle value={dark} />
    +  <Toggle
    +    label="Upside Down"
    +  />
     </Row>
    @@ -40 +42,2 @@
    -x
    +y
    +z
    \\ No newline at end of file
    """

    func testParsesHunksWithLineNumbers() {
        let patch = DiffParser.parse(toggle, path: "src/Toggle.tsx")
        XCTAssertFalse(patch.binary)
        XCTAssertEqual(patch.hunks.count, 2)
        let first = patch.hunks[0]
        XCTAssertEqual(first.context, "function Settings()")
        XCTAssertEqual(first.lines.map(\.kind), [.context, .removed, .added, .added, .added, .context])
        XCTAssertEqual(first.lines[0].old, 18)
        XCTAssertEqual(first.lines[0].new, 18)
        XCTAssertEqual(first.lines[1].old, 19)
        XCTAssertNil(first.lines[1].new)
        XCTAssertEqual(first.lines[2].new, 19)
        XCTAssertEqual(first.lines[5].old, 20)
        XCTAssertEqual(first.lines[5].new, 22)
        let second = patch.hunks[1]
        XCTAssertEqual(second.oldCount, 1)
        XCTAssertNil(second.context)
        XCTAssertEqual(second.lines.map(\.text), ["x", "y", "z"])
        XCTAssertEqual(patch.lineCount, 9)
    }

    func testGaps() {
        var patch = DiffParser.parse(toggle, path: "a")
        XCTAssertEqual(patch.gap(before: 0), 17)
        // First hunk covers new 18…22; the second starts at 42.
        XCTAssertEqual(patch.gap(before: 1), 19)
        XCTAssertNil(patch.gapAfterLast)
        patch.newLineCount = 50
        XCTAssertEqual(patch.gapAfterLast, 7)
    }

    func testBinaryAndLongLines() {
        XCTAssertTrue(DiffParser.parse("diff --git a/x.png b/x.png\nBinary files a/x.png and b/x.png differ\n", path: "x.png").binary)
        let long = String(repeating: "a", count: DiffLine.maxText + 10)
        let patch = DiffParser.parse("@@ -0,0 +1 @@\n+\(long)\n", path: "m.js")
        XCTAssertEqual(patch.hunks[0].lines[0].text.count, DiffLine.maxText)
        XCTAssertTrue(patch.hunks[0].lines[0].cut)
        XCTAssertEqual(patch.gap(before: 0), 0)
    }

    func testPagesSplitAHunkAndMergeBack() {
        let full = DiffParser.parse(toggle, path: "a")
        let one = full.page(offset: 0, limit: 4)
        XCTAssertEqual(one.next, 4)
        XCTAssertEqual(one.hunks.count, 1)
        XCTAssertEqual(one.hunks[0].lines.count, 4)
        let two = full.page(offset: 4, limit: 4)
        XCTAssertEqual(two.next, 8)
        XCTAssertTrue(two.hunks[0].continues)
        XCTAssertFalse(two.hunks[1].continues)
        let three = full.page(offset: 8, limit: 4)
        XCTAssertNil(three.next)

        var merged = DiffPatch(path: "a")
        merged.merge(one.hunks)
        merged.merge(two.hunks)
        merged.merge(three.hunks)
        XCTAssertEqual(merged.hunks, full.hunks)
    }

    func testPageKeepsToItsBytesButTakesOneLine() {
        let big = String(repeating: "b", count: 1_500)
        let text = "@@ -0,0 +1,3 @@\n+\(big)\n+\(big)\n+\(big)\n"
        let patch = DiffParser.parse(text, path: "a")
        XCTAssertEqual(patch.page(offset: 0, limit: 200, maxBytes: 100).hunks[0].lines.count, 1)
        XCTAssertEqual(patch.page(offset: 0, limit: 200, maxBytes: 3_100).next, 2)
    }

    func testNumstatWithRenames() {
        let out = "3\t1\tsrc/a.ts\0" + "0\t0\t\0old/b.ts\0new/b.ts\0" + "-\t-\tlogo.png\0"
        let rows = DiffParser.numstat(out)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].path, "src/a.ts")
        XCTAssertEqual(rows[0].added, 3)
        XCTAssertEqual(rows[1].path, "new/b.ts")
        XCTAssertEqual(rows[1].oldPath, "old/b.ts")
        XCTAssertNil(rows[2].added)
    }

    func testFolds() {
        func fold(_ path: String, _ status: DiffFile.Status = .modified, added: Int? = 2, removed: Int? = 1,
                  ws: Bool = false, attr: Bool = false) -> DiffFile.Fold? {
            DiffRules.fold(path: path, status: status, oldPath: nil, added: added, removed: removed,
                           whitespaceOnly: ws, generatedByAttr: attr)
        }
        XCTAssertNil(fold("src/a.ts"))
        XCTAssertEqual(fold("web/package-lock.json"), .lockfile)
        XCTAssertEqual(fold("dist/app.min.js"), .generated)
        XCTAssertEqual(fold("src/api.ts", attr: true), .generated)
        XCTAssertEqual(fold("src/__snapshots__/a.snap"), .generated)
        XCTAssertEqual(fold("src/a.ts", .deleted), .deleted)
        XCTAssertEqual(fold("src/a.ts", .renamed, added: 0, removed: 0), .moved)
        XCTAssertNil(fold("src/a.ts", .renamed))
        XCTAssertEqual(fold("src/a.ts", ws: true), .whitespace)
        XCTAssertEqual(fold("logo.png", added: nil, removed: nil), .binary)
    }

    func testIslandLimits() {
        let small = (1...5).map { DiffFile(path: "f\($0)", status: .modified, added: 30, removed: 30) }
        XCTAssertTrue(DiffRules.fitsIsland(small))
        XCTAssertFalse(DiffRules.fitsIsland(small + [DiffFile(path: "g", status: .modified, added: 1, removed: 0)]))
        let lock = DiffFile(path: "yarn.lock", status: .modified, added: 900, removed: 800, fold: .lockfile)
        XCTAssertTrue(DiffRules.fitsIsland([lock, DiffFile(path: "a", status: .modified, added: 200, removed: 100)]))
        XCTAssertFalse(DiffRules.fitsIsland([DiffFile(path: "a", status: .modified, added: 200, removed: 101)]))
    }

    func testReplyRoundTripsAndToleratesMissingKeys() throws {
        let reply = DiffReply(requestID: UUID(), sessionID: "s", scope: .turn,
                              list: DiffList(files: [DiffFile(path: "a", status: .added, added: 3, removed: 0)],
                                             version: "x..y", base: "Since this turn started"))
        let env = Envelope(deviceID: "d", sentAt: Date(timeIntervalSince1970: 100), message: .diff(reply))
        let data = try Wire.encoder().encode(env)
        let back = try Wire.decoder().decode(Envelope.self, from: data)
        XCTAssertEqual(back.message, .diff(reply))
        let bare = try Wire.decoder().decode(DiffReply.self, from: Data(#"{"requestID":"\#(UUID())","sessionID":"s"}"#.utf8))
        XCTAssertEqual(bare.scope, .turn)
        XCTAssertNil(bare.list)
    }
}

final class DiffParserEdgeTests: XCTestCase {
    func testTrailingNewlineIsNotALine() {
        let patch = DiffParser.parse("@@ -1,2 +1,2 @@\n a\n-b\n+c\n", path: "a")
        XCTAssertEqual(patch.hunks[0].lines.map(\.kind), [.context, .removed, .added])
        let stripped = DiffParser.parse("@@ -1,3 +1,3 @@\n a\n\n-b\n+c\n", path: "a")
        XCTAssertEqual(stripped.hunks[0].lines.map(\.kind), [.context, .context, .removed, .added])
    }
}

final class DiffCommentTests: XCTestCase {
    func testText() {
        let line = DiffLine(kind: .added, old: nil, new: 20, text: "    label=\"Upside `Down`\"")
        XCTAssertEqual(DiffComment.text(path: "src/Toggle.tsx", line: line, message: " say it like the menu \n"),
                       "About src/Toggle.tsx line 20 (`label=\"Upside 'Down'\"`): say it like the menu")
        let removed = DiffLine(kind: .removed, old: 7, new: nil, text: "")
        XCTAssertEqual(DiffComment.text(path: "a", line: removed, message: "why?"), "About a removed line 7: why?")
    }
}
