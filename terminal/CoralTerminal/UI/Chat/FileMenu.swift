import AppKit
import SwiftUI

/// T5.13 (AC1): the `@` menu over the message box. Typing `@` lists the project's files and folders, best match
/// first, the typed letters in coral; files the agent changed this turn come first with their +/−. ↵ or Tab puts the
/// file in as a chip (`@path`, drawn as a pill by `ComposerFileChips`), which the agent reads as its own file mention.
/// The list follows `.gitignore`; files that usually hold secrets show only when typed in full, with a line saying so.
enum FileMenu {
    /// The `@word` the caret is in: its range in the text (UTF-16, the `@` included) and the word after the `@`.
    struct Query: Equatable {
        var range: NSRange
        var word: String
    }

    /// The `@` word ending at or running through `caret`, when the `@` starts the text or follows a space; nil
    /// otherwise (an email address, no `@`).
    static func query(in text: String, caret: Int) -> Query? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        var start = caret
        while start > 0 {
            let c = ns.character(at: start - 1)
            if c == 0x40 { break }   // @
            if isSpace(c) { return nil }
            start -= 1
        }
        guard start > 0, ns.character(at: start - 1) == 0x40 else { return nil }
        let at = start - 1
        guard at == 0 || isSpace(ns.character(at: at - 1)) else { return nil }
        var end = caret
        while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
        guard end - at <= 201 else { return nil }
        let word = ns.substring(with: NSRange(location: start, length: caret - start))
        return Query(range: NSRange(location: at, length: end - at), word: word)
    }

    private static func isSpace(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0xa0
    }

    /// One file or folder in the project, its lowercased forms kept so a letter typed ranks 10,000 files at once.
    struct Entry: Sendable, Equatable {
        /// From the project's folder, "/" between parts; a folder has no "/" at its end.
        var path: String
        var folder: Bool
        var name: String
        /// The folder it is in, from the project's ("" at the top).
        var parent: String
        fileprivate var lowerName: String
        fileprivate var lowerPath: String

        init(path: String, folder: Bool) {
            self.path = path
            self.folder = folder
            let slash = path.lastIndex(of: "/")
            name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            parent = slash.map { String(path[..<$0]) } ?? ""
            lowerName = name.lowercased()
            lowerPath = path.lowercased()
        }
    }

    struct Row: Identifiable, Equatable {
        var entry: Entry
        /// Offsets into the name of the letters that matched, for coral.
        var hits: [Int]
        /// Lines added and removed this turn, for a file the agent changed.
        var changes: (added: Int, removed: Int)?
        /// A file that usually holds secrets: shown only when typed in full, with a line saying so.
        var secret: Bool

        var id: String { (entry.folder ? "d:" : "f:") + entry.path }

        static func == (a: Row, b: Row) -> Bool {
            a.entry == b.entry && a.hits == b.hits && a.changes?.added == b.changes?.added
                && a.changes?.removed == b.changes?.removed && a.secret == b.secret
        }
    }

    struct Result: Equatable {
        var files: [Row]
        var folders: [Row]
        /// How many files match, of how many there are.
        var matched: Int
        var total: Int

        var rows: [Row] { files + folders }
    }

    static let limit = 40

    /// The rows for `word`: matching files (changed ones first, then by how well they match, then the shorter path),
    /// then matching folders. `changed`: this turn's changes by path.
    static func result(word: String, entries: [Entry], changed: [String: (added: Int, removed: Int)]) -> Result {
        let q = word.lowercased()
        var files: [(Row, Int)] = []
        var folders: [(Row, Int)] = []
        var total = 0
        for entry in entries {
            if !entry.folder { total += 1 }
            let secret = !entry.folder && isSecret(entry.lowerName)
            if secret, q != entry.lowerName, q != entry.lowerPath { continue }
            guard let (score, hits) = match(q, entry) else { continue }
            let row = Row(entry: entry, hits: hits, changes: entry.folder ? nil : changed[entry.path], secret: secret)
            if entry.folder { folders.append((row, score)) } else { files.append((row, score)) }
        }
        func ordered(_ rows: [(Row, Int)]) -> [Row] {
            rows.sorted { a, b in
                let ac = a.0.changes != nil, bc = b.0.changes != nil
                if ac != bc { return ac }
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.entry.path.count != b.0.entry.path.count { return a.0.entry.path.count < b.0.entry.path.count }
                return a.0.entry.path < b.0.entry.path
            }.map(\.0)
        }
        let matchedFiles = ordered(files)
        let shownFiles = Array(matchedFiles.prefix(limit))
        let shownFolders = Array(ordered(folders).prefix(max(limit - shownFiles.count, 0)).prefix(8))
        return Result(files: shownFiles, folders: shownFolders, matched: matchedFiles.count, total: total)
    }

    /// How well `q` (lowercased) matches: 0 the whole name, 1 its start, 2 inside it, 3 its letters in order, 4 the
    /// path (a word with "/"); nil when it doesn't. With the name's letters that matched.
    private static func match(_ q: String, _ entry: Entry) -> (Int, [Int])? {
        if q.isEmpty { return (entry.parent.isEmpty ? 0 : 1, []) }
        let name = entry.lowerName
        if name == q { return (0, Array(0..<name.count)) }
        if name.hasPrefix(q) { return (1, Array(0..<q.count)) }
        if let range = name.range(of: q) {
            let start = name.distance(from: name.startIndex, to: range.lowerBound)
            return (2, Array(start..<(start + q.count)))
        }
        if q.contains("/") {
            guard entry.lowerPath.contains(q) else { return nil }
            return (4, [])
        }
        var hits: [Int] = []
        var wanted = q.startIndex
        for (i, c) in name.enumerated() where wanted < q.endIndex && c == q[wanted] {
            hits.append(i)
            wanted = q.index(after: wanted)
        }
        return wanted == q.endIndex ? (3, hits) : nil
    }

    /// Names that usually hold keys or tokens: `.env` and its kin, keys and certificates (Apple's `.p8` too), SSH
    /// keys, the npm and netrc login files, and credentials files (`credentials`, `credentials.json`).
    static func isSecret(_ lowerName: String) -> Bool {
        lowerName == ".env" || lowerName.hasPrefix(".env.") || lowerName.hasPrefix("id_")
            || lowerName == ".npmrc" || lowerName == ".netrc" || lowerName.hasPrefix("credentials")
            || [".pem", ".key", ".p12", ".pfx", ".p8"].contains { lowerName.hasSuffix($0) }
    }

    /// What goes in the box for `entry`: `@path ` (a folder ends in "/"), in quotes when it has a space.
    static func chip(for entry: Entry) -> String {
        let path = entry.folder ? entry.path + "/" : entry.path
        return (path.contains { $0.isWhitespace } ? "@\"\(path)\"" : "@\(path)") + " "
    }
}

/// The project's files and folders, read once per folder and again when older than `fresh`. A git repository's come
/// from git (tracked and untracked, `.gitignore` followed); any other folder's from a walk that skips hidden folders
/// and `node_modules`.
@MainActor
final class ProjectFiles {
    static let shared = ProjectFiles()
    static let fresh: TimeInterval = 20
    /// The most a folder that isn't a repository is walked for.
    nonisolated static let walkLimit = 20_000

    private var cache: [String: (read: Date, entries: [FileMenu.Entry], paths: Set<String>)] = [:]
    private var reading: Set<String> = []

    /// What is known for `folder` now (maybe old); a read starts when there is nothing or it is old, and `ready` is
    /// called when it lands.
    func entries(for folder: String, ready: @escaping @MainActor () -> Void) -> [FileMenu.Entry]? {
        #if DEBUG
        // `-SampleFilesFolder PATH`: every project lists that folder (renders of the sample workspace).
        let folder = LaunchArgument.string("SampleFilesFolder") ?? folder
        #endif
        let known = cache[folder]
        if known == nil || Date().timeIntervalSince(known!.read) > Self.fresh, !reading.contains(folder) {
            reading.insert(folder)
            Task {
                let paths = await GitChanges.projectFiles(folder) ?? Self.walk(folder)
                let (entries, known) = await Task.detached(priority: .userInitiated) {
                    let entries = Self.entries(paths)
                    return (entries, Set(entries.map(\.path)))
                }.value
                cache[folder] = (Date(), entries, known)
                reading.remove(folder)
                ready()
            }
        }
        return known?.entries
    }

    /// Every file and folder path read for `folder` so far (maybe old); nil before the first read. The chips check
    /// against it instead of the disk on each key.
    func knownPaths(for folder: String) -> Set<String>? {
        cache[folder]?.paths
    }

    /// Files, then every folder they are in.
    nonisolated static func entries(_ paths: [String]) -> [FileMenu.Entry] {
        var folders = Set<String>()
        var out: [FileMenu.Entry] = []
        out.reserveCapacity(paths.count)
        for path in paths where !path.isEmpty && !path.hasPrefix("/") {
            out.append(FileMenu.Entry(path: path, folder: false))
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, folders.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        out += folders.sorted().map { FileMenu.Entry(path: $0, folder: true) }
        return out
    }

    nonisolated private static func walk(_ folder: String) -> [String] {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var out: [String] = []
        let prefix = root.standardizedFileURL.path + "/"
        while let url = walker.nextObject() as? URL, out.count < walkLimit {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isFolder {
                if url.lastPathComponent == "node_modules" { walker.skipDescendants() }
                continue
            }
            let path = url.standardizedFileURL.path
            if path.hasPrefix(prefix) { out.append(String(path.dropFirst(prefix.count))) }
        }
        return out
    }
}

/// The menu (Figma AC1): "Files in <project>" and how many match, the files, then Folders, and the keys.
struct FileMenuView: View {
    let result: FileMenu.Result
    let selection: Int
    let projectName: String?
    let agentName: String
    let pick: (FileMenu.Row) -> Void

    static let maxHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Files in \(projectName ?? "this project")")
                Spacer(minLength: 8)
                Text("\(result.matched) of \(result.total)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if result.rows.isEmpty {
                Text("No file matches")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(result.files) { row in item(row) }
                            if !result.folders.isEmpty {
                                Text("Folders")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(result.folders) { row in item(row) }
                            }
                        }
                    }
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: Self.maxHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selection) { _, now in
                        let rows = result.rows
                        guard rows.indices.contains(now) else { return }
                        proxy.scrollTo(rows[now].id)
                    }
                }
            }
            HStack(spacing: 16) {
                Text("↑↓ move")
                Text("↵ or Tab add")
                Text("esc close")
            }
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Arrow keys move, Return or Tab adds the file, Escape closes")
        }
        .padding(9)
        .floatingCard(cornerRadius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files")
    }

    private func item(_ row: FileMenu.Row) -> some View {
        let index = result.rows.firstIndex(of: row) ?? 0
        return FileRowView(row: row, selected: index == selection, agentName: agentName) { pick(row) }
            .id(row.id)
    }
}

private struct FileRowView: View {
    let row: FileMenu.Row
    let selected: Bool
    let agentName: String
    let pick: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Icon(row.entry.folder ? .folder : .file, size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                    title
                    if !row.entry.parent.isEmpty {
                        Text(row.entry.parent)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    if let changes = row.changes {
                        HStack(spacing: 6) {
                            Text("+\(changes.added)").foregroundStyle(AskStyle.diffAdded)
                            Text("−\(changes.removed)").foregroundStyle(AskStyle.diffRemoved)
                        }
                        .font(TypeScale.mono(11.5))
                        .fixedSize()
                    }
                }
                if row.secret {
                    Text("\(agentName) will read the secrets inside.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.coralText)
                        .padding(.leading, 26)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 30)
            .background(Theme.overlay(selected ? 0.08 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 8))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.10), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: selected)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The name in the terminal's kind of type, the matched letters in coral.
    private var title: some View {
        let name = row.entry.name + (row.entry.folder ? "/" : "")
        let hits = Set(row.hits)
        var text = AttributedString()
        for (i, c) in name.enumerated() {
            var piece = AttributedString(String(c))
            piece.foregroundColor = hits.contains(i) ? Theme.coralText : Theme.textPrimary
            text += piece
        }
        return Text(text)
            .font(TypeScale.mono(13))
            .lineLimit(1)
            .fixedSize()
    }

    private var spoken: String {
        var words = row.entry.name + (row.entry.folder ? ", folder" : "")
        if !row.entry.parent.isEmpty { words += ", in \(row.entry.parent)" }
        if let changes = row.changes { words += ", \(changes.added) lines added, \(changes.removed) removed this turn" }
        if row.secret { words += ". \(agentName) will read the secrets inside" }
        return words
    }
}
