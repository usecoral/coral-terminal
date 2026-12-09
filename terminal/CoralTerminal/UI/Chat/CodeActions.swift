import AppKit
import CoralKit
import os
import SwiftUI
import UniformTypeIdentifiers

/// What a code block, a step line and the Markdown pane can do in the window (screen 11, T5.4): the open tab's
/// own actions, put in the environment by the canvas. Absent (renders, the island's copy of a reply): Copy only.
@MainActor
struct CodeActions {
    /// The full path of a file this session's agent wrote whose text is the block's, nil when none is.
    var file: (CodeContent) -> String?
    /// A Copy went through: `lines` lines, exactly as written.
    var copied: (_ lines: Int) -> Void
    /// Opens a file in the app macOS picks for it.
    var open: (String) -> Void
    /// Types `command` into a new Terminal beside the tab, in its folder, without running it.
    var runInShell: (String) -> Void
    /// Shows a file on the right.
    var showFile: (String) -> Void
    /// Whether this file (as the transcript names it) shows on the right now.
    var isFileShown: (String) -> Bool
    /// The full path of a file a reply names in code style (`docs/TEST.md`), when it exists.
    var mention: (String) -> String?
    /// What a sql block's Open and Run on… do (SB4). nil: not from here.
    var sql: SQLBlockActions? = nil
}

private struct CodeActionsKey: EnvironmentKey {
    static let defaultValue: CodeActions? = nil
}

extension EnvironmentValues {
    var codeActions: CodeActions? {
        get { self[CodeActionsKey.self] }
        set { self[CodeActionsKey.self] = newValue }
    }
}

extension CodeContent {
    /// Fence words for a shell, where Run in shell shows.
    nonisolated static let shellLanguages: Set<String> = ["bash", "sh", "zsh", "shell", "console", "fish", "shellsession"]

    /// A block Run in shell can take: a shell fence, plain text and not a diff, drawing or table of columns.
    var runsInShell: Bool {
        guard kind == .text, let language else { return false }
        return Self.shellLanguages.contains(language)
    }

    /// A block the SQL editor can take (SQ1).
    var opensInSQLEditor: Bool {
        guard kind == .text, let language else { return false }
        return SQLScan.languages.contains(language) && SQLScan.isOffered(text)
    }

    /// The text as the shell gets it: a console block's "$ " prompts taken off, no blank lines around.
    var shellCommand: String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            line.hasPrefix("$ ") ? line.dropFirst(2) : line
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// How many lines Copy takes.
    var lineCount: Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }
}

/// Code blocks and the files the agent wrote: which block is a written file's text, so the block can name the file
/// and open it, and Copy takes the file's own bytes. Read off the main thread when a page loads.
enum CodeFiles {
    /// At most this many written files are read per page, each at most `maxBytes`.
    nonisolated static let maxFiles = 40
    nonisolated static let maxBytes = 256 * 1024

    /// Each block's text (as the block holds it) mapped to the written file whose text it is. Only absolute paths
    /// to regular files are read; a file and a block match when they're equal apart from line breaks at either end.
    nonisolated static func match(_ items: [ChatItem], also mentioned: [String] = []) -> [String: String] {
        let blocks = items.flatMap(\.blocks).compactMap { block -> String? in
            if case .code(let code) = block, code.kind == .text { return code.text }
            return nil
        }
        guard !blocks.isEmpty else { return [:] }
        var paths: [String] = []
        for item in items where item.entry.kind == .steps {
            for step in item.entry.steps where step.kind == .edit {
                guard let path = step.path, path.hasPrefix("/"), !paths.contains(path) else { continue }
                paths.append(path)
            }
        }
        // Files the replies name count too: an agent may write with a shell command, which leaves no edit step.
        for path in mentioned where !paths.contains(path) { paths.append(path) }
        var byText: [String: String] = [:]
        for path in paths.suffix(maxFiles) {
            guard let text = cachedText(path) else { continue }
            byText[text.trimmingCharacters(in: .newlines)] = path
        }
        var out: [String: String] = [:]
        for block in blocks {
            if let path = byText[block.trimmingCharacters(in: .newlines)] { out[block] = path }
        }
        return out
    }

    /// Words in a reply that may name a file, in order, each once: code spans (`docs/TEST.md`) and plain or bold words
    /// with a slash or a file extension (**docs/TEST.md**, test.sql), with the punctuation around them taken off.
    /// Web addresses, numbers like 2.5 and ellipses are left out; whether each is a file is for the caller to check.
    nonisolated static func fileNames(in text: String) -> [String] {
        var out: [String] = []
        func add(_ raw: Substring) {
            let around = CharacterSet(charactersIn: "`*_()[]{}<>\"'“”‘’,;:!?").union(.whitespaces)
            var name = String(raw)
            // Marks and a sentence's last dot can nest ("`docs/TEST.md`."): take them off until none is left.
            while true {
                var next = name.trimmingCharacters(in: around)
                while next.hasSuffix(".") { next.removeLast() }
                if next == name { break }
                name = next
            }
            guard name.count > 2, name.count < 300, !name.contains("://"), !name.hasPrefix("www."),
                  !name.contains(".."), name.contains(where: \.isLetter), !out.contains(name) else { return }
            let ext = (name as NSString).pathExtension
            let hasExt = !ext.isEmpty && ext.count <= 10 && ext.allSatisfy { $0.isLetter || $0.isNumber }
                && ext.contains(where: \.isLetter)
            // "e.g" and "i.e" aren't files: a name with no folder needs at least two letters before its extension.
            let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
            guard name.contains("/") || (hasExt && base.count >= 2) else { return }
            out.append(name)
        }
        for word in text.split(whereSeparator: { $0.isWhitespace }) where word.count < 400 {
            add(word)
        }
        return out
    }

    /// At most this many names are looked up per page.
    nonisolated static let maxMentions = 120

    /// Names the replies write in code style that are files on this Mac (`docs/TEST.md`, `/etc/hosts`), by the name
    /// as written: its full path, relative names in `folder`. Something with a dot or a slash, no spaces.
    nonisolated static func mentions(_ items: [ChatItem], folder: String?) -> [String: String] {
        var names: [(name: String, hints: [String])] = []
        for item in items where item.entry.kind == .reply {
            let found = fileNames(in: item.entry.text)
            // Folders the reply names ("migrations/"): a bare file name under them is looked for there first.
            let hints = found.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }
            for name in found where !names.contains(where: { $0.name == name }) { names.append((name, hints)) }
        }
        var out: [String: String] = [:]
        for (name, hints) in names.suffix(maxMentions) {
            let trimmed = name.hasSuffix("/") ? String(name.dropLast()) : name
            guard folder != nil || trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else { continue }
            let path = TextOpener.resolve(trimmed, folder: folder)
            if path.hasPrefix("/"),
               (try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out[name] = path
            } else if let folder, !name.hasSuffix("/"), let found = FileFinder.find(trimmed, in: folder, hints: hints) {
                out[name] = found
            }
        }
        return out
    }

    /// Each written file's trimmed text by path, with the date and size it was read at: a live session reads its page
    /// again every few seconds, and a file that didn't change isn't read again.
    private nonisolated static let cache = OSAllocatedUnfairLock(initialState: [String: (Date, Int, String?)]())

    /// `read`, trimmed of line breaks at either end, from the cache while the file's date and size hold.
    nonisolated static func cachedText(_ path: String) -> String? {
        let values = try? URL(filePath: path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let date = values?.contentModificationDate, let size = values?.fileSize else { return nil }
        if let hit = cache.withLock({ $0[path] }), hit.0 == date, hit.1 == size { return hit.2 }
        let text = read(path)?.trimmingCharacters(in: .newlines)
        cache.withLock { cache in
            if cache.count > 500 { cache.removeAll() }
            cache[path] = (date, size, text)
        }
        return text
    }

    /// A regular file's text, when it's small enough and UTF-8.
    nonisolated static func read(_ path: String) -> String? {
        let url = URL(filePath: path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What Copy puts on the clipboard: the written file's own bytes while it still holds the block's text (so a
    /// copied migration is the file to the byte), else the block as the agent wrote it.
    nonisolated static func copyText(_ code: String, file: String?) -> String {
        guard let file, let text = read(file),
              text.trimmingCharacters(in: .newlines) == code.trimmingCharacters(in: .newlines) else { return code }
        return text
    }
}

/// Puts text on the general clipboard as plain text.
@MainActor
enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Opens a file as text: in the app macOS uses for plain text (the user's editor), never the file's own default.
/// An agent-written `.command`, `.app` or script would otherwise run on a click; this way it only ever opens to read.
@MainActor
enum TextOpener {
    static func open(_ path: String) {
        let url = URL(filePath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }
        if let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// A path from the transcript as a full path: relative ones sit in the agent's folder.
    nonisolated static func resolve(_ path: String, folder: String?) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~/") { return (path as NSString).expandingTildeInPath }
        guard let folder else { return path }
        return URL(filePath: folder).appending(path: path).standardizedFileURL.path
    }
}

/// Finds a file by its bare name ("long.sql") in a project when the name alone doesn't resolve: agents write a file's
/// name under its folder's heading, or as a short link. Only a single match counts; never on the main thread.
enum FileFinder {
    /// Folders never searched: dependencies, build output, version control.
    nonisolated static let skipped: Set<String> = ["node_modules", ".git", ".build", "build", "dist", "DerivedData",
                                                   "Pods", ".next", "target", "vendor", ".venv", "venv", "__pycache__"]
    /// At most this many entries are looked at per search.
    nonisolated static let maxEntries = 20_000

    private nonisolated static let cache = OSAllocatedUnfairLock(initialState: [String: (Date, String?)]())

    /// The one file named `name` under `folder`, first in `hints` (folders the text names, relative), else nil when
    /// there's none or more than one. Results are kept for 30 s.
    nonisolated static func find(_ name: String, in folder: String, hints: [String] = []) -> String? {
        guard !name.contains("/"), !name.isEmpty else { return nil }
        for hint in hints {
            let path = URL(filePath: folder).appending(path: hint).appending(path: name).standardizedFileURL.path
            if isFile(path) { return path }
        }
        let key = folder + "\u{0}" + name
        if let hit = cache.withLock({ $0[key] }), Date().timeIntervalSince(hit.0) < 30 { return hit.1 }
        let found = search(name, in: folder)
        cache.withLock { cache in
            if cache.count > 2000 { cache.removeAll() }
            cache[key] = (Date(), found)
        }
        return found
    }

    private nonisolated static func search(_ name: String, in folder: String) -> String? {
        // Paths come back relative to `folder`, so the match is under the folder as given (never /private/var for /var).
        guard let walk = FileManager.default.enumerator(atPath: folder) else { return nil }
        var match: String?
        var seen = 0
        while let relative = walk.nextObject() as? String {
            seen += 1
            if seen > maxEntries { return nil }
            let last = (relative as NSString).lastPathComponent
            let isDirectory = walk.fileAttributes?[.type] as? FileAttributeType == .typeDirectory
            if isDirectory, last.hasPrefix(".") || skipped.contains(last) {
                walk.skipDescendants()
                continue
            }
            guard last == name, !isDirectory else { continue }
            let path = URL(filePath: folder).appending(path: relative).path
            guard isFile(path) else { continue }
            if match != nil { return nil }
            match = path
        }
        return match
    }

    private nonisolated static func isFile(_ path: String) -> Bool {
        (try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }
}
