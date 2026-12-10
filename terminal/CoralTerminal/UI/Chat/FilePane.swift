import AppKit
import AVKit
import ImageIO
import Observation
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// A file shown on the right (screen 11, MD2): Markdown rendered (or its source), code in syntax colors with line
/// numbers. Read off the main thread, read again when it changes while it shows.
@MainActor
@Observable
final class FileDoc {
    enum Mode: String, Sendable { case rendered, source }
    enum State: Equatable { case loading, loaded, missing }

    let path: String
    /// Who wrote it: "Claude 1".
    let agentName: String
    private(set) var state: State = .loading
    private(set) var text = ""
    private(set) var blocks: [ReplyBlock] = []
    /// Code and other text by line, in syntax colors when the extension names a language (`CodeSyntax`): the pane
    /// draws only the lines on screen.
    private(set) var lines: [AttributedString] = []
    private(set) var modified: Date?
    /// Bigger than `maxBytes`: the pane shows the first part and says so; Copy as Markdown still takes the whole file.
    private(set) var truncated = false
    var mode: Mode = .rendered
    /// A picture (PNG, JPEG, HEIC…): the pane shows it, not its bytes. nil until read, or when it doesn't read as one.
    private(set) var image: NSImage?
    /// The picture's size in pixels, for the foot: "1179 × 2556".
    private(set) var pixelSize: CGSize?
    /// Not text (a PDF, a video, a zip, a build product): the pane shows it with Quick Look, never its bytes.
    private(set) var binary = false
    /// A binary file's size in bytes, for the foot.
    private(set) var fileSize: Int?
    /// A PDF's pages, for the foot.
    private(set) var pageCount: Int?

    // MARK: Editing (T5.18, Figma FE2 to FE4)

    /// The editor shows in place of the file (Edit), until Done.
    private(set) var editing = false
    /// The editor's text.
    var draft = "" {
        didSet {
            guard editing, draft != oldValue else { return }
            Self.unsaved[path] = draft == base ? nil : Unsaved(base: base, draft: draft, loaded: loaded)
            markChanged()
        }
    }
    /// The green bar is worked out a moment after typing stops, not on every key (a whole-file diff).
    @ObservationIgnored private var marking: Task<Void, Never>?
    /// The draft's line count, kept with the marks.
    private(set) var draftLines = 0

    private func markChanged() {
        marking?.cancel()
        marking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            changed = FileEdits.changedLines(base: base, mine: draft)
            draftLines = LineDiff.lines(draft).count
        }
    }
    /// The draft's lines that differ from the file (0-based): the green bar.
    private(set) var changed: Set<Int> = []
    /// The file's text the draft started from, or as last saved.
    private(set) var base = ""
    /// How the file's bytes go back on save (line breaks, byte order mark).
    private(set) var loaded = FileEdits.Loaded(text: "", bom: false, crlf: false)
    /// The file changed on disk (the agent wrote it) while the draft had unsaved edits (FE3).
    private(set) var theirs: String?
    /// Keep both can put the two together.
    private(set) var canMerge = false
    /// After a save: what to tell the agent, names only (FE4).
    private(set) var note: String?
    private(set) var saving = false
    /// When the file was saved last from here.
    private(set) var savedAt: Date?
    /// A command waits for this file (FE5: `coral-edit` as EDITOR): the request's id, until Done or Cancel.
    var waiter: String?
    /// Told once, with Done (true) or Cancel (false).
    var onWaiterDone: ((Bool) -> Void)?

    func finishWaiter(_ ok: Bool) {
        let done = onWaiterDone
        onWaiterDone = nil
        waiter = nil
        done?(ok)
    }

    /// The cursor at the end of the first line (a commit message, a prompt).
    func focusStart() {
        focus = (1, (focus?.request ?? 0) + 1)
    }

    /// Set when the agent's ask opened it (FE1): Save writes only inside this folder, after links.
    var root: String?
    /// A line for the editor to select and show (Add's first line, FE1), and a count that asks again.
    private(set) var focus: (line: Int, request: Int)?
    /// A `.env`'s secret-looking values show (they show as dots until asked).
    private(set) var showsSecrets = false
    /// The text as the pane shows it, before any hiding.
    private var raw = ""

    /// Unsaved edits by path, so the pane switching to another file (or closing by accident) loses nothing while
    /// the app runs.
    private struct Unsaved {
        let base: String
        let draft: String
        let loaded: FileEdits.Loaded
    }
    private static var unsaved: [String: Unsaved] = [:]

    /// A command asked for this file anew (FE5): what was left unsaved from before isn't its text.
    static func discardUnsaved(_ path: String) { unsaved[path] = nil }

    var dirty: Bool { editing && draft != base }
    /// A file read whole: one cut short (over 2 MB) is never edited.
    var canEdit: Bool { state == .loaded && !truncated && !isImage && !binary }
    /// A `.env` with values hidden now.
    var hidesSecrets: Bool {
        FileEdits.isEnvFile(path) && raw.split(whereSeparator: \.isNewline).contains { FileEdits.masked(String($0)) != nil }
    }

    /// Edit: the file read again as bytes, so what is saved is exactly the file with the person's edits. Nil when
    /// it went into the editor; else what to tell the person.
    func startEditing() async -> String? {
        if let kept = Self.unsaved[path] {
            base = kept.base
            loaded = kept.loaded
            editing = true
            draft = kept.draft
            changed = FileEdits.changedLines(base: base, mine: draft)
            return nil
        }
        let path = path
        let read = await Task.detached(priority: .userInitiated) { Self.readWhole(path) }.value
        guard let read else { return "Coral can only edit plain text files up to 2 MB" }
        base = read.loaded.text
        loaded = read.loaded
        modified = read.date
        theirs = nil
        note = nil
        editing = true
        draft = read.loaded.text
        changed = []
        if mode == .rendered && isMarkdown { mode = .source }
        return nil
    }

    /// Add (FE1): the editor opens with `lines` at the file's end, unsaved, the cursor on the first of them. A file
    /// not there yet starts empty and is made by Save. Nil when it went in; else what to tell the person.
    func startEditing(adding lines: [String]) async -> String? {
        if !editing {
            let path = path
            let exists = await Task.detached { FileManager.default.fileExists(atPath: path) }.value
            if editing {
                // The pane brought back its unsaved draft meanwhile: the lines go on that.
            } else if exists || hasUnsaved {
                if let problem = await startEditing() { return problem }
            } else {
                base = ""
                loaded = FileEdits.Loaded(text: "", bom: false, crlf: false)
                theirs = nil
                note = nil
                editing = true
                draft = ""
            }
        }
        let result = FileAdds.appended(lines, to: draft, envFile: FileEdits.isEnvFile(path))
        guard !result.added.isEmpty else { return "Already in \(name)" }
        let first = LineDiff.lines(draft).count + 1
        draft = result.text
        focus = (first, (focus?.request ?? 0) + 1)
        return nil
    }

    /// Environment's Edit (EV1): the editor, the cursor on `line` (1-based). Nil when it went in; else what to tell
    /// the person.
    func startEditing(at line: Int) async -> String? {
        if !editing, let problem = await startEditing() { return problem }
        focus = (max(1, line), (focus?.request ?? 0) + 1)
        return nil
    }

    /// Done (nothing unsaved) or Revert then Done.
    func stopEditing() {
        Self.unsaved[path] = nil
        focus = nil
        editing = false
        theirs = nil
        changed = []
        draft = ""
    }

    func revert() {
        draft = base
        changed = []
        Self.unsaved[path] = nil
    }

    /// Save ⌘S: written whole (a new file moved into place, the old one's permissions kept), only when the file on
    /// disk is still the one the draft started from; else the agent's version comes up first (FE3).
    func save() async -> String? {
        guard editing, !saving, theirs == nil else { return nil }
        saving = true
        defer { saving = false }
        let path = path, base = base, draft = draft, loaded = loaded, root = root
        let result = await Task.detached(priority: .userInitiated) { () -> SaveResult in
            let name = (path as NSString).lastPathComponent
            // Opened from an agent's ask: the file must still be in the project now, after links (one put there
            // since Add would carry the write out).
            if let root {
                let canonical = URL(filePath: root).resolvingSymlinksInPath().standardizedFileURL.path
                let real = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path
                let link = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
                guard real.hasPrefix(canonical + "/"), !link || FileManager.default.fileExists(atPath: path) else {
                    return .failed("\(name) now points outside this project. Not saved.")
                }
            }
            let missing = !FileManager.default.fileExists(atPath: path)
            if missing, !base.isEmpty { return .failed("\((path as NSString).lastPathComponent) is gone") }
            if !missing {
                guard let now = Self.readWhole(path) else {
                    return .failed("Coral can't read \((path as NSString).lastPathComponent) now")
                }
                if now.loaded.text != base { return .changed(now.loaded.text, now.date) }
            }
            let real = URL(filePath: path).resolvingSymlinksInPath()
            let fm = FileManager.default
            // A new .env is for secrets: only its owner reads it. An old file keeps its own permissions.
            let permissions = missing ? (FileEdits.isEnvFile(path) ? 0o600 : nil)
                : (try? fm.attributesOfItem(atPath: real.path))?[.posixPermissions]
            do {
                try FileEdits.bytes(draft, like: loaded).write(to: real, options: .atomic)
                if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: real.path) }
            } catch {
                return .failed("Couldn't save \((path as NSString).lastPathComponent)")
            }
            return .saved((try? fm.attributesOfItem(atPath: real.path))?[.modificationDate] as? Date)
        }.value
        switch result {
        case .failed(let words):
            return words
        case .changed(let text, let date):
            showTheirs(text, date: date)
            return nil
        case .saved(let date):
            note = FileEdits.note(path: path, shown: name, base: base, saved: draft)
            self.base = draft
            // Typed while it saved: those keys stay unsaved.
            changed = FileEdits.changedLines(base: draft, mine: self.draft)
            Self.unsaved[path] = self.draft == draft ? nil : Unsaved(base: draft, draft: self.draft, loaded: loaded)
            savedAt = Date()
            modified = date
            applyText(draft)
            return nil
        }
    }

    private enum SaveResult: Sendable {
        case saved(Date?)
        case changed(String, Date?)
        case failed(String)
    }

    /// Keep both (FE3): the agent's change and the person's put together; the result still waits for Save.
    func keepBoth() {
        guard let theirs, let merged = FileEdits.merge(base: base, mine: draft, theirs: theirs) else { return }
        base = theirs
        self.theirs = nil
        draft = merged
        changed = FileEdits.changedLines(base: base, mine: draft)
    }

    /// Keep mine: Save writes the person's version over the agent's.
    func keepMine() {
        guard let theirs else { return }
        base = theirs
        self.theirs = nil
        changed = FileEdits.changedLines(base: base, mine: draft)
    }

    /// Take <agent>'s: the person's unsaved edits go.
    func takeTheirs() {
        guard let theirs else { return }
        base = theirs
        self.theirs = nil
        draft = theirs
        changed = []
        Self.unsaved[path] = nil
    }

    func clearNote() { note = nil }

    func toggleSecrets() {
        showsSecrets.toggle()
        applyText(raw)
    }

    private func showTheirs(_ text: String, date: Date?) {
        modified = date
        guard text != base else { return }
        if draft == base {
            // Nothing unsaved: the editor simply follows the file.
            base = text
            draft = text
            changed = []
        } else {
            theirs = text
            canMerge = FileEdits.merge(base: base, mine: draft, theirs: text) != nil
        }
    }

    /// The file read whole as text, or nil when it isn't UTF-8 text up to `maxBytes`, or isn't a regular file.
    private nonisolated static func readWhole(_ path: String) -> (loaded: FileEdits.Loaded, date: Date?)? {
        let real = URL(filePath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: real),
              attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maxBytes,
              let data = FileManager.default.contents(atPath: real), let loaded = FileEdits.load(data) else { return nil }
        return (loaded, attributes[.modificationDate] as? Date)
    }

    /// The shown text and its lines, a `.env`'s secret values as dots unless asked.
    private func applyText(_ text: String) {
        raw = text
        self.text = text
        let shown = FileEdits.isEnvFile(path) && !showsSecrets
            ? text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { FileEdits.masked(String($0)) ?? String($0) }.joined(separator: "\n")
            : text
        lines = BlockDerived.makeLines(shown, language: language)
        if isMarkdown { blocks = ReplyBlock.make(text) }
    }

    /// Code up to this size is colored in the pane (read off the main thread; chat blocks stop at 20 KB).
    nonisolated static let colorLimit = 512 * 1024
    /// Files bigger than this show the first part only (the pane says so).
    nonisolated static let maxBytes = 2 * 1024 * 1024

    init(path: String, agentName: String) {
        self.path = path
        self.agentName = agentName
    }

    /// The pane opened on a file with unsaved edits from before: it opens in the editor with them.
    var hasUnsaved: Bool { Self.unsaved[path] != nil }

    var name: String { (path as NSString).lastPathComponent }
    /// The extension in lower case: "md", "sql".
    var ext: String { (path as NSString).pathExtension.lowercased() }
    var isMarkdown: Bool { Self.isMarkdown(path) }
    /// The language the pane colors it in: its extension, or none for Markdown (its source is shown plain).
    var language: String? { isMarkdown ? nil : ext }

    var isImage: Bool { Self.isImage(path) }

    /// A picture by its extension: anything macOS knows as an image type.
    nonisolated static func isImage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }
    /// Shown with Quick Look by its type, before any byte is read: PDFs, video and audio. ".ts" and its kin are
    /// TypeScript here, not video.
    nonisolated static func isPreviewType(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, !["ts", "mts", "cts"].contains(ext), let type = UTType(filenameExtension: ext) else {
            return false
        }
        return type.conforms(to: .pdf) || type.conforms(to: .audiovisualContent)
    }
    /// Video or audio: played in the pane with AVKit's own controls, not Quick Look.
    var isMedia: Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard Self.isPreviewType(path), let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audiovisualContent)
    }
    /// Safe to hand to its own app: a picture, PDF, video or audio by its extension. Anything else (a program, a
    /// script with no extension) is only ever revealed in Finder, never run.
    var opensInOwnApp: Bool { isImage || Self.isPreviewType(path) }
    /// "PDF document · 12 pages", "MPEG-4 movie · 4.2 MB": the foot's words for a binary file.
    var kindLine: String {
        let ext = (path as NSString).pathExtension
        let kind = UTType(filenameExtension: ext).flatMap(\.localizedDescription) ?? "Binary file"
        if let pageCount { return "\(kind) · \(pageCount == 1 ? "1 page" : "\(pageCount) pages")" }
        guard let fileSize else { return kind }
        return "\(kind) · \(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))"
    }
    /// Pictures up to this size show in the pane.
    nonisolated static let maxImageBytes = 64 * 1024 * 1024

    nonisolated static func isMarkdown(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }
    /// "docs" for docs/BENCHMARKS.md: the folder it sits in.
    var folder: String { ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent }
    var lineCount: Int { text.isEmpty ? 0 : lines.count }

    /// Copy (Copy as Markdown for a Markdown file, button and ⇧⌘M): the whole file exactly as written, read now (up to
    /// 32 MB), and the toast's words. nil when it can't be read.
    func copy() -> String? {
        let real = URL(filePath: path).resolvingSymlinksInPath()
        guard (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: real) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 32 * 1024 * 1024),
              let whole = String(data: data, encoding: .utf8) else { return nil }
        Clipboard.copy(whole)
        let lines = whole.split(separator: "\n", omittingEmptySubsequences: false).count
        let what = lines == 1 ? "1 line" : "\(lines) lines"
        return isMarkdown ? "Copied \(what) as Markdown" : "Copied \(what), as written"
    }

    /// Reads the file again when its date changed (or the first time).
    func refresh() async {
        if isImage { return await refreshImage() }
        if Self.isPreviewType(path) { return await refreshPreview() }
        let path = path
        let known = modified
        // While editing, the agent writing the file is FE3's business, not a swap under the person's cursor.
        if editing {
            let read = await Task.detached(priority: .userInitiated) { () -> (FileEdits.Loaded, Date?)? in
                let real = URL(filePath: path).resolvingSymlinksInPath().path
                let date = (try? FileManager.default.attributesOfItem(atPath: real))?[.modificationDate] as? Date
                if let known, date == known { return nil }
                return Self.readWhole(path)
            }.value
            if editing, let read { showTheirs(read.0.text, date: read.1) }
            return
        }
        let markdown = isMarkdown
        let ext = ext
        let env = FileEdits.isEnvFile(path)
        let secrets = showsSecrets
        let result = await Task.detached(priority: .userInitiated) {
            () -> (Date?, String?, [ReplyBlock], Bool, [AttributedString], Bool, Int)? in
            let real = URL(filePath: path).resolvingSymlinksInPath().path
            let attributes = try? FileManager.default.attributesOfItem(atPath: real)
            let date = attributes?[.modificationDate] as? Date
            if let known, date == known { return nil }
            // Regular files only (after links): a pipe or device named .md would block the read.
            guard attributes?[.type] as? FileAttributeType == .typeRegular,
                  let handle = FileHandle(forReadingAtPath: real) else { return (date, nil, [], false, [], false, 0) }
            defer { try? handle.close() }
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let data = (try? handle.read(upToCount: Self.maxBytes)) ?? Data()
            // A NUL byte early on: not text. Nothing is decoded or colored, the pane says so.
            if data.prefix(8192).contains(0) { return (date, "", [], false, [], true, size) }
            let text = String(decoding: data, as: UTF8.self)
            // A .env's secret-looking values are drawn as dots (FE4) unless the person asked to see them.
            let shown = env && !secrets
                ? text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .map { FileEdits.masked(String($0)) ?? String($0) }.joined(separator: "\n")
                : text
            let lines = BlockDerived.makeLines(shown, language: markdown ? nil : ext)
            return (date, text, markdown ? ReplyBlock.make(text) : [], size > Self.maxBytes, lines, false, size)
        }.value
        guard let result else { return }
        if let text = result.1 { raw = text }
        withAnimation(state == .loading ? nil : Motion.standard) {
            modified = result.0
            binary = result.5
            fileSize = result.5 ? result.6 : nil
            truncated = result.3
            if let text = result.1 {
                self.text = text
                blocks = result.2
                lines = result.4
                state = .loaded
            } else {
                text = ""
                blocks = []
                state = .missing
            }
        }
    }

    /// A picture: read off the main thread (up to `maxImageBytes`), shown whole. Read again when its date changes.
    private func refreshImage() async {
        let path = path
        let known = modified
        let read = await Task.detached(priority: .userInitiated) { () -> (date: Date?, data: Data?, size: CGSize?)? in
            let real = URL(filePath: path).resolvingSymlinksInPath().path
            let attributes = try? FileManager.default.attributesOfItem(atPath: real)
            let date = attributes?[.modificationDate] as? Date
            if let known, date == known { return nil }
            guard attributes?[.type] as? FileAttributeType == .typeRegular else { return (date, nil, nil) }
            guard ((attributes?[.size] as? NSNumber)?.intValue ?? 0) <= Self.maxImageBytes,
                  let data = FileManager.default.contents(atPath: real) else { return (date, Data(), nil) }
            var size: CGSize?
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = props[kCGImagePropertyPixelWidth] as? Int,
               let height = props[kCGImagePropertyPixelHeight] as? Int {
                size = CGSize(width: width, height: height)
            }
            return (date, data, size)
        }.value
        guard let read else { return }
        let picture = read.data.flatMap { $0.isEmpty ? nil : NSImage(data: $0) }
        withAnimation(state == .loading ? nil : Motion.standard) {
            modified = read.date
            image = picture
            pixelSize = picture == nil ? nil : read.size
            // Gone: "File not found". There but not a picture we can draw: shown as not text.
            binary = read.data != nil && picture == nil
            state = read.data == nil ? .missing : .loaded
        }
    }

    /// A PDF, video or audio file: only its date, size and (a PDF's) pages are read here; Quick Look draws it.
    private func refreshPreview() async {
        let path = path
        let known = modified
        let pdf = ext == "pdf"
        let read = await Task.detached(priority: .userInitiated) { () -> (date: Date?, size: Int?, pages: Int?)? in
            let real = URL(filePath: path).resolvingSymlinksInPath()
            let attributes = try? FileManager.default.attributesOfItem(atPath: real.path)
            let date = attributes?[.modificationDate] as? Date
            if let known, date == known { return nil }
            guard attributes?[.type] as? FileAttributeType == .typeRegular else { return (date, nil, nil) }
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            return (date, size, pdf ? PDFDocument(url: real)?.pageCount : nil)
        }.value
        guard let read else { return }
        withAnimation(state == .loading ? nil : Motion.standard) {
            modified = read.date
            fileSize = read.size
            pageCount = read.pages
            binary = read.size != nil
            state = read.size == nil ? .missing : .loaded
        }
    }

    /// Copy for a picture: the picture itself, as PNG, so it pastes anywhere. The toast's words, or nil.
    func copyImage() async -> String? {
        let path = path
        let png = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let data = FileManager.default.contents(atPath: URL(filePath: path).resolvingSymlinksInPath().path)
            else { return nil }
            return try? PastedImageStore.png(from: data).data
        }.value
        guard let png else { return nil }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        return "Copied image"
    }
}

/// The pane beside the chat: the file's name and who wrote it, Rendered | Source for Markdown, the file, then Copy
/// (as Markdown) and Open in editor. Sits where the changes pane does (`ChangesSplit`). The file and its line count
/// are drawn from `FileSource`'s tree (screen 11); the head, its buttons and the foot's buttons are the pane's own.
struct FilePane: View {
    let doc: FileDoc
    let onClose: () -> Void
    /// "Copied as Markdown" and friends: the window's toast.
    let toast: (String) -> Void
    /// Types a line into the tab's agent (FE4's Send); nil where there is no agent to tell.
    var tell: ((String) -> Void)? = nil
    /// A .env shows: the project's environment variables (EV4's link in the pane head).
    var showEnv: (() -> Void)? = nil

    @Environment(\.codeActions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// × once with unsaved edits says so; × again throws them away.
    @State private var closeAsked = false

    var body: some View {
        let tree = FileSource.tree(doc)
        VStack(spacing: 0) {
            head
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            Group {
                if doc.editing {
                    editor
                } else {
                    content(tree)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            if let note = doc.note, let tell {
                TellCard(agent: doc.agentName, note: note) {
                    tell(note)
                    withAnimation(Motion.standard) { doc.clearNote() }
                } dismiss: {
                    withAnimation(Motion.standard) { doc.clearNote() }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            foot(tree)
        }
        // A new edit after the warning needs its own warning.
        .onChange(of: doc.draft) { closeAsked = false }
        .animation(Motion.standard, value: doc.editing)
        .animation(Motion.standard, value: doc.theirs)
        .animation(Motion.standard, value: doc.note)
        .background(Theme.canvas)
        .task(id: doc.path) {
            // A file left with unsaved edits opens back in the editor with them.
            if doc.hasUnsaved, !doc.editing { _ = await doc.startEditing() }
            await doc.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await doc.refresh()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(doc.name)
    }

    private var head: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(doc.name)
                    .font(TypeScale.mono(13))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if !doc.editing, let showEnv {
                Button("All keys", action: showEnv)
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textSecondary)
                    .help("Every .env file in this project, and the keys the code needs")
            }
            if !doc.editing, doc.hidesSecrets {
                Button(doc.showsSecrets ? "Hide values" : "Show values") { doc.toggleSecrets() }
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textSecondary)
                    .help("Values of keys that look secret show as dots")
            }
            if doc.isMarkdown, !doc.editing {
                ModeSwitch(mode: doc.mode) { mode in withAnimation(Motion.standard) { doc.mode = mode } }
            }
            GlyphButton(glyph: "×", help: "Close", action: close)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
    }

    /// "docs · written by Claude 1 · 1 min ago"; while editing, "docs · 2 lines changed · not saved".
    private var subtitle: String {
        if doc.waiter != nil { return "Waiting in the terminal · Done hands it back" }
        if doc.editing {
            let state: String
            if doc.dirty {
                let n = doc.changed.count
                state = (n == 0 ? "edited" : n == 1 ? "1 line changed" : "\(n) lines changed") + " · not saved"
            } else if let saved = doc.savedAt {
                state = "saved \(saved.formatted(date: .omitted, time: .shortened))"
            } else {
                state = "editing"
            }
            return [doc.folder, state].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        var parts = [doc.folder, "written by \(doc.agentName)"]
        if let modified = doc.modified {
            parts.append(modified.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The file, faded in when Rendered and Source swap.
    @ViewBuilder private func content(_ tree: BlockTree) -> some View {
        if doc.state == .loaded, let image = doc.image {
            FileImage(image: image, name: doc.name)
                .transition(.opacity)
        } else if doc.state == .loaded, doc.binary, doc.isMedia {
            FileMedia(url: URL(filePath: doc.path), modified: doc.modified)
                .transition(.opacity)
                .accessibilityLabel(doc.name)
        } else if doc.state == .loaded, doc.binary {
            FilePreview(url: URL(filePath: doc.path), modified: doc.modified)
                .transition(.opacity)
                .accessibilityLabel(doc.name)
        } else if let content = tree.node("@content") {
            if doc.state == .loaded {
                BlockView(content.value)
                    .id(doc.mode)
                    .transition(.opacity)
                    .animation(Motion.standard, value: doc.mode)
            } else {
                BlockView(content.value)
            }
        }
    }

    private func foot(_ tree: BlockTree) -> some View {
        HStack(spacing: 8) {
            if doc.waiter != nil {
                CTButton("Done", key: "⌘S", style: .coral) { finish(true) }
                    .disabled(doc.saving || doc.theirs != nil)
                    .keyboardShortcut("s", modifiers: .command)
                CTButton("Cancel") { finish(false) }
            } else if doc.editing {
                let canSave = doc.dirty && !doc.saving && doc.theirs == nil
                CTButton("Save", key: "⌘S", style: canSave ? .coral : .standard) { save() }
                    .disabled(!canSave)
                    .opacity(canSave || !doc.dirty ? 1 : 0.5)
                    .keyboardShortcut("s", modifiers: .command)
                if doc.dirty {
                    CTButton("Revert") { withAnimation(Motion.standard) { doc.revert() } }
                } else {
                    CTButton("Done") { withAnimation(Motion.standard) { doc.stopEditing() } }
                }
            } else {
                if doc.canEdit {
                    CTButton("Edit") { edit() }
                }
                if doc.image != nil {
                    CTButton("Copy") { copyImage() }
                    CTButton("Open") { NSWorkspace.shared.open(URL(filePath: doc.path)) }
                } else if doc.binary {
                    if doc.opensInOwnApp {
                        CTButton("Open") { NSWorkspace.shared.open(URL(filePath: doc.path)) }
                    }
                    CTButton("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: doc.path)])
                    }
                } else {
                    CTButton(doc.isMarkdown ? "Copy as Markdown" : "Copy", key: doc.isMarkdown ? "⇧⌘M" : nil) { copyMarkdown() }
                        .disabled(doc.state != .loaded)
                    CTButton("Open in editor") { TextOpener.open(doc.path) }
                }
            }
            Spacer(minLength: 8)
            if doc.editing {
                Text(doc.draftLines == 1 ? "1 line" : "\(doc.draftLines) lines")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
            } else if let count = tree.node("@count") {
                BlockView(count.value)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// The draft in a plain-text editor: line numbers, undo, ⌘F, the green bar on changed lines, and above it the
    /// agent's version when the file changed under unsaved edits (FE3).
    private var editor: some View {
        VStack(spacing: 0) {
            if doc.theirs != nil {
                ChangedNotice(agent: doc.agentName, canMerge: doc.canMerge,
                              keepBoth: { withAnimation(Motion.standard) { doc.keepBoth() } },
                              keepMine: { withAnimation(Motion.standard) { doc.keepMine() } },
                              takeTheirs: { withAnimation(Motion.standard) { doc.takeTheirs() } })
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
            SettingsTextEditor(text: Binding(get: { doc.draft }, set: { doc.draft = $0 }), changed: doc.changed,
                               focus: doc.focus, caretAtEnd: true, label: "Editing \(doc.name)")
        }
    }

    private func edit() {
        Task {
            if let problem = await doc.startEditing() { toast(problem) }
        }
    }

    private func save() {
        Task {
            if let problem = await doc.save() { toast(problem) }
        }
    }

    /// FE5: Done saves (if anything changed) and hands the file back; Cancel leaves it as it was.
    private func finish(_ ok: Bool) {
        Task {
            if ok, doc.dirty {
                if let problem = await doc.save() {
                    toast(problem)
                    return
                }
                // The file changed under the edit: the person picks first.
                guard doc.theirs == nil else { return }
            }
            if !ok { doc.revert() }
            doc.finishWaiter(ok)
            withAnimation(Motion.standard) { doc.stopEditing() }
            onClose()
        }
    }

    /// × with unsaved edits asks once (a toast, never a dialog); × again throws them away.
    private func close() {
        if doc.waiter != nil {
            // Typed text goes only on a second ×, as anywhere else.
            if doc.dirty, !closeAsked {
                closeAsked = true
                toast("Close again to cancel and throw away what you typed.")
                return
            }
            finish(false)
            return
        }
        if doc.dirty, !closeAsked {
            closeAsked = true
            toast("\(doc.name) has unsaved edits. Close again to throw them away.")
            return
        }
        if doc.dirty { doc.revert() }
        onClose()
    }

    /// The file exactly as written (⇧⌘M).
    func copyMarkdown() {
        guard doc.state == .loaded, doc.image == nil, !doc.binary, let note = doc.copy() else { return }
        toast(note)
    }

    private func copyImage() {
        Task { toast(await doc.copyImage() ?? "Couldn't copy \(doc.name)") }
    }
}

/// Any other file on the right, as Quick Look draws it (Finder's space bar): a PDF's pages, an Office file; for
/// what it can't draw, the file's icon and size. Drawn again when the file changes.
private struct FilePreview: NSViewRepresentable {
    let url: URL
    let modified: Date?

    final class Coordinator {
        var modified: Date?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        // A video waits for its play button.
        view.autostarts = false
        view.shouldCloseWithWindow = true
        view.previewItem = url as NSURL
        context.coordinator.modified = modified
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url {
            view.previewItem = url as NSURL
        } else if context.coordinator.modified != modified {
            view.refreshPreviewItem()
        }
        context.coordinator.modified = modified
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }
}

/// A video or audio file on the right, played in Coral's own process with the system's controls. Quick Look's
/// player is drawn by another process and its play button didn't take clicks inside the pane. Loaded again (from
/// the start, paused) when the file changes.
private struct FileMedia: NSViewRepresentable {
    let url: URL
    let modified: Date?

    final class Coordinator {
        var url: URL?
        var modified: Date?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.player = AVPlayer()
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if context.coordinator.url != url || context.coordinator.modified != modified {
            load(view, context: context)
        }
    }

    private func load(_ view: AVPlayerView, context: Context) {
        view.player?.pause()
        view.player?.replaceCurrentItem(with: AVPlayerItem(url: url))
        context.coordinator.url = url
        context.coordinator.modified = modified
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)
        view.player = nil
    }
}

/// A picture on the right: fit to the pane, never drawn bigger than its own size, centered on the canvas.
private struct FileImage: View {
    let image: NSImage
    let name: String

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: image.size.width, maxHeight: image.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.canvasHairline))
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isImage)
    }
}

/// Rendered | Source, the thumb sliding between them like Chat | Terminal.
private struct ModeSwitch: View {
    let mode: FileDoc.Mode
    let select: (FileDoc.Mode) -> Void

    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            segment("Rendered", .rendered)
            segment("Source", .source)
        }
        .padding(3)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
    }

    private func segment(_ title: String, _ value: FileDoc.Mode) -> some View {
        let on = mode == value
        return Button { select(value) } label: {
            Text(title)
                .font(.system(size: 12, weight: on ? .semibold : .medium))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background {
                    if on {
                        SelectedBackground(cornerRadius: 7)
                            .matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The file changed on disk while the person had unsaved edits (Figma FE3): Keep both when the two don't touch the
/// same lines, Keep mine (Save then writes over the agent's), or Take the agent's. Nothing is lost until a pick.
private struct ChangedNotice: View {
    let agent: String
    let canMerge: Bool
    let keepBoth: () -> Void
    let keepMine: () -> Void
    let takeTheirs: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(agent) changed this file")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textStrong)
            Text(canMerge ? "Your edits aren't saved yet. Nothing is lost." : "You both changed the same lines. Pick one.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                if canMerge { CTButton("Keep both", style: .coral, action: keepBoth) }
                CTButton("Keep mine", style: canMerge ? .standard : .coral, action: keepMine)
                CTButton("Take \(agent)'s", action: takeTheirs)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.needs.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.needs.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent) changed this file")
    }
}

/// After a save (Figma FE4): what Send tells the agent, in names only, never a value.
private struct TellCard: View {
    let agent: String
    let note: String
    let send: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tell \(agent)")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textStrong)
            Text("“\(note)”")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                CTButton("Send", style: .coral, action: send)
                CTButton("Not now", action: dismiss)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
