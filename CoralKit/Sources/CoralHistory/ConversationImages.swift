import CoralKit
import Foundation

/// Pasted images in session files (T5.7). A page names each image a prompt carries (`ConversationEntry.images`)
/// by where its line sits in the file; the bytes are read only when asked (`ConversationReader.imageData`), so a
/// page never keeps a payload. Claude Code: `image` blocks of a user line (or of a message queued while it worked,
/// an `attachment` line), numbered by `imagePasteIds`. Codex: the `input_image` parts of a user `response_item`,
/// each after an `<image name=[Image #1] path="…">` text part.
enum PastedImages {
    /// One image as its line holds it: the payload still as base64 text, and what the line says about it.
    struct Slot {
        var base64: Substring
        var mediaType: String?
        var number: Int?
        var path: String?
    }

    /// Where a page's lines sit in their file.
    struct Source {
        var path: String
        /// One per line, in the lines' order.
        var spans: [Transcript.LineSpan]

        /// The images of line `i` as references into the file. Nil when the line isn't a user's message (`slots`).
        func images(_ line: JSONValue, at i: Int) -> [ConversationImage]? {
            guard spans.indices.contains(i), let slots = PastedImages.slots(line) else { return nil }
            return slots.enumerated().compactMap { index, slot in
                guard let slot, looksBase64(slot.base64) else { return nil }
                return ConversationImage(file: path, offset: spans[i].offset, length: spans[i].length, index: index,
                                         number: slot.number, mediaType: slot.mediaType, path: slot.path)
            }
        }
    }

    /// Every image of a user's line, in order; nil in the place of one whose payload isn't base64 in the line (a
    /// missing source, a web URL), so the places stay the same on every read. Nil when the line isn't a user's
    /// message in a shape Coral knows.
    static func slots(_ line: JSONValue) -> [Slot?]? {
        let holder: JSONValue?, content: JSONValue?
        switch line["type"]?.string {
        case "response_item": return codexSlots(line["payload"])
        case "user": (holder, content) = (line, line["message"]?["content"])
        case "attachment" where line["attachment"]?["type"]?.string == "queued_command":
            (holder, content) = (line["attachment"], line["attachment"]?["prompt"])
        default: return nil
        }
        guard let blocks = content?.array else { return nil }
        let ids = holder?["imagePasteIds"]?.array ?? []
        var slots: [Slot?] = []
        for block in blocks where block["type"]?.string == "image" {
            let id = slots.count < ids.count ? number(ids[slots.count]) : nil
            let source = block["source"]
            guard source?["type"]?.string == "base64", let data = source?["data"]?.string else {
                slots.append(nil)
                continue
            }
            slots.append(Slot(base64: data[...], mediaType: mediaType(source?["media_type"]?.string), number: id))
        }
        return slots
    }

    private static func codexSlots(_ payload: JSONValue?) -> [Slot?]? {
        guard payload?["type"]?.string == "message", payload?["role"]?.string == "user" else { return nil }
        var slots: [Slot?] = []
        // The text part right before an image says its number and path.
        var tag: CodexImageTag?
        for part in payload?["content"]?.array ?? [] {
            switch part["type"]?.string {
            case "input_image":
                if let url = part["image_url"]?.string, let (type, data) = dataURL(url) {
                    slots.append(Slot(base64: data, mediaType: type, number: tag?.number, path: tag?.path))
                } else {
                    slots.append(nil)
                }
                tag = nil
            default:
                tag = part["text"]?.string.flatMap(CodexImageTag.init)
            }
        }
        return slots
    }

    /// `data:image/png;base64,…`: the media type and the base64 text. Nil for any other URL.
    static func dataURL(_ url: String) -> (mediaType: String?, base64: Substring)? {
        guard url.hasPrefix("data:"), let comma = url.prefix(200).firstIndex(of: ",") else { return nil }
        let meta = url[url.index(url.startIndex, offsetBy: 5)..<comma]
        guard meta.hasSuffix(";base64") else { return nil }
        return (mediaType(meta.split(separator: ";").first.map(String.init)), url[url.index(after: comma)...])
    }

    private static func mediaType(_ s: String?) -> String? {
        guard let s, s.hasPrefix("image/"), s.count <= 100 else { return nil }
        return s
    }

    /// A paste number as the line writes it: a whole number from 1.
    private static func number(_ v: JSONValue) -> Int? {
        guard case .number(let d) = v, d >= 1, d < 1e9, d == d.rounded() else { return nil }
        return Int(d)
    }

    /// Cheap check on a payload's start, so a page doesn't name what can't be an image. The whole payload is
    /// checked only when it is read.
    static func looksBase64(_ s: Substring) -> Bool {
        !s.isEmpty && s.utf8.prefix(64).allSatisfy { c in
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 43 || c == 47 || c == 61
        }
    }
}

/// The text part Codex writes before a pasted image: `<image name=[Image #1] path="/tmp/a.png">`. The name and
/// the path can each be missing.
struct CodexImageTag: Equatable {
    var number: Int?
    var path: String?

    static let closing = "</image>"

    init?(_ text: String) {
        guard text.utf8.count <= 4096 else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("<image"), t.hasSuffix(">") else { return nil }
        let body = t.dropFirst(6).dropLast()
        guard body.isEmpty || body.first?.isWhitespace == true, !body.contains("<") else { return nil }
        if let name = body.range(of: "name=[Image #") {
            let digits = body[name.upperBound...].prefix { ("0"..."9").contains($0) }
            if digits.count <= 9, body[name.upperBound...].dropFirst(digits.count).hasPrefix("]") { number = Int(digits) }
        }
        if let open = body.range(of: "path=\""), let close = body.lastIndex(of: "\""), close >= open.upperBound {
            let found = String(body[open.upperBound..<close])
            if !found.isEmpty { path = found }
        }
    }

    /// The opening or the closing text part around a pasted image: never part of what the user wrote.
    static func isWrapper(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) == closing || CodexImageTag(text) != nil
    }
}

extension ConversationReader {
    /// The longest line read for one image.
    static let imageLineMax = 64 << 20

    /// One pasted image's bytes, read from its session file now: the image's line only, decoded on the spot.
    /// Blocking file work, so call it off the main thread. Nil when the file is gone or no longer holds that
    /// image there, or the payload isn't valid base64.
    public static func imageData(_ image: ConversationImage) -> Data? {
        guard image.index >= 0, image.length > 0, image.length <= imageLineMax,
              let handle = FileHandle(forReadingAtPath: image.file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: image.offset)) != nil,
              let bytes = try? handle.read(upToCount: image.length), bytes.count == image.length,
              let line = try? JSONDecoder().decode(JSONValue.self, from: bytes),
              let slots = PastedImages.slots(line), image.index < slots.count, let slot = slots[image.index],
              // The file changed under the reference: better no image than another one.
              slot.number == image.number, slot.mediaType == image.mediaType,
              let data = Data(base64Encoded: String(slot.base64)), !data.isEmpty else { return nil }
        return data
    }

    /// The prompt without the placeholders of the images found for it: "Match this [Image #7]" reads "Match this"
    /// when image 7 is among `images`. The space a placeholder leaves is closed, and a line that held nothing else
    /// goes. A placeholder whose image wasn't found stays.
    public static func text(_ text: String, without images: [ConversationImage]) -> String {
        let placeholders = Set(images.compactMap(\.placeholder))
        let lead = "[Image #"
        guard !placeholders.isEmpty, text.contains(lead) else { return text }
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" }
        var out = ""
        var rest = text[...]
        while let open = rest.range(of: lead) {
            let after = rest[open.upperBound...]
            let digits = after.prefix { ("0"..."9").contains($0) }
            guard after.dropFirst(digits.count).hasPrefix("]"), placeholders.contains(lead + digits + "]") else {
                out += rest[..<open.upperBound]
                rest = after
                continue
            }
            out += rest[..<open.lowerBound]
            rest = after.dropFirst(digits.count + 1)
            if let next = rest.first, isSpace(next), out.last?.isWhitespace ?? true {
                rest = rest.drop(while: isSpace)
            } else if let last = out.last, isSpace(last), rest.first.map({ $0.isNewline || ".,;:!?)".contains($0) }) ?? true {
                while let last = out.last, isSpace(last) { out.removeLast() }
            }
            // The placeholder was the whole line.
            if out.last?.isNewline ?? true, rest.first?.isNewline == true { rest = rest.dropFirst() }
        }
        out += rest
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension ConversationEntry {
    /// A prompt's text without the placeholders of its `images` (`ConversationReader.text(_:without:)`).
    public var textWithoutImages: String { ConversationReader.text(text, without: images) }
}
