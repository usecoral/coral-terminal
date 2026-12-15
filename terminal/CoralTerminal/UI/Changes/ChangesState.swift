import AppKit
import Observation
import SwiftUI

/// How the diff reads: one column with removed lines above added ones, or Before beside After.
enum ChangesLayout: String, Sendable {
    case unified, split
}

/// One tab's live changes view: the review (`ChangesSession`) plus what only the views need: the layout, the
/// open comment box, the notes waiting for the next message and the hunks that just arrived. The pane, the
/// window and the keys all call these methods, so every change animates the same way wherever it starts.
@MainActor
@Observable
final class ChangesState {
    private(set) var session: ChangesSession
    private(set) var layout: ChangesLayout = .unified
    /// The comment box under a line, while it is open.
    private(set) var draft: CommentDraft?
    /// Lines the next message carries after an undo ("I undid query.ts lines 113 to 114."), oldest first.
    private(set) var notes: [PendingNote] = []
    /// Hunks the agent just added (by `ChangesState.key`), lit for a second.
    private(set) var flashing: Set<Int> = []
    /// Bumped when N or P moves the focus, so the diff scrolls that change into view.
    private(set) var scrollRequest = 0
    /// "Codex 1": who the comments and notes go to.
    var agentName: String
    /// U puts a change back. Only the sample's: a real tab's changes are the person's files, and undoing one would
    /// write them (R.3 leaves it out until that is designed).
    let canUndo: Bool
    /// The exact line each comment was made on, so its dot lands there and not on another line with the same
    /// number (a removed line and the context line after it can share one).
    @ObservationIgnored private var commentedLines: [UUID: DiffLine] = [:]

    /// Undo turn (docs/42 item 2): puts the folder back to where This turn started. Set by the window for a real tab;
    /// nil for a sample's, which has no files.
    @ObservationIgnored var undoTurn: (() -> Void)?
    /// Undo turn is running: the button waits.
    var undoingTurn = false

    /// Shows a toast, with what its action pill does (Redo). Set by whoever owns the window.
    @ObservationIgnored var toast: (Toast, (() -> Void)?) -> Void = { _, _ in }

    struct CommentDraft: Equatable {
        var path: String
        var line: DiffLine
        var text = ""
    }

    struct PendingNote: Identifiable, Equatable {
        let id = UUID()
        var text: String
        /// The undo it describes, so a redo takes the note back; nil for Undo turn's (its Redo takes it by id).
        var undone: ChangesSession.Undone?
    }

    init(sets: [ChangeScope: ChangeSet], agentName: String, canUndo: Bool = true) {
        session = ChangesSession(sets: sets)
        self.agentName = agentName
        self.canUndo = canUndo
    }

    /// The window's spring, or a short fade with Reduce Motion.
    static var motion: Animation {
        Motion.reduce ? .easeInOut(duration: 0.18) : Motion.standard
    }

    private func change(_ body: () -> Void) {
        withAnimation(Self.motion, body)
    }

    // MARK: Scope, files, changes

    func setScope(_ scope: ChangeScope) {
        guard session.sets[scope] != nil else { return }
        change {
            draft = nil
            session.setScope(scope)
        }
    }

    func setLayout(_ layout: ChangesLayout) {
        guard layout != self.layout else { return }
        change { self.layout = layout }
    }

    func select(_ path: String) {
        guard path != session.selectedPath else { return }
        change {
            draft = nil
            session.select(path)
        }
    }

    /// J and K.
    func moveFile(_ step: Int) {
        change {
            draft = nil
            session.moveFile(step)
        }
        scrollRequest += 1
    }

    /// N and P: the next or previous change, scrolled into view.
    func moveChange(_ step: Int) {
        change { session.moveChange(step) }
        scrollRequest += 1
    }

    func focus(_ ref: ChangeRef) {
        guard ref != session.focused else { return }
        change { session.focus(ref) }
    }

    /// V on the open file.
    func toggleViewed() {
        guard let path = session.selectedPath else { return }
        toggleViewed(path)
    }

    func toggleViewed(_ path: String) {
        change { session.toggleViewed(path) }
    }

    /// Window C's "Mark all viewed".
    func markAllViewed() {
        change {
            for file in session.current.files where !session.viewed.contains(file.path) {
                session.toggleViewed(file.path)
            }
        }
    }

    func openGap(_ path: String, segment: Int) {
        change { session.openGap(path, segment: segment) }
    }

    /// "Show diff" on a large, lockfile or generated file.
    func openFolded(_ path: String) {
        change { session.openLarge(path) }
    }

    /// The file's diff shows: it isn't folded, or "Show diff" opened it. Binary files never show one.
    func isOpen(_ file: ChangedFile) -> Bool {
        switch file.fold {
        case .none: true
        case .binary, .unshown: false
        case .lockfile, .generated, .large: session.openedLarge.contains(file.path)
        }
    }

    // MARK: Undo

    /// U on the focused change. Nothing focused: nothing happens, no toast.
    @discardableResult
    func undoFocused() -> Bool {
        guard canUndo, let ref = session.focused else { return false }
        return undo(ref)
    }

    /// Takes the change out: its rows collapse, a toast offers Redo (⌘Z), and the next message gets a note.
    @discardableResult
    func undo(_ ref: ChangeRef) -> Bool {
        guard canUndo else { return false }
        var done: ChangesSession.Undone?
        change {
            if draft?.path == ref.path { draft = nil }
            done = session.undo(ref)
            if let done { notes.append(PendingNote(text: ChangesSession.undoNote(done), undone: done)) }
        }
        guard let done else { return false }
        let name = (done.path as NSString).lastPathComponent
        toast(Toast(text: "Undid 1 change in \(name)", action: "Redo", key: "⌘Z")) { [weak self] in self?.redo() }
        return true
    }

    /// ⌘Z: the last undone change comes back to its own scope, and its note leaves the message box.
    @discardableResult
    func redo() -> Bool {
        var back: ChangesSession.Undone?
        change {
            back = session.redo()
            if let back, let i = notes.lastIndex(where: { $0.undone == back }) { notes.remove(at: i) }
        }
        return back != nil
    }

    func removeNote(_ id: UUID) {
        change { notes.removeAll { $0.id == id } }
    }

    /// A line for the next message (Undo turn's). Its id, for Redo to take it back.
    @discardableResult
    func addNote(_ text: String) -> UUID {
        let note = PendingNote(text: text, undone: nil)
        change { notes.append(note) }
        return note.id
    }

    /// What the next message carries before the person's own words: each line comment ("src/query.ts:45: Cap it at
    /// 500") and each note, one a line. "" when there are none.
    var messageNotes: String {
        let comments = session.comments.map { "\($0.path):\($0.line): \($0.text)" }
        let lines = (comments.isEmpty ? [] : ["About your changes:"] + comments.map { "- " + $0 }) + notes.map(\.text)
        return lines.joined(separator: "\n")
    }

    /// The message went: its comments and notes leave the box.
    func clearMessageNotes() {
        change {
            for comment in session.comments { session.removeComment(comment.id) }
            notes = []
        }
    }

    // MARK: Comments

    /// C: the comment box under the focused change's first changed line.
    func startComment() {
        guard let ref = session.focused, let hunk = session.hunk(ref),
              let line = hunk.lines.first(where: { $0.kind != .context }) ?? hunk.lines.first else { return }
        startComment(path: ref.path, line: line)
    }

    /// A click on a line's number.
    func startComment(path: String, line: DiffLine) {
        change { draft = CommentDraft(path: path, line: line) }
    }

    var draftText: String {
        get { draft?.text ?? "" }
        set { draft?.text = newValue }
    }

    /// Add comment (↵): it joins the message box as a chip and the line gets its dot. Empty text adds nothing.
    func addComment() {
        guard let draft else { return }
        change {
            session.addComment(path: draft.path, line: draft.line.commentLine, text: draft.text)
            if let added = session.comments.last, added.path == draft.path, added.line == draft.line.commentLine,
               commentedLines[added.id] == nil {
                commentedLines[added.id] = draft.line
            }
            self.draft = nil
        }
    }

    func cancelComment() {
        guard draft != nil else { return }
        change { draft = nil }
    }

    func removeComment(_ id: UUID) {
        change { session.removeComment(id) }
    }

    func hasComment(path: String, line: DiffLine) -> Bool {
        session.comments.contains { comment in
            guard comment.path == path else { return false }
            if let exact = commentedLines[comment.id] { return exact == line }
            return comment.line == line.commentLine
        }
    }

    // MARK: Live

    /// The agent wrote another hunk (Sample > Agent edits again): it lands at the end of the file and glows
    /// for a second.
    func agentEdited(_ path: String, adding hunk: Hunk, in scope: ChangeScope) {
        change { session.agentEdited(path, adding: hunk, in: scope) }
        let key = Self.key(hunk)
        withAnimation(Motion.hover) { _ = flashing.insert(key) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            withAnimation(.easeOut(duration: 0.6)) { _ = self?.flashing.remove(key) }
        }
    }

    /// Git read the tab's changes again (R.3): they move into place, and hunks that weren't there before glow.
    func update(_ sets: [ChangeScope: ChangeSet]) {
        guard sets != session.sets else { return }
        var arrived: [Hunk] = []
        change {
            arrived = session.update(sets)
            if let path = draft?.path, session.selectedPath != path { draft = nil }
        }
        let keys = Set(arrived.map(Self.key))
        guard !keys.isEmpty else { return }
        withAnimation(Motion.hover) { flashing.formUnion(keys) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            withAnimation(.easeOut(duration: 0.6)) { self?.flashing.subtract(keys) }
        }
    }

    /// A hunk's identity in the views: its content, so a hunk keeps its rows when others leave around it.
    nonisolated static func key(_ hunk: Hunk) -> Int { hunk.hashValue }
}
