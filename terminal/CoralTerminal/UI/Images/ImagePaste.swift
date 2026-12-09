import AppKit
import os

/// What ⌘V reads of a clipboard to tell an image from everything else (T5.7). `NSPasteboard` is one; tests pass
/// their own, so none ever touches the real clipboard.
protocol PasteClipboard {
    var types: [NSPasteboard.PasteboardType]? { get }
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    func data(forType type: NSPasteboard.PasteboardType) -> Data?
}

extension NSPasteboard: PasteClipboard {}

/// ⌘V with an image on the clipboard (T5.7): the image is saved in Coral Terminal's own folder and its path goes
/// into the tab in the image's place, which the agents turn into their own "[Image #N]" and a plain Terminal
/// shows as text. Pure, so tests pin the rules.
enum ImagePaste {
    static let log = Logger(subsystem: "app.usecoral.Terminal", category: "images")

    /// The image a paste would lose today: PNG or TIFF data on a clipboard with no text and no file. Text pastes
    /// as ever, and so does a file copied in Finder (its name, with its icon as the image).
    static func image(on clipboard: some PasteClipboard) -> Data? {
        let types = Set(clipboard.types ?? [])
        let files: Set<NSPasteboard.PasteboardType> = [.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")]
        guard types.isDisjoint(with: files) else { return nil }
        if let text = clipboard.string(forType: .string), !text.isEmpty { return nil }
        // PNG first: it is kept byte for byte, and a TIFF of the same picture is several times its size.
        for type in [NSPasteboard.PasteboardType.png, .tiff] where types.contains(type) {
            if let data = clipboard.data(forType: type), !data.isEmpty { return data }
        }
        return nil
    }

    /// The text to paste for the clipboard's image: the path of the file `save` made of it, escaped. nil when the
    /// clipboard holds no image alone, or the save failed (logged): the paste then goes on as it always did. A
    /// path with a line break or another control character in it is never pasted: no backslash makes one safe.
    static func text(on clipboard: some PasteClipboard, save: (Data) throws -> URL) -> String? {
        guard let data = image(on: clipboard) else { return nil }
        do {
            return text(forPaths: [try save(data).path])
        } catch {
            log.error("Couldn't save the pasted image: \(PastedImageStore.brief(error), privacy: .public)")
            return nil
        }
    }

    /// The one paste that hands image files to an agent: each path escaped, a single space between them, and
    /// nothing else (a path pasted together with other text stays text). nil for no paths, or when one holds a
    /// line break or another control character (logged): no backslash makes that safe to paste.
    static func text(forPaths paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        guard !paths.contains(where: { path in
            path.unicodeScalars.contains { $0 != "\t" && $0.properties.generalCategory == .control }
        }) else {
            log.error("Didn't paste an image's path: it holds a control character")
            return nil
        }
        return paths.map(escaped).joined(separator: " ")
    }

    /// `path` as one shell word, a backslash before every character a shell or an agent's prompt reads as more
    /// than itself (as Terminal and iTerm2 write a dropped file's path). Letters, digits and `/ . _ - + , : @ % =`
    /// stay, and so does everything outside ASCII. Control characters but the tab are left alone (`text` never
    /// hands over a path that holds one).
    static func escaped(_ path: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if needsEscape(scalar) { out.append("\\") }
            out.append(scalar)
        }
        return String(out)
    }

    private static let plain = Set("/._-+,:@%=".unicodeScalars)

    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9": return false
        case "\t": return true
        default: return scalar.value >= 0x20 && scalar.value != 0x7F && !plain.contains(scalar)
        }
    }
}
