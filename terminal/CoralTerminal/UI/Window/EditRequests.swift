import CryptoKit
import Darwin
import Foundation
import os

/// Coral's editor (T5.18, Figma FE5): `coral-edit` (in the shell integration, set as EDITOR in Coral's shells when the
/// user set none) leaves a request in `<guard>/edit` and waits. This takes it (a rename, so the script can't also take
/// it back), opens the file in the pane on the right of the tab it ran in, touches `<id>.wait` while the pane waits,
/// and answers in `<id>.done`: "ok" (Done), "cancel" (Cancel, or the pane went away) or "fallback" (the script runs vi:
/// the tab isn't in front, or the file isn't one the pane edits or may open). The folder is this user's own (0700,
/// never through a link); every file in it is checked the same way. Runs only while Settings has it on.
@MainActor
final class EditRequests {
    static let shared = EditRequests()

    static let tick: TimeInterval = 0.5
    /// The script gives up on `alive` older than 30 s, and on a request's `.wait` older than 60 s.
    static let touchEvery: TimeInterval = 5
    static let maxRequest = 4096
    /// Leftovers (a request the script withdrew, an answer nobody read) go after this long.
    static let leftoverAge: TimeInterval = 3600
    /// Files git asks a person to edit, wherever its repository's folder is (a worktree's are in the main one's).
    nonisolated static let gitMessageFiles: Set<String> = ["COMMIT_EDITMSG", "MERGE_MSG", "TAG_EDITMSG", "SQUASH_MSG",
                                               "git-rebase-todo", "EDIT_DESCRIPTION", "NOTES_EDITMSG", "addp-hunk-edit.diff"]

    private let log = Logger(subsystem: "app.usecoral.Terminal", category: "edit")
    private var timer: Timer?
    private var touched = Date.distantPast
    private var swept = Date.distantPast
    /// Each request still waiting, by id: the pane's file, weakly, so one that went away answers Cancel.
    private var waiting: [String: WeakDoc] = [:]

    private struct WeakDoc {
        weak var doc: FileDoc?
        let window: WorkspaceWindowController?
    }

    var folder: URL { AgentGuard.default.folder.appending(path: "edit", directoryHint: .isDirectory) }
    var onFile: URL { AgentGuard.default.folder.appending(path: "edit-on", directoryHint: .notDirectory) }

    // MARK: On and off

    /// Settings' switch: on, the shells find the script's path in `edit-on` and the folder is read; off, neither, and
    /// anything still waiting is told Cancel.
    func set(on: Bool) {
        if on, let link = makeLink() {
            do {
                try SecureFiles.ensureFolder(AgentGuard.default.folder, createParents: true)
                try SecureFiles.ensureFolder(folder, createParents: false)
                try SecureFiles.writeAtomically(Data(link.utf8), to: onFile)
            } catch {
                log.error("Couldn't turn on Coral's editor: \(error.localizedDescription, privacy: .public)")
                return
            }
            start()
        } else {
            if (try? SecureFiles.checkFile(onFile)) == true { try? FileManager.default.removeItem(at: onFile) }
            stop()
        }
    }

    /// A path to the script with no space in it: git, crontab and Claude Code split EDITOR at spaces, and the app's
    /// own path has one ("Coral Terminal.app"). A link in this user's temp folder (0700), made again at each start.
    /// Nil when even that path has a space.
    private func makeLink() -> String? {
        guard let script = Bundle.main.resourceURL?.appending(path: "shell-integration/edit/coral-edit").path,
              FileManager.default.isExecutableFile(atPath: script) else { return nil }
        let temp = URL(filePath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        let hash = SHA256.hash(data: Data(AgentGuard.default.folder.path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let dir = temp.appending(path: "coral-terminal-edit-\(hash)", directoryHint: .isDirectory)
        let link = dir.appending(path: "coral-edit")
        guard !link.path.contains(where: \.isWhitespace) else { return nil }
        do {
            try SecureFiles.ensureFolder(dir, createParents: false)
        } catch {
            return nil
        }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == script { return link.path }
        // Something else there (an old app's link, a file): replaced, only inside our own folder.
        unlink(link.path)
        guard symlink(script, link.path) == 0 else { return nil }
        return link.path
    }

    private func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { _ in
            MainActor.assumeIsolated { EditRequests.shared.look() }
        }
        timer.tolerance = Self.tick / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        for id in Array(waiting.keys) {
            let doc = waiting[id]?.doc
            doc?.onWaiterDone = nil
            doc?.waiter = nil
            answer(id, "cancel")
        }
    }

    // MARK: Requests

    private func look() {
        let fm = FileManager.default
        guard (try? SecureFiles.checkFolderIfPresent(folder)) == true else { return }
        // A pane that went away, or moved on, without Done or Cancel: the command isn't left waiting.
        for (id, entry) in waiting where entry.doc?.waiter != id {
            answer(id, "cancel")
        }
        if Date().timeIntervalSince(touched) >= Self.touchEvery {
            touched = Date()
            touch("alive")
            for id in waiting.keys { touch(id + ".wait") }
        }
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names {
            if name.hasSuffix(".gone") {
                stopped(String(name.dropLast(5)))
                remove(name)
            } else if name.hasSuffix(".req") {
                take(String(name.dropLast(4)))
            }
        }
        if Date().timeIntervalSince(swept) >= 60 {
            swept = Date()
            sweep(names)
        }
    }

    /// Takes a request by renaming it, so a script withdrawing it at the same moment can't also run vi.
    private func take(_ id: String) {
        let request = folder.appending(path: id + ".req")
        let taken = folder.appending(path: id + ".taken")
        guard Self.isID(id), (try? SecureFiles.checkFile(request)) == true,
              rename(request.path, taken.path) == 0 else {
            if !Self.isID(id) { try? FileManager.default.removeItem(at: request) }
            return
        }
        defer { try? FileManager.default.removeItem(at: taken) }
        guard (try? SecureFiles.checkFile(taken)) == true,
              ((try? FileManager.default.attributesOfItem(atPath: taken.path))?[.size] as? Int ?? .max) <= Self.maxRequest,
              let data = SecureFiles.read(taken), let parsed = Self.parse(data) else {
            answer(id, "fallback")
            return
        }
        open(id: id, parsed)
    }

    struct Request: Equatable {
        let session: UUID
        let path: String
    }

    /// "1", the session, the full path; nil for anything else.
    nonisolated static func parse(_ data: Data) -> Request? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 3, lines[0] == "1", let session = UUID(uuidString: lines[1]),
              lines[2].hasPrefix("/"), !lines[2].contains("\0"), lines.dropFirst(3).allSatisfy(\.isEmpty)
        else { return nil }
        return Request(session: session, path: (lines[2] as NSString).standardizingPath)
    }

    /// The script's id: 16 hex digits.
    nonisolated static func isID(_ id: String) -> Bool {
        id.count == 16 && id.allSatisfy { $0.isHexDigit }
    }

    /// The folder a request's file may be opened and saved in (after links): the tab's own folder, a temp folder
    /// (Claude Code's prompt, crontab's copy), or, for a file git asks to edit, its repository's `.git`. Nil for any
    /// other file: an agent in a tab could write a request too, and must not get any file of the person's opened.
    nonisolated static func root(for real: String, tabFolder: String?, temps: [String]) -> String? {
        let inside = { (root: String) in real.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
        if let tabFolder, inside(tabFolder) { return tabFolder }
        if let temp = temps.first(where: inside) { return temp }
        let name = (real as NSString).lastPathComponent
        if gitMessageFiles.contains(name), let range = real.range(of: "/.git/") {
            return String(real[..<range.lowerBound]) + "/.git"
        }
        return nil
    }

    private func open(id: String, _ request: Request) {
        let real = URL(filePath: request.path).resolvingSymlinksInPath().path
        let canonical = { (path: String) in URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        let temps = [NSTemporaryDirectory(), "/tmp", "/private/var/folders"].map(canonical)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: real),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? Int ?? .max) <= FileDoc.maxBytes,
              let data = FileManager.default.contents(atPath: real), FileEdits.load(data) != nil,
              let window = WorkspaceWindowController.all.first(where: { $0.store.tab(forSession: request.session) != nil }),
              let tab = window.store.tab(forSession: request.session),
              // Never brought forward by a request: a tab in the back gets vi in its own terminal.
              window.model.selectedTabID == tab,
              let root = Self.root(for: real, tabFolder: window.allowFolder(of: tab).map(canonical), temps: temps),
              let doc = window.openForEditor(request.path, tab: tab) else {
            answer(id, "fallback")
            return
        }
        FileDoc.discardUnsaved(request.path)
        doc.root = root
        doc.waiter = id
        doc.onWaiterDone = { [weak self] ok in self?.answer(id, ok ? "ok" : "cancel") }
        waiting[id] = WeakDoc(doc: doc, window: window)
        touch(id + ".wait")
        Task {
            if let problem = await doc.startEditing() {
                window.ui.showToast(Toast(text: problem))
                doc.finishWaiter(false)
            } else {
                doc.focusStart()
            }
        }
    }

    /// The command stopped (Ctrl-C): its pane stops waiting and keeps what was typed.
    private func stopped(_ id: String) {
        guard let entry = waiting[id] else { return }
        waiting[id] = nil
        guard let doc = entry.doc, doc.waiter == id else { return }
        doc.onWaiterDone = nil
        doc.waiter = nil
        entry.window?.ui.showToast(Toast(text: "The command stopped. Your edits to \(doc.name) aren't saved."))
    }

    private func answer(_ id: String, _ word: String) {
        waiting[id] = nil
        remove(id + ".wait")
        do {
            try SecureFiles.writeAtomically(Data(word.utf8), to: folder.appending(path: id + ".done"))
        } catch {
            // The script stops on its own once `.wait` is a minute old.
            log.error("Couldn't answer an edit: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func touch(_ name: String) {
        try? SecureFiles.writeAtomically(Data(), to: folder.appending(path: name))
    }

    private func remove(_ name: String) {
        let url = folder.appending(path: name)
        if (try? SecureFiles.checkFile(url)) == true { try? FileManager.default.removeItem(at: url) }
    }

    /// Leftovers older than an hour: answers nobody read, withdrawn requests, half-written ones.
    private func sweep(_ names: [String]) {
        let old = Date().addingTimeInterval(-Self.leftoverAge)
        for name in names where name != "alive" {
            let id = name.split(separator: ".").first.map(String.init) ?? ""
            guard waiting[id] == nil,
                  let date = (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path))?[.modificationDate] as? Date,
                  date < old else { continue }
            remove(name)
        }
    }
}
