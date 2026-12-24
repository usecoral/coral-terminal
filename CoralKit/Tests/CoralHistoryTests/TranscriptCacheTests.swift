import CoralKit
import Foundation
import XCTest
@testable import CoralHistory

/// Reading through the cache gives what a whole read gives, however the file changed since.
final class TranscriptCacheTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("s.jsonl") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func line(_ i: Int) -> String { #"{"type":"user","n":\#(i),"text":"\#(String(repeating: "x", count: i % 37))"}"# }

    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func check(_ cache: TranscriptCache, maxBytes: Int = 1 << 20, _ why: String, line: UInt = #line) throws {
        let whole = try XCTUnwrap(Transcript.tailSlice(file.path, maxBytes: maxBytes), line: line)
        let want = Transcript.locatedLines(whole.data, start: whole.start)
        let got = try XCTUnwrap(cache.located(file.path, maxBytes: maxBytes), line: line)
        XCTAssertEqual(got.lines, want.lines, why, line: line)
        XCTAssertEqual(got.spans, want.spans, why, line: line)
    }

    func testAGrowingFileReadsAsAWholeRead() throws {
        let cache = TranscriptCache()
        try Data().write(to: file)
        try check(cache, "empty")
        for i in 0..<60 {
            try append(line(i) + "\n")
            try check(cache, "line \(i)")
            try check(cache, "nothing new after \(i)")
        }
    }

    func testAHalfWrittenLineIsReadAgainOnceItIsWhole() throws {
        let cache = TranscriptCache()
        try Data((line(1) + "\n").utf8).write(to: file)
        try check(cache, "one line")
        let next = line(30)
        try append(String(next.prefix(12)))
        try check(cache, "half a line")
        try append(String(next.dropFirst(12)))
        try check(cache, "whole, with no line break yet")
        try append("\n" + line(2) + "\n")
        try check(cache, "whole")
        XCTAssertEqual(cache.located(file.path, maxBytes: 1 << 20)?.lines.count, 3)
    }

    func testTheWindowMovesWithTheEnd() throws {
        let cache = TranscriptCache()
        try Data().write(to: file)
        for i in 0..<120 {
            try append(line(i) + "\n")
            try check(cache, maxBytes: 700, "line \(i)")
        }
    }

    func testAReplacedCutOrRewrittenFileIsReadWhole() throws {
        let cache = TranscriptCache()
        let ten = (0..<10).map { line($0) + "\n" }.joined()
        try Data(ten.utf8).write(to: file)
        try check(cache, "ten")
        try Data(((50..<70).map { line($0) + "\n" }.joined()).utf8).write(to: file, options: .atomic)
        try check(cache, "replaced")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 90)
        try handle.close()
        try check(cache, "cut")
        // The same file, written over with longer text.
        let over = try FileHandle(forWritingTo: file)
        try over.write(contentsOf: Data(((80..<99).map { line($0) + "\n" }.joined()).utf8))
        try over.close()
        try check(cache, "rewritten in place")
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(cache.located(file.path, maxBytes: 1 << 20), "gone")
    }

    func testOnlyTheNewestFilesAreKept() throws {
        let cache = TranscriptCache(capacity: 1)
        try Data((line(1) + "\n").utf8).write(to: file)
        try check(cache, "first")
        let other = folder.appendingPathComponent("o.jsonl")
        try Data((line(2) + "\n").utf8).write(to: other)
        XCTAssertEqual(cache.located(other.path, maxBytes: 1 << 20)?.lines.count, 1)
        try append(line(3) + "\n")
        try check(cache, "dropped, so read whole")
    }
}
