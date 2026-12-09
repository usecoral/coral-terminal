import CoralKit
import Foundation
import Testing
@testable import CoralHistory

/// Pasted images in session files (T5.7): a page names them without keeping them, and one is read when asked.
/// Every file lives in a temp folder made for the test.
private final class Sessions {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "coral-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ lines: [String], name: String = "session.jsonl") throws -> String {
        let file = folder.appending(path: name)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return file.path
    }

    func prompts(_ lines: [String]) throws -> [ConversationEntry] {
        let page = try #require(ConversationReader.page(transcriptAt: try write(lines), before: nil, limit: 50))
        return page.entries.filter { $0.kind == .prompt }
    }
}

/// A 1 × 1 PNG, and other bytes that stand for a second image.
private let png = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
private let jpeg = Data((0..<96).map { UInt8(($0 * 7 + 3) % 256) })

private func json(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }

// MARK: - Claude Code

private func block(_ data: Data, type: String = "image/png") -> String {
    #"{"type":"image","source":{"type":"base64","media_type":"\#(type)","data":"\#(data.base64EncodedString())"}}"#
}

private func user(_ text: String, _ blocks: [String] = [], ids: String? = nil, uuid: String = "u1",
                  ts: String = "2026-11-13T09:38:00.000Z") -> String {
    let content = ([#"{"type":"text","text":\#(json(text))}"#] + blocks).joined(separator: ",")
    let paste = ids.map { #","imagePasteIds":\#($0)"# } ?? ""
    return #"{"type":"user","uuid":"\#(uuid)","timestamp":"\#(ts)","message":{"role":"user","content":[\#(content)]}\#(paste)}"#
}

private func reply(_ text: String, ts: String = "2026-11-13T09:38:05.000Z") -> String {
    #"{"type":"assistant","timestamp":"\#(ts)","message":{"id":"m1","model":"claude-opus-4-8","stop_reason":"end_turn","content":[{"type":"text","text":\#(json(text))}]}}"#
}

@Suite struct ClaudePastedImagesTests {
    private let sessions: Sessions

    init() throws { sessions = try Sessions() }

    @Test func imagesGetTheirNumbers() throws {
        let prompts = try sessions.prompts([
            user("Match this [Image #7] to [Image #8]", [block(png), block(jpeg, type: "image/jpeg")], ids: "[7,8]"),
            reply("On it."),
            user("And this [Image #9]", [block(jpeg)], uuid: "u2", ts: "2026-11-13T09:39:00.000Z"),
        ])
        try #require(prompts.count == 2)
        let first = prompts[0].images
        #expect(first.map(\.number) == [7, 8])
        #expect(first.map(\.index) == [0, 1])
        #expect(first.map(\.mediaType) == ["image/png", "image/jpeg"])
        #expect(first.map(\.path) == [nil, nil])
        #expect(first.map(\.placeholder) == ["[Image #7]", "[Image #8]"])
        #expect(first.map(ConversationReader.imageData) == [png, jpeg])
        #expect(prompts[0].text == "Match this [Image #7] to [Image #8]")
        #expect(prompts[0].textWithoutImages == "Match this to")

        // Without `imagePasteIds` the image is still found; its placeholder stays, since nothing says it is this one.
        let second = prompts[1].images
        #expect(second.map(\.number) == [nil])
        #expect(second.map(ConversationReader.imageData) == [jpeg])
        #expect(second[0].offset > first[0].offset + UInt64(first[0].length))
        #expect(prompts[1].textWithoutImages == "And this [Image #9]")
    }

    @Test(arguments: [
        ("[7]", [7, nil]),
        ("[null,8]", [nil, 8]),
        ("[7.5,-1]", [nil, nil]),
        (#""7""#, [nil, nil]),
        ("[7,8,9]", [7, 8]),
    ] as [(String, [Int?])])
    func numbersComeOnlyFromTheList(ids: String, numbers: [Int?]) throws {
        let prompts = try sessions.prompts([user("Two [Image #7] [Image #8]", [block(png), block(jpeg)], ids: ids)])
        #expect(prompts.first?.images.map(\.number) == numbers)
    }

    @Test func pageKeepsNoPayload() throws {
        let path = try sessions.write([user("Look [Image #1]", [block(png)], ids: "[1]"), reply("Seen.")])
        let page = try #require(ConversationReader.page(transcriptAt: path, before: nil, limit: 50))
        #expect(page.entries.first?.images.count == 1)
        var dumped = ""
        dump(page, to: &dumped)
        #expect(!dumped.contains(png.base64EncodedString().prefix(24)))

        // Off the wire to the phone and out of anything saved: the images aren't encoded at all.
        let encoded = try #require(String(data: try JSONEncoder().encode(page.entries), encoding: .utf8))
        #expect(!encoded.contains("images"))
        #expect(!encoded.contains(sessions.folder.lastPathComponent))
        let back = try JSONDecoder().decode([ConversationEntry].self, from: Data(encoded.utf8))
        #expect(back.first?.images == [])
        #expect(back.first?.text == "Look [Image #1]")
    }

    @Test func imageIsFoundWhenTheReadStartsMidFile() throws {
        let filler = (0..<40).map { reply(String(repeating: "word ", count: 200) + "\($0)") }
        let line = user("Here [Image #3]", [block(jpeg), block(png)], ids: "[3,4]")
        let path = try sessions.write(filler + [line, reply("Done.")])
        let page = try #require(ConversationReader.page(transcriptAt: path, before: nil, limit: 50, working: false,
                                                        failure: nil, maxBytes: line.utf8.count + 3000))
        #expect(page.hasOlder)
        let images = try #require(page.entries.first { $0.kind == .prompt }?.images)
        let before = filler.reduce(0) { $0 + $1.utf8.count + 1 }
        #expect(images.map(\.offset) == [UInt64(before), UInt64(before)])
        #expect(images.map(\.length) == [line.utf8.count, line.utf8.count])
        #expect(images.map(ConversationReader.imageData) == [jpeg, png])
    }

    @Test(arguments: [
        #"{"type":"image"}"#,
        #"{"type":"image","source":"none"}"#,
        #"{"type":"image","source":{"type":"url","url":"https://example.com/a.png"}}"#,
        #"{"type":"image","source":{"type":"base64","media_type":"image/png"}}"#,
        #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":5}}"#,
        #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":""}}"#,
        #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"not base64!!"}}"#,
    ])
    func malformedBlockGivesNoImage(bad: String) throws {
        let alone = try sessions.prompts([user("Broken [Image #1]", [bad], ids: "[1]")])
        #expect(alone.first?.text == "Broken [Image #1]")
        #expect(alone.first?.images == [])
        #expect(alone.first?.textWithoutImages == "Broken [Image #1]")

        // The good image after it keeps its own place and number.
        let mixed = try sessions.prompts([user("Broken [Image #1] good [Image #2]", [bad, block(png)], ids: "[1,2]")])
        let images = try #require(mixed.first?.images)
        #expect(images.map(\.index) == [1])
        #expect(images.map(\.number) == [2])
        #expect(images.map(ConversationReader.imageData) == [png])
        #expect(mixed.first?.textWithoutImages == "Broken [Image #1] good")
    }

    @Test func loaderGivesNothingForWhatIsNotThere() throws {
        // Base64 at its start, so the page names it; the whole payload is checked only when read.
        let broken = String(repeating: "QUJD", count: 20) + "!!!"
        let bad = #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(broken)"}}"#
        let prompts = try sessions.prompts([user("One [Image #1] two [Image #2]", [bad, block(png)], ids: "[1,2]")])
        let images = try #require(prompts.first?.images)
        try #require(images.count == 2)
        #expect(ConversationReader.imageData(images[0]) == nil)
        let good = images[1]
        #expect(ConversationReader.imageData(good) == png)

        func changed(_ change: (inout ConversationImage) -> Void) -> Data? {
            var image = good
            change(&image)
            return ConversationReader.imageData(image)
        }
        #expect(changed { $0.index = 2 } == nil)
        #expect(changed { $0.index = 99 } == nil)
        #expect(changed { $0.index = -1 } == nil)
        #expect(changed { $0.offset += 1 } == nil)
        #expect(changed { $0.offset = 1 << 40 } == nil)
        #expect(changed { $0.length -= 1 } == nil)
        #expect(changed { $0.length = 0 } == nil)
        #expect(changed { $0.length = Int.max } == nil)
        #expect(changed { $0.number = 9 } == nil)
        #expect(changed { $0.mediaType = "image/gif" } == nil)
        #expect(changed { $0.file = sessions.folder.appending(path: "gone.jsonl").path } == nil)
    }

    /// Sent while Claude worked: the message is an `attachment` line and its prompt is blocks.
    @Test func queuedMessageGetsItsImages() throws {
        let content = [#"{"type":"text","text":"Also this [Image #2]"}"#, block(png), block(jpeg)].joined(separator: ",")
        func queued(_ origin: String) -> String {
            #"{"type":"attachment","uuid":"a1","timestamp":"2026-11-13T09:38:03.000Z","attachment":{"type":"queued_command","prompt":[\#(content)],"imagePasteIds":[2,3],"origin":{"kind":"\#(origin)"}}}"#
        }
        let prompts = try sessions.prompts([user("Start"), reply("Working."), queued("human"), queued("agent"), reply("Done.")])
        #expect(prompts.map(\.text) == ["Start", "Also this [Image #2]"])
        let images = try #require(prompts.last?.images)
        #expect(images.map(\.number) == [2, 3])
        #expect(images.map(ConversationReader.imageData) == [png, jpeg])
        #expect(prompts.last?.textWithoutImages == "Also this")
    }

    @Test func linesWithoutAFileGetNoImages() {
        let lines = Transcript.lines(Data(user("Look [Image #1]", [block(png)], ids: "[1]").utf8))
        let entries = ConversationReader.entries(lines: lines)
        #expect(entries.first?.text == "Look [Image #1]")
        #expect(entries.first?.images == [])
    }
}

// MARK: - Codex

private func rolloutLine(_ type: String, _ payload: String, ts: String = "2026-11-13T09:38:00.000Z") -> String {
    #"{"timestamp":"\#(ts)","type":"\#(type)","payload":\#(payload)}"#
}

private func event(_ payload: String, ts: String = "2026-11-13T09:38:00.000Z") -> String {
    rolloutLine("event_msg", payload, ts: ts)
}

private let meta = rolloutLine("session_meta", #"{"id":"s1"}"#)
private let started = event(#"{"type":"task_started"}"#)
private let complete = event(#"{"type":"task_complete","duration_ms":4000}"#, ts: "2026-11-13T09:38:04.000Z")
private let answer = event(#"{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"Text","text":"Done."}]}}"#,
                           ts: "2026-11-13T09:38:03.000Z")

/// The `response_item` Codex writes for what the user sent.
private func sent(_ parts: [String]) -> String {
    rolloutLine("response_item", #"{"type":"message","role":"user","content":[\#(parts.joined(separator: ","))]}"#)
}

/// The `UserMessage` item that follows it.
private func userMessage(_ parts: [String]) -> String {
    event(#"{"type":"item_completed","item":{"type":"UserMessage","id":"i1","content":[\#(parts.joined(separator: ","))]}}"#)
}

private func inputText(_ s: String) -> String { #"{"type":"input_text","text":\#(json(s))}"# }
private func openTag(_ n: Int, _ path: String) -> String { inputText("<image name=[Image #\(n)] path=\"\(path)\">") }
private let closeTag = inputText("</image>")
private func inputImage(_ data: Data, type: String = "image/png") -> String {
    #"{"type":"input_image","image_url":"data:\#(type);base64,\#(data.base64EncodedString())","detail":"high"}"#
}
private func text(_ s: String) -> String { #"{"type":"text","text":\#(json(s)),"text_elements":[]}"# }
private func localImage(_ path: String) -> String { #"{"type":"local_image","path":\#(json(path))}"# }

@Suite struct CodexPastedImagesTests {
    private let sessions: Sessions
    private let shot = "/var/folders/qv/T/codex-clipboard-30f1.png"

    init() throws { sessions = try Sessions() }

    @Test func messageGetsItsImage() throws {
        let prompts = try sessions.prompts([
            meta, started,
            sent([inputText("Fix the header [Image #1]"), openTag(1, shot), inputImage(png), closeTag]),
            userMessage([text("Fix the header [Image #1]"), localImage(shot)]),
            answer, complete,
        ])
        try #require(prompts.count == 1)
        #expect(prompts[0].text == "Fix the header [Image #1]")
        #expect(prompts[0].textWithoutImages == "Fix the header")
        let images = prompts[0].images
        #expect(images.map(\.number) == [1])
        #expect(images.map(\.index) == [0])
        #expect(images.map(\.path) == [shot])
        #expect(images.map(\.mediaType) == ["image/png"])
        #expect(images.map(ConversationReader.imageData) == [png])
    }

    @Test func twoImagesKeepTheirOrder() throws {
        let other = "/var/folders/qv/T/codex-clipboard-77aa.jpg"
        let prompts = try sessions.prompts([
            meta, started,
            sent([inputText("Compare"), openTag(1, shot), inputImage(png), closeTag,
                  openTag(2, other), inputImage(jpeg, type: "image/jpeg"), closeTag]),
            userMessage([text("Compare"), localImage(shot), localImage(other)]),
            answer, complete,
        ])
        let images = try #require(prompts.first?.images)
        #expect(images.map(\.number) == [1, 2])
        #expect(images.map(\.path) == [shot, other])
        #expect(images.map(\.mediaType) == ["image/png", "image/jpeg"])
        #expect(images.map(ConversationReader.imageData) == [png, jpeg])
    }

    /// A real screenshot makes the line far larger than the 256 KB over which other `response_item` lines are skipped.
    @Test func hugeImageLineIsStillRead() throws {
        let big = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let line = sent([inputText("Big one"), openTag(1, shot), inputImage(big), closeTag])
        #expect(line.utf8.count > 256 << 10)
        let prompts = try sessions.prompts([meta, started, line, userMessage([text("Big one"), localImage(shot)]), answer, complete])
        let images = try #require(prompts.first?.images)
        #expect(images.map(\.number) == [1])
        #expect(images.map(ConversationReader.imageData) == [big])
        #expect(Transcript.lines(Data(line.utf8)).isEmpty)
    }

    @Test func wrapperTextNeverShowsInThePrompt() throws {
        let prompts = try sessions.prompts([
            meta, started,
            userMessage([text("Fix the header"), text("<image name=[Image #1] path=\"\(shot)\">"), text("</image>")]),
            answer, complete,
        ])
        #expect(prompts.map(\.text) == ["Fix the header"])
        #expect(prompts.first?.images == [])
    }

    @Test func onlyImagesStillMakeAPrompt() throws {
        let prompts = try sessions.prompts([
            meta, started,
            sent([openTag(1, shot), inputImage(png), closeTag]),
            userMessage([text(""), localImage(shot)]),
            answer, complete,
        ])
        #expect(prompts.map(\.text) == ["[Image #1]"])
        #expect(prompts.first?.textWithoutImages == "")
        #expect(prompts.first?.images.map(ConversationReader.imageData) == [png])
    }

    /// The line before a message must be its own: another message's images are never shown under it.
    @Test func imagesOfAnotherMessageAreNotTaken() throws {
        let prompts = try sessions.prompts([
            meta, started,
            sent([inputText("First"), openTag(1, shot), inputImage(png), closeTag]),
            userMessage([text("First"), localImage(shot)]),
            userMessage([text("Second, its own line is missing"), localImage("/tmp/other.png")]),
            sent([inputText("Third"), openTag(1, shot), inputImage(png), closeTag]),
            userMessage([text("Third names another file"), localImage("/tmp/other.png")]),
            sent([inputText("Fourth"), openTag(1, shot), inputImage(png), closeTag]),
            userMessage([text("Fourth lists no image")]),
            answer, complete,
        ])
        #expect(prompts.map(\.images.count) == [1, 0, 0, 0])
    }

    @Test(arguments: [
        #"{"type":"input_image"}"#,
        #"{"type":"input_image","image_url":7}"#,
        #"{"type":"input_image","image_url":"https://example.com/a.png"}"#,
        #"{"type":"input_image","image_url":"data:image/png,plain"}"#,
        #"{"type":"input_image","image_url":"data:image/png;base64,"}"#,
        #"{"type":"input_image","image_url":"data:image/png;base64,not base64!!"}"#,
    ])
    func malformedPartGivesNoImage(bad: String) throws {
        let prompts = try sessions.prompts([
            meta, started,
            sent([inputText("Broken"), openTag(1, shot), bad, closeTag]),
            userMessage([text("Broken"), localImage(shot)]),
            answer, complete,
        ])
        #expect(prompts.map(\.text) == ["Broken"])
        #expect(prompts.first?.images == [])
    }

    @Test func imageWithoutATagHasNoNumber() throws {
        let prompts = try sessions.prompts([
            meta, started,
            sent([inputText("Pasted as a URL"), inputImage(png)]),
            userMessage([text("Pasted as a URL"), #"{"type":"image","image_url":"data:image/png;base64,AAAA"}"#]),
            answer, complete,
        ])
        let images = try #require(prompts.first?.images)
        #expect(images.map(\.number) == [nil])
        #expect(images.map(\.path) == [nil])
        #expect(images.map(ConversationReader.imageData) == [png])
    }

    @Test(arguments: [
        ("<image name=[Image #1] path=\"/tmp/a b.png\">", 1, "/tmp/a b.png"),
        ("  <image name=[Image #12]>\n", 12, nil),
        ("<image path=\"/tmp/a.png\">", nil, "/tmp/a.png"),
        ("<image>", nil, nil),
    ] as [(String, Int?, String?)])
    func tagIsRead(text: String, number: Int?, path: String?) throws {
        let tag = try #require(CodexImageTag(text))
        #expect(tag.number == number)
        #expect(tag.path == path)
        #expect(CodexImageTag.isWrapper(text))
    }

    @Test(arguments: ["", "</image>", "<images>", "<image name=[Image #1]", "Look at <image>", "<imagename=[Image #1]>"])
    func otherTextIsNoTag(text: String) {
        #expect(CodexImageTag(text) == nil)
    }
}

// MARK: - The prompt's text

@Suite struct PastedImageTextTests {
    private func images(_ numbers: [Int?]) -> [ConversationImage] {
        numbers.enumerated().map { ConversationImage(file: "/tmp/s.jsonl", offset: 0, length: 10, index: $0, number: $1) }
    }

    @Test(arguments: [
        ("Match this [Image #7]", [7], "Match this"),
        ("[Image #7] Match this", [7], "Match this"),
        ("Match [Image #7] this", [7], "Match this"),
        ("Match this [Image #7].", [7], "Match this."),
        ("Match [Image #7], then stop", [7], "Match, then stop"),
        ("[Image #7] [Image #8] fix both", [7, 8], "fix both"),
        ("fix both [Image #7] [Image #8]", [7, 8], "fix both"),
        ("[Image #7]", [7], ""),
        ("First line [Image #7]\nSecond line", [7], "First line\nSecond line"),
        ("First line\n[Image #7]\nSecond line", [7], "First line\nSecond line"),
        ("First line\n\n[Image #7] Second line", [7], "First line\n\nSecond line"),
        ("Code:\n    let  a = 1 [Image #7]", [7], "Code:\n    let  a = 1"),
        // A placeholder whose image wasn't found stays.
        ("Match this [Image #7] and [Image #9]", [7], "Match this and [Image #9]"),
        ("Match this [Image #70]", [7], "Match this [Image #70]"),
        ("Match this [Image #7", [7], "Match this [Image #7"),
        ("Match this [Image #]", [7], "Match this [Image #]"),
        ("Match this [Pasted text #7]", [7], "Match this [Pasted text #7]"),
        ("Match this [Image #7]", [], "Match this [Image #7]"),
        ("Match this [Image #7]", [nil], "Match this [Image #7]"),
    ] as [(String, [Int?], String)])
    func foundPlaceholdersGo(text: String, numbers: [Int?], expected: String) {
        #expect(ConversationReader.text(text, without: images(numbers)) == expected)
        let entry = ConversationEntry(id: "p", kind: .prompt, text: text, images: images(numbers))
        #expect(entry.textWithoutImages == expected)
    }

    @Test func entryWithoutImagesIsAsBefore() {
        let entry = ConversationEntry(id: "p", kind: .prompt, text: "Plain")
        #expect(entry.images == [])
        #expect(entry.textWithoutImages == "Plain")
    }
}
