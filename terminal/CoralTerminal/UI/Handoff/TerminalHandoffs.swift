import CoralHistory
import CoralKit
import Foundation
import Observation

/// Hand off (T5.14, HO1 to HO4): moves an agent tab's work to a fresh tab right under it. The agent writes its own
/// note (`HandoffPrompt.request`), Coral catches it when that turn ends, and Start opens the new tab with the note
/// as its first prompt plus the old conversation as a file it searches (`HandoffHistory`, one 0700 folder per hand
/// off, the only one the new agent may read). The same flow as the Coral island's Hand off. One per window.
@MainActor
@Observable
final class TerminalHandoffs {
    struct Entry: Equatable {
        enum Stage: Equatable {
            /// The request went in; the agent's next turn writes the note (HO1).
            case writing
            /// The note is in: the card shows (HO2).
            case ready
            case starting
        }

        let id: UUID
        /// The old tab.
        let tab: String
        let requestedAt: Date
        var stage: Stage
        var note: String?
        var noteIsFallback = false
        var editing = false
        /// Continue in: the new tab's agent, the old one's until changed.
        var kind: AgentKind
        /// The project the new session starts in, at its folder (a drop in All by project, Figma AG4 and AG5); nil:
        /// the old tab's, right under it.
        var project: String? = nil
    }

    /// Every side effect, so tests run on fakes and temp folders.
    struct Seams {
        /// Types `text` into the tab's agent as one message. False: it didn't go in.
        var send: @MainActor (_ text: String, _ tab: TabItem) async -> Bool
        /// The tab's session file, as Chat reads it.
        var transcript: @MainActor (_ tab: String) -> URL?
        /// The agent's reply to Coral's request in a session file, once it is in (`noteReply`), off the main thread.
        var noteReply: @Sendable (_ path: String) async -> String? = TerminalHandoffs.noteReply
        /// Whether Chat can type into the tab's agent now (`ChatLive.allows`): the request goes in that way.
        var canType: @MainActor (_ tab: TabItem) -> Bool = { _ in true }
        /// A turn end is read again this many times, `retryEvery` apart, while the file catches up.
        var reads = 3
        var retryEvery: Duration = .milliseconds(400)
        /// Where the hand off folders go (`Coral Terminal/Handoffs`).
        var folder: URL
        var now: @Sendable () -> Date = { Date() }
        /// No note this long after the request: the fallback note.
        var timeout: TimeInterval = 10 * 60
        /// Start waits this long for the history file, then goes without it.
        var historyWait: Duration = .seconds(5)
        /// Hand off folders older than this go.
        var maxAge: TimeInterval = 30 * 24 * 3600
        /// The tab's session file, found as its hover card finds it (`TabStories.sessionPath`): a tab whose Chat never
        /// showed gets no Chat for it.
        var sessionPath: @MainActor (_ tab: String) async -> String? = { _ in nil }
        /// The name a session file gives its tab (`handoffName`), off the main thread.
        var handoffName: @Sendable (_ path: String) async -> HandoffName? = TerminalHandoffs.handoffName
        /// A first look that finds no title yet looks once more this long after: Claude Code writes its title a few
        /// seconds into the first turn, and a long first turn would keep "Terminal" until it ends.
        var titleLookAgain: Duration = .seconds(10)
    }

    /// What a session's start says about its tab's name (`handoffName`).
    enum HandoffName: Equatable, Sendable {
        /// It doesn't continue a hand off: Claude Code's own title for the session once there is one, else its first
        /// prompt's first words (nil for a slash command).
        case session(title: String?, prompt: String?)
        /// The note's title.
        case title(String)
        /// It continues a note with no title: Claude Code's own title for the session, once there is one that says
        /// more than "handoff".
        case untitled(sessionTitle: String?)
    }

    /// By old tab id: at most one hand off per tab.
    private(set) var entries: [String: Entry] = [:]

    @ObservationIgnored let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    @ObservationIgnored let seams: Seams
    /// Opens the new tab: kind, the old tab, the first prompt, folders it may read, the project it starts in (nil: the
    /// old tab's). Returns the new tab's id, nil when nothing opened. Set by `TabStarter`.
    @ObservationIgnored var open: @MainActor (_ kind: AgentKind, _ from: TabItem, _ prompt: String,
                                             _ readDirs: [String], _ project: String?) async -> String? = { _, _, _, _, _ in nil }
    /// Each ready hand off's history file being written, or written.
    @ObservationIgnored private var histories: [String: Task<String?, Never>] = [:]
    @ObservationIgnored private var timeouts: [String: Task<Void, Never>] = [:]
    /// By tab: the name a hand off gave it, so a later one may rename it, while it still has that name.
    @ObservationIgnored private var named: [String: String] = [:]
    /// By tab: the session file whose start was read for a name, and how many more turns may look for its title.
    @ObservationIgnored private var nameChecks: [String: (path: String, looksLeft: Int)] = [:]
    @ObservationIgnored private(set) var naming: Set<String> = []
    /// By tab: the one look for its title, `titleLookAgain` after a look that found none.
    @ObservationIgnored private var titleLooks: [String: Task<Void, Never>] = [:]

    init(actions: CoralActions, seams: Seams) {
        self.actions = actions
        self.seams = seams
        let (folder, maxAge) = (seams.folder, seams.maxAge)
        Task.detached(priority: .utility) { HandoffHistory.prune(folder, maxAge: maxAge) }
    }

    /// The kinds a hand off works for: the agents Chat can type into (`ChatLive`).
    static let kinds: Set<AgentKind> = [.claudeCode, .codex]

    func entry(for tab: String?) -> Entry? { tab.flatMap { entries[$0] } }

    /// A live agent tab of a kind Chat types into, with no hand off running.
    func canHandOff(_ tab: TabItem) -> Bool {
        guard Self.kinds.contains(tab.kind), entries[tab.id] == nil, tab.handedOffTo == nil,
              let launch = model.launches[tab.id] else { return false }
        // A build room's agent (P8.8) hands off nothing: the note would start a plain session outside its room.
        return launch.state == .started && !launch.isSample && launch.room == nil && seams.canType(tab)
    }

    /// A hand off whose new session starts in another project's folder (a drop, Figma AG4): one that can hand off, out
    /// of a worktree (it stays with its repo), into a project with a folder that isn't Home (no agent starts in ~).
    func canHandOff(_ tab: TabItem, into project: String) -> Bool {
        guard project != tab.projectID, !model.isHome(project), model.launches[tab.id]?.worktree == nil,
              model.projects.first(where: { $0.id == project })?.folder != nil else { return false }
        return canHandOff(tab)
    }

    // MARK: Ask (HO1)

    /// ⇧H or the header's Hand off: asks the agent for its note. A tab already handing off shows its card again. A
    /// drop on another project (`project`) starts the new session there.
    func request(_ tab: TabItem, into project: String? = nil) {
        guard canHandOff(tab) else {
            if entries[tab.id] == nil { actions.showToast(Toast(text: "Hand off works on a running Claude Code or Codex tab")) }
            return
        }
        let entry = Entry(id: UUID(), tab: tab.id, requestedAt: seams.now(), stage: .writing, kind: tab.kind,
                          project: project)
        entries[tab.id] = entry
        // Finds the session file now, for a tab whose Chat never showed.
        _ = seams.transcript(tab.id)
        actions.updateTab(tab.id) { $0.handingOff = true }
        scheduleTimeout(tab.id, id: entry.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let sent = await self.seams.send(HandoffPrompt.request, tab)
            guard self.entries[tab.id]?.id == entry.id, !sent else { return }
            // Never reached the agent: nothing to wait for.
            self.drop(tab.id)
            self.actions.showToast(Toast(text: "Couldn't ask \(tab.agentName) for a note. Try again in a moment."))
        }
    }

    /// Esc while it writes, or Not now on the card: the hand off goes. The agent keeps going.
    func cancel(_ tab: String) {
        guard entries[tab] != nil else { return }
        drop(tab)
    }

    // MARK: The note

    /// A hook state for a tab: each turn end looks in the session file for the reply to Coral's request. A turn
    /// that was already running when the request went in ends with another prompt last, so it never counts.
    func agentState(_ state: AgentStatus, of tab: String) {
        name(tab, turnEnded: state == .done || state == .idle)
        guard let entry = entries[tab], entry.stage == .writing, state == .done || state == .idle else { return }
        capture(tab, id: entry.id)
    }

    /// The agent quit: no note will come, so the fallback note now.
    func agentGone(_ tab: String) {
        guard entries[tab]?.stage == .writing else { return }
        fallBack(tab)
    }

    /// The tab closed: its hand off goes, history and all.
    func tabClosed(_ tab: String) {
        named[tab] = nil
        nameChecks[tab] = nil
        titleLooks.removeValue(forKey: tab)?.cancel()
        guard entries[tab] != nil else { return }
        drop(tab)
    }

    private func capture(_ tab: String, id: UUID) {
        guard let path = seams.transcript(tab)?.path else { return }
        let (noteReply, reads, every) = (seams.noteReply, seams.reads, seams.retryEvery)
        Task { @MainActor [weak self] in
            for attempt in 0..<reads {
                if attempt > 0 { try? await Task.sleep(for: every) }
                let reply = await noteReply(path)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let self, self.entries[tab]?.id == id, self.entries[tab]?.stage == .writing else { return }
                if !reply.isEmpty {
                    self.ready(tab, note: reply, fallback: false)
                    return
                }
            }
        }
    }

    private func fallBack(_ tab: String) {
        let title = model.tabs.first { $0.id == tab }?.title ?? "This task"
        ready(tab, note: HandoffPrompt.fallback(task: title, lastMessage: nil), fallback: true)
    }

    private func ready(_ tab: String, note: String, fallback: Bool) {
        guard var entry = entries[tab] else { return }
        entry.stage = .ready
        entry.note = note
        entry.noteIsFallback = fallback
        entries[tab] = entry
        timeouts.removeValue(forKey: tab)?.cancel()
        prepareHistory(tab, id: entry.id)
    }

    private func scheduleTimeout(_ tab: String, id: UUID) {
        let timeout = seams.timeout
        timeouts[tab] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.entries[tab]?.id == id, self.entries[tab]?.stage == .writing
            else { return }
            self.fallBack(tab)
        }
    }

    // MARK: The card (HO2)

    func beginEdit(_ tab: String) {
        guard entries[tab]?.stage == .ready else { return }
        entries[tab]?.editing = true
    }

    func endEdit(_ tab: String, note: String?) {
        guard var entry = entries[tab] else { return }
        entry.editing = false
        if let text = note?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text != entry.note {
            entry.note = text
            entry.noteIsFallback = false
        }
        entries[tab] = entry
    }

    /// Continue in.
    func choose(_ kind: AgentKind, for tab: String) {
        guard entries[tab]?.stage == .ready, Self.kinds.contains(kind) else { return }
        entries[tab]?.kind = kind
    }

    /// Start new session (HO3): a new tab of the chosen kind right under the old one, the note and history as its
    /// first prompt. The old tab stays, marked handed off.
    func start(_ tab: String) async {
        guard var entry = entries[tab], entry.stage == .ready, let note = entry.note,
              let old = model.tabs.first(where: { $0.id == tab }) else { return }
        entry.stage = .starting
        entry.editing = false
        entries[tab] = entry
        let history = await historyPath(tab)
        let folder = history.map { ($0 as NSString).deletingLastPathComponent }
        if let folder { Self.writeNote(note, in: folder) }
        let prompt = HandoffPrompt.continuePrompt(note: note, history: history)
        let opened = await open(entry.kind, old, prompt, folder.map { [$0] } ?? [], entry.project)
        if history == nil, let late = histories[tab] {
            // Written after Start stopped waiting: nobody points to it.
            Task { if let path = await late.value { HandoffHistory.remove(path) } }
        }
        guard entries[tab]?.id == entry.id else { return }
        guard let opened else {
            entries[tab]?.stage = .ready
            actions.showToast(Toast(text: "Couldn't start the new session. The note is still here."))
            return
        }
        histories[tab] = nil
        entries[tab] = nil
        actions.updateTab(tab) {
            $0.handingOff = false
            $0.handedOffTo = opened
        }
        actions.updateTab(opened) {
            $0.continuedFrom = old.agentName
            $0.continuedFromTab = old.id
        }
        // It opened with the old tab's name: one Coral gave stays Coral's, so the note's title may replace it.
        if mayName(old) { named[opened] = old.title }
    }

    // MARK: The new session's name

    /// A tab still on a name Coral gave it: "Terminal", "New session", its task's first words, or a hand off's title.
    /// A name the person typed stays.
    func mayName(_ tab: TabItem) -> Bool {
        let task = model.launches[tab.id]?.task ?? ""
        return tab.title.isEmpty || tab.title == TabNames.newSession || tab.title == AgentKind.shell.displayName
            || (!task.isEmpty && tab.title == TabNames.title(fromTask: task)) || named[tab.id] == tab.title
    }

    /// Any agent tab's turn: names the tab once per session file, while its name is still Coral's. A session that
    /// continues a hand off (Coral's, or the person's own `/handoff` file) takes the note's title; any other takes
    /// the agent's own title for it (Claude Code's, Antigravity's), or its first prompt's words when the agent gives
    /// none (Codex, or no title by the fourth turn end).
    private func name(_ id: String, turnEnded: Bool) {
        guard !naming.contains(id), let tab = model.tabs.first(where: { $0.id == id }), tab.isAgent, mayName(tab)
        else { return }
        naming.insert(id)
        let (sessionPath, handoffName) = (seams.sessionPath, seams.handoffName)
        Task { @MainActor [weak self] in
            defer { self?.naming.remove(id) }
            guard let path = await sessionPath(id), let self,
                  // A note with no title waits for the session's own: looked for again as turns end.
                  self.nameChecks[id].map({ $0.path != path || ($0.looksLeft > 0 && turnEnded) }) ?? true
            else { return }
            let found = await handoffName(path)
            // The tab closed meanwhile.
            guard self.model.tabs.contains(where: { $0.id == id }) else { return }
            let title: String
            switch found {
            case nil:
                // No prompt in the file yet: the next turn looks again.
                return
            case .session(let t?, _)?:
                self.nameChecks[id] = (path, 0)
                title = t
            case .session(nil, let prompt)?:
                let left = self.nameChecks[id].map { $0.path == path ? $0.looksLeft : 4 } ?? 4
                // Claude Code and Antigravity title a session themselves early on: wait a few turn ends for it.
                if [.claudeCode, .antigravity].contains(self.model.tabs.first(where: { $0.id == id })?.kind), left > 1 {
                    self.nameChecks[id] = (path, left - 1)
                    if left == 4 { self.lookForTitleLater(id, path: path) }
                    return
                }
                self.nameChecks[id] = (path, 0)
                guard let prompt else { return }
                title = prompt
            case .untitled(sessionTitle: nil)?:
                // Claude Code titles a session after its first turn or so: a few more turn ends look for it.
                let left = self.nameChecks[id].map { $0.path == path ? $0.looksLeft : 4 } ?? 4
                self.nameChecks[id] = (path, max(left - 1, 0))
                if left == 4 { self.lookForTitleLater(id, path: path) }
                return
            case .title(let t)?, .untitled(sessionTitle: let t?)?:
                self.nameChecks[id] = (path, 0)
                title = t
            }
            self.apply(title, to: id)
        }
    }

    /// Names the tab, while its name is still Coral's and it isn't being renamed by hand.
    private func apply(_ title: String, to id: String) {
        guard let tab = model.tabs.first(where: { $0.id == id }), mayName(tab), model.renamingTabID != id else { return }
        titleLooks.removeValue(forKey: id)?.cancel()
        named[id] = title
        actions.updateTab(id) { $0.title = title }
    }

    /// One more look for the session's own title, mid-turn: only a title found names the tab. With none, turn ends
    /// go on looking, and the first prompt still names it after the fourth.
    private func lookForTitleLater(_ id: String, path: String) {
        guard titleLooks[id] == nil else { return }
        let (wait, handoffName) = (seams.titleLookAgain, seams.handoffName)
        titleLooks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, self?.nameChecks[id]?.path == path else { return }
            let title: String? = switch await handoffName(path) {
            case .session(let t?, _)?, .title(let t)?, .untitled(sessionTitle: let t?)?: t
            default: nil
            }
            guard let self, !Task.isCancelled, self.nameChecks[id]?.path == path else { return }
            self.titleLooks[id] = nil
            guard let title else { return }
            self.nameChecks[id] = (path, 0)
            self.apply(title, to: id)
        }
    }

    /// The name a session file gives its tab: nil while it has no prompt yet. Its first prompt continues Coral's note
    /// (inline) or names the person's own handoff file (its first 8 KB read, a regular file only).
    @Sendable nonisolated static func handoffName(_ path: String) async -> HandoffName? {
        await Task.detached(priority: .utility) {
            guard let prompt = SessionStory.firstPrompt(transcriptAt: path) else { return nil }
            let note: String?
            if let inline = HandoffPrompt.note(inContinuePrompt: prompt) {
                note = inline
            } else if let file = HandoffPrompt.noteFile(inPrompt: prompt) {
                note = noteHead(file)
            } else {
                let own = SessionStory.sessionTitle(transcriptAt: path).flatMap(HandoffPrompt.shortTitle)
                return .session(title: own, prompt: prompt.hasPrefix("/") ? nil : HandoffPrompt.shortTitle(prompt))
            }
            if let title = note.flatMap(HandoffPrompt.title(fromNote:)) { return .title(title) }
            let own = SessionStory.sessionTitle(transcriptAt: path).flatMap(HandoffPrompt.shortTitle)
            // "Continue from handoff document" names the hand off, not the work.
            let says = own.flatMap { $0.range(of: #"hand ?off"#, options: [.regularExpression, .caseInsensitive]) == nil ? $0 : nil }
            return .untitled(sessionTitle: says)
        }.value
    }

    /// Opened without following a link or waiting on a pipe, then checked as a regular file, so nothing swapped in
    /// after a check is read.
    nonisolated private static func noteHead(_ path: String) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (try? handle.read(upToCount: 8 << 10)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: History

    /// Starts writing the history file as the note comes in, so Start rarely waits for it.
    private func prepareHistory(_ tab: String, id: UUID) {
        guard histories[tab] == nil, let transcript = seams.transcript(tab)?.path,
              let old = model.tabs.first(where: { $0.id == tab }) else { return }
        let kind: CoralKit.AgentKind = old.kind == .codex ? .codex : .claudeCode
        let folder = model.launches[tab]?.workingFolder ?? ""
        let (dir, task, maxAge) = (seams.folder, old.title, seams.maxAge)
        histories[tab] = Task.detached(priority: .utility) {
            HandoffHistory.prune(dir, maxAge: maxAge)
            return HandoffHistory.write(transcript: transcript, kind: kind, id: id, task: task, folder: folder, in: dir)
        }
    }

    /// The history file once written, or nil when there is none or it takes longer than `historyWait`.
    private func historyPath(_ tab: String) async -> String? {
        guard let task = histories[tab] else { return nil }
        let wait = seams.historyWait
        // A task group would wait for the write too; this resumes on whichever comes first.
        return await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            let once = Once()
            let finish: @MainActor (String?) -> Void = { path in
                guard !once.done else { return }
                once.done = true
                done.resume(returning: path)
            }
            Task { @MainActor in finish(await task.value) }
            Task { @MainActor in
                try? await Task.sleep(for: wait)
                finish(nil)
            }
        }
    }

    @MainActor private final class Once { var done = false }

    /// The hand off went away: its history folder too. Not while it starts: the new tab is being pointed to it.
    private func drop(_ tab: String) {
        let starting = entries[tab]?.stage == .starting
        entries[tab] = nil
        actions.updateTab(tab) { $0.handingOff = false }
        timeouts.removeValue(forKey: tab)?.cancel()
        guard let task = histories.removeValue(forKey: tab), !starting else { return }
        Task { if let path = await task.value { HandoffHistory.remove(path) } }
    }

    /// The note beside the history, so the new tab's "Handoff note" chip opens it on the right.
    nonisolated static func writeNote(_ note: String, in folder: String) {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(noteName)
        guard (try? Data(note.utf8).write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    nonisolated static let noteName = "note.md"

    /// The note in a Claude Code or Codex session file: the last reply after Coral's request, when that request is the
    /// newest prompt. Nil before the reply is in, or once another prompt came after it. Read off the main thread.
    @Sendable nonisolated static func noteReply(_ path: String) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let entries = ConversationReader.page(transcriptAt: path, before: nil, limit: 60)?.entries,
                  let i = entries.lastIndex(where: { $0.kind == .prompt }),
                  HandoffPrompt.isRequest(entries[i].text) else { return nil }
            return entries[(i + 1)...].last { $0.kind == .reply }?.text
        }.value
    }

    /// Where every window's hand off folders go.
    nonisolated static var folder: URL {
        AgentGuard.appSupportFolder.appendingPathComponent("Handoffs", isDirectory: true)
    }

    /// The history path a new tab's first prompt points to (`HandoffPrompt.continuePrompt`), and its note beside it.
    /// Only a `history.md` in its own folder right inside `under`: the chips open what they name, and a message can
    /// say anything.
    nonisolated static func files(inPrompt text: String, under root: URL = folder) -> (history: String, note: String)? {
        guard let path = HandoffPrompt.historyPath(inContinuePrompt: text) else { return nil }
        let history = URL(fileURLWithPath: path).standardizedFileURL
        let own = history.deletingLastPathComponent()
        guard history.lastPathComponent == "history.md", UUID(uuidString: own.lastPathComponent) != nil,
              own.deletingLastPathComponent().path == root.standardizedFileURL.path else { return nil }
        return (history.path, own.appendingPathComponent(noteName).path)
    }
}
