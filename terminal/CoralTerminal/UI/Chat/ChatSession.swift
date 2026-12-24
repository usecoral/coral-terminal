import CoralHistory
import CoralKit
import Foundation
import Observation
import SwiftUI
import TerminalKit

/// One thing in the Chat face: a conversation entry, with a reply already taken apart into blocks.
struct ChatItem: Identifiable, Equatable, Sendable {
    let entry: ConversationEntry
    /// Replies only.
    let blocks: [ReplyBlock]
    /// A prompt a mod sent (I3.3): drawn as Coral's "From GitHub" bubble, never as the person's own.
    private(set) var fromMod: ModSendMark?
    /// A prompt framed like a mod's send that no send of this window's claims: drawn as "Unverified mod message",
    /// never as the person's own.
    private(set) var unverifiedMod = false
    /// The entry's id, or for a mod's message its mark's: the bubble keeps one identity from the moment it went in to
    /// the file's own copy of it, so nothing fades or jumps.
    private(set) var id: String

    init(_ entry: ConversationEntry) {
        self.entry = entry
        blocks = entry.kind == .reply ? ReplyBlock.make(entry.text, drafts: true) : []
        id = entry.id
    }

    /// The message the mark went in as: the file's prompt, or (`entry` nil) the mark alone until the file has it.
    init(mark: ModSendMark, entry: ConversationEntry? = nil) {
        self.entry = entry ?? ConversationEntry(id: Self.modID(mark), kind: .prompt, at: mark.at, text: mark.text,
                                                origin: .mac)
        blocks = []
        fromMod = mark
        id = Self.modID(mark)
    }

    /// A prompt framed like a mod's send that no mark claims.
    init(unverified entry: ConversationEntry) {
        self.init(entry)
        unverifiedMod = true
    }

    nonisolated static func modID(_ mark: ModSendMark) -> String { "mod-send-\(mark.id.uuidString)" }

    /// A mod's bubble the file doesn't have yet: not one of the file's entries.
    var isPendingMod: Bool { fromMod != nil && entry.id == id }
}

/// One agent tab's conversation, read from its session file (read only, in place, off the main thread). Pages
/// of `pageSize` entries; "Show earlier" prepends the page before. While the tab's Chat face shows, the file
/// is checked every 2 s and read again when it changed.
@MainActor
@Observable
final class ChatSession {
    enum State: Equatable {
        /// Waiting for the file to be found or read.
        case loading
        case loaded
        /// No file, or one that can't be read or holds nothing Coral knows.
        case empty
    }

    nonisolated static let pageSize = 150

    let tabID: String
    private(set) var file: URL?
    private(set) var state: State = .loading
    private(set) var items: [ChatItem] = []
    private(set) var hasOlder = false
    /// While working: what the agent is doing now ("Reading AgentDetector.swift").
    private(set) var now: String?
    /// What the user sent that the agent hasn't read yet, oldest first: Claude Code's own queue from its file, then
    /// what went in from Chat and isn't in the file yet (Codex writes a message only once it reads it).
    private(set) var queued: [Queued] = []
    /// Code blocks that are the text of a file the agent wrote, by block text: the file's full path (`CodeFiles`).
    private(set) var codeFiles: [String: String] = [:]
    /// Files the replies name in code style (`docs/TEST.md`) that exist, by the name as written: the full path.
    private(set) var mentions: [String: String] = [:]
    /// The folder the agent works in, so names in its replies resolve. Set by the store for a live tab.
    @ObservationIgnored var folder: String?
    @ObservationIgnored private var fileQueued: [String] = []
    @ObservationIgnored private var sent: [(id: UUID, text: String, at: Date)] = []
    /// What the person just sent to an agent at rest, shown as their message from the moment they press send until the
    /// file has it: the agent writes its file a moment later. Never among `items`, which are only the file's.
    private(set) var fresh: [ChatItem] = []
    /// Messages shown as sent that haven't gone in yet, oldest first (they go in one at a time).
    @ObservationIgnored private var going: [UUID] = []
    /// The file's prompts that took a fresh message's place: each shows where that message was, with no transition.
    @ObservationIgnored private(set) var freshTakenBy: Set<String> = []
    /// What mods sent into this tab (I3.3, `AgentSendQueue`), oldest first, and the file's prompt each one turned out
    /// to be, by mark: the same prompt stays marked on every read.
    @ObservationIgnored private var modMarks: [ModSendMark] = []
    /// The agent session this tab's file is (`ChatStore`): a mark matches a prompt only in the session it went to.
    @ObservationIgnored private var modSession: String?
    /// When that session became this tab's: a mark with no session of its own waits as a bubble only if it went in
    /// after, in this conversation.
    @ObservationIgnored private var modSessionSince: Date?

    struct Queued: Identifiable, Equatable {
        var id: String
        var text: String
    }

    /// A message sent from Chat waits at most this long to show up in the file.
    nonisolated static let sentLimit: TimeInterval = 600

    // MARK: What is drawn

    /// How many of the newest entries Chat draws when it opens: every entry drawn is laid out, so a long
    /// conversation would make each click on its tab wait. "Show earlier" draws more.
    nonisolated static let drawnAtOpen = 30
    nonisolated static let drawnMore = 60
    /// Past this many, the reader's next send (which goes to the end anyway) draws only the newest again.
    nonisolated static let drawnLimit = 120
    /// The first entry drawn; nil: all of them.
    private(set) var drawnFrom: String?

    /// The entries Chat draws: the newest ones, from `drawnFrom`.
    var drawn: [ChatItem] {
        guard let drawnFrom else { return items }
        // The entry may have gone (a mod's bubble that became the file's copy).
        guard let i = items.firstIndex(where: { $0.id == drawnFrom }) else { return items.suffix(Self.drawnAtOpen) }
        return Array(items[i...])
    }

    /// There is more before the first entry drawn, read already or still in the file.
    var hasEarlier: Bool { hasOlder || drawnFrom != nil && drawnFrom != items.first?.id }

    /// Only the newest entries from now on: Chat was left, or its reader goes to the end.
    func drawNewest() {
        let first = items.count > Self.drawnAtOpen ? items[items.count - Self.drawnAtOpen].id : nil
        if first != drawnFrom { drawnFrom = first }
    }

    /// "Show earlier": entries already read first, then the page before them.
    func showEarlier() {
        guard let anchor = drawn.first?.id, let i = items.firstIndex(where: { $0.id == anchor }), i > 0 else {
            loadOlder()
            return
        }
        drawnFrom = i > Self.drawnMore ? items[i - Self.drawnMore].id : nil
        change = .prepended(anchor: anchor)
        revision += 1
    }

    private(set) var loadingOlder = false
    /// Entries that arrived at the end since the last refresh (the "↓ N new" pill counts them).
    private(set) var appended = 0
    /// Bumped on every change to `items`, so the view can follow the end.
    private(set) var revision = 0
    /// What the last bump of `revision` did, so the view knows whether to follow the end or hold its place.
    private(set) var change: Change = .reset
    /// A live tab's session (T5.1, `follow`): its own file, never a sample one.
    private(set) var live = false
    /// A just-started tab's task (T5.16), shown as its first message until the agent's file has entries.
    private(set) var startTask: ChatItem?
    /// The file's prompt that took the start task's place: it shows where that message was, with no transition.
    private(set) var startTaskTakenBy: String?
    /// The agent hasn't drawn its screen yet (T5.16): Chat says "Starting Codex…", never "Nothing here yet".
    private(set) var agentStarting = false
    /// Whether its start still runs (its shell, its script, a worktree's setup); set with `setStart`.
    @ObservationIgnored private var launching: (@MainActor () -> Bool)?
    /// Whether the agent has drawn its screen; set with `setStart`.
    @ObservationIgnored private var agentShowing: (@MainActor () -> Bool)?
    /// When the launch started; nil when unknown, so the agent counts as ready.
    @ObservationIgnored private var startedAt: Date?

    /// The start task's id until the file shows it.
    nonisolated static let startTaskID = "start-task"
    /// An agent that hasn't drawn a screen Coral knows by this long after its start counts as ready anyway.
    nonisolated static let startingLimit: TimeInterval = 15

    enum Change: Equatable {
        /// A new file or the first page: start at the end.
        case reset
        /// Read again: entries changed or arrived at the end.
        case updated
        /// Older entries went in front of this one (it was first).
        case prepended(anchor: String)
    }

    @ObservationIgnored private var modified: Date?
    @ObservationIgnored private var working = false
    /// Each read carries the generation it started in; a read for an older file or an older ask is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading = false
    /// How long the last read took, so a big file isn't read again more often than it can be.
    @ObservationIgnored private var lastReadTook: TimeInterval = 0
    @ObservationIgnored private var lastRead = Date.distantPast
    /// A live tab's (T5.1) way to its file while there is none yet: Claude Code writes its file at the first message,
    /// and a Codex id comes with its first hook. Each refresh with no file runs it again.
    @ObservationIgnored var locate: (@Sendable () -> URL?)?
    /// Bumped by `follow`, so a look for an older id never lands.
    @ObservationIgnored private var locateGeneration = 0
    @ObservationIgnored private var locating = false

    /// `starting`: the tab's agent is starting now, so Chat's first frame says so.
    init(tabID: String, starting: Bool = false) {
        self.tabID = tabID
        agentStarting = starting
    }

    /// Points the session at a file (nil: no session). A new file starts over.
    func setFile(_ url: URL?, working: Bool? = nil) {
        guard url != file || state == .loading else { return }
        let found = file == nil && url != nil
        file = url
        if let working { self.working = working }
        generation += 1
        modified = nil
        // Another conversation (`/clear`, a new session): what waited for the old one won't show in it.
        sent = []
        // The first message is what makes the agent write a file: it stays until that file shows it.
        if !found { fresh = [] }
        freshTakenBy = []
        drawnFrom = nil
        startTaskTakenBy = nil
        lastTurnEnded = nil
        fileQueued = []
        withAnimation(Motion.standard) {
            items = []
            hasOlder = false
            now = nil
            queued = []
            codeFiles = [:]
            mentions = [:]
            appended = 0
            loadingOlder = false
            state = url == nil ? .empty : .loading
        }
        change = .reset
        revision += 1
        if url != nil { reload() }
    }

    /// The tab started or stopped working: the newest turn's end and the "now" line depend on it.
    func setWorking(_ working: Bool) {
        guard working != self.working else { return }
        self.working = working
        if working { setAwaiting(false) }
        if file != nil {
            reload()
        } else if working {
            // A prompt went in (typed in the Terminal face, say): its file is there now, so look without waiting.
            Task { await locateFile() }
        }
    }

    /// A new launch in a live tab (T5.16). `task`: what it was started with, shown as the first message until the
    /// file has entries (nil or blank: none). `startedAt`: when it started. `showing`: whether its agent has drawn
    /// its screen; until then Chat says the agent is starting. `launching`: whether its start still runs.
    func setStart(task: String?, startedAt: Date?, launching: @escaping @MainActor () -> Bool = { false },
                  showing: @escaping @MainActor () -> Bool) {
        self.launching = launching
        agentShowing = showing
        self.startedAt = startedAt
        startTaskTakenBy = nil
        let text = task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let entry = ConversationEntry(id: Self.startTaskID, kind: .prompt, at: startedAt ?? Date(), text: text,
                                      origin: .mac)
        withAnimation(Motion.standard) { startTask = text.isEmpty ? nil : ChatItem(entry) }
        checkStarting()
    }

    /// The agent's process started: its limits count from here, also when no Chat face was looking meanwhile.
    func launched(at now: Date) {
        startedAt = now
        checkStarting(now: now)
    }

    /// Looks again whether the agent has drawn its screen (the Chat face asks every 250 ms while it starts), and
    /// drops a start task its file never showed by `ChatStore.startTaskWindow` after the start: the agent quit
    /// before it wrote anything, or Coral can't find its file.
    func checkStarting(now: Date = Date()) {
        // The limits below count from the agent's own start: a worktree's setup may take minutes before it.
        let launching = launching?() ?? false
        if launching { startedAt = now }
        if startTask != nil, items.isEmpty,
           now.timeIntervalSince(startedAt ?? .distantPast) >= ChatStore.startTaskWindow {
            withAnimation(Motion.standard) { startTask = nil }
        }
        let starting = launching || startedAt.map { now.timeIntervalSince($0) < Self.startingLimit } == true
            && !(agentShowing?() ?? true)
        guard starting != agentStarting else { return }
        withAnimation(Motion.standard) { agentStarting = starting }
    }

    /// A live tab (T5.1): reads the file `locate` finds, or has none (`.empty`) and looks again on each refresh.
    /// nil: the tab has no session id yet.
    func follow(_ locate: (@Sendable () -> URL?)?) {
        live = true
        self.locate = locate
        locateGeneration += 1
        let ask = locateGeneration
        guard let locate else {
            setFile(nil)
            return
        }
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { locate() }.value
            guard let self, ask == self.locateGeneration else { return }
            self.setFile(found)
        }
    }

    /// Reads the newest page again if the file changed since the last read. With no file, looks for a live tab's.
    func refreshIfChanged() async {
        checkStarting()
        guard let file else {
            await locateFile()
            return
        }
        guard !reading, state != .loading else { return }
        // A big file takes a while to read; give it at least twice that between reads.
        guard Date().timeIntervalSince(lastRead) >= max(0, lastReadTook * 2) else { return }
        let path = file.path
        let date = await Task.detached(priority: .utility) { Self.modificationDate(path) }.value
        guard file == self.file, date != modified else { return }
        reload()
    }

    /// Reads the file again as it changes, while Chat shows it: a reply shows as the agent writes it, not on the next
    /// 2 s check. Ends when the task is cancelled.
    func followChanges() async {
        guard let file else { return }
        for await _ in Self.changes(of: file.path) {
            // Lines come in bursts, and a slow read must not run back to back (`refreshIfChanged` keeps the same rule).
            let wait = max(0.12, lastRead.addingTimeInterval(max(0.3, lastReadTook * 2.5)).timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(wait))
            while reading, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            guard !Task.isCancelled, file == self.file else { return }
            await refreshIfChanged()
        }
    }

    /// Yields when the file is written; changes that come before the last one was taken count as one.
    nonisolated private static func changes(of path: String) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            // The 2 s check still sees it.
            guard fd >= 0 else { stream.finish(); return }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend],
                                                                   queue: .global(qos: .userInitiated))
            source.setEventHandler { stream.yield() }
            source.setCancelHandler { close(fd) }
            stream.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }

    private func locateFile() async {
        guard let locate, !locating else { return }
        locating = true
        let ask = locateGeneration
        let found = await Task.detached(priority: .utility) { locate() }.value
        locating = false
        guard ask == locateGeneration, file == nil, let found else { return }
        setFile(found)
    }

    /// The newest page, merged into what is on screen: older entries already loaded stay.
    func reload() {
        guard let file else { return }
        let ask = generation
        let path = file.path
        let working = working
        let folder = folder
        let known = Self.unmarked(items)
        reading = true
        let started = Date()
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.read(path, before: nil, working: working, folder: folder, known: known)
            }.value
            guard let self else { return }
            self.reading = false
            self.lastRead = Date()
            self.lastReadTook = Date().timeIntervalSince(started)
            // A late answer for another file (the tab was pointed elsewhere) never lands here.
            guard ask == self.generation, file == self.file else { return }
            self.apply(result)
        }
    }

    /// "Show earlier": the page before the first entry, put in front without moving what's on screen.
    func loadOlder() {
        // The oldest of the file's own entries is the cursor, never a mod's bubble waiting for its copy.
        guard let file, hasOlder, !loadingOlder, let head = items.first(where: { !$0.isPendingMod }) else { return }
        let first = head.entry.id
        let anchor = head.id
        let ask = generation
        let path = file.path
        let working = working
        let folder = folder
        withAnimation(Motion.standard) { loadingOlder = true }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.read(path, before: first, working: working, folder: folder)
            }.value
            guard let self, ask == self.generation, file == self.file else { return }
            withAnimation(Motion.standard) { self.loadingOlder = false }
            guard let page = result.page, self.items.first(where: { !$0.isPendingMod })?.entry.id == first else { return }
            self.codeFiles.merge(page.codeFiles) { new, _ in new }
            self.mentions.merge(page.mentions) { new, _ in new }
            // The file's ids, those a mod's mark took over among them.
            let known = Set(self.items.map(\.entry.id))
            let older = page.items.filter { !known.contains($0.id) }
            self.hasOlder = page.hasOlder
            guard !older.isEmpty else { return }
            // All that was read shows once the reader asked for a page before it.
            self.drawnFrom = nil
            self.items = older + self.items
            self.change = .prepended(anchor: anchor)
            self.revision += 1
        }
    }

    /// Counts the reader's own sends that went in (`showEnd`): the Chat face scrolls to the end on each.
    private(set) var endRequests = 0

    /// An entry to bring into view (All code's "show in chat"), with a serial so the same one can be asked again.
    private(set) var revealRequest: (id: String, serial: Int)?

    func reveal(_ id: String) {
        // Before the entries drawn: draw from a little above it.
        if let i = items.firstIndex(where: { $0.id == id }), !drawn.contains(where: { $0.id == id }) {
            drawnFrom = items[max(0, i - 5)].id
        }
        revealRequest = (id, (revealRequest?.serial ?? 0) + 1)
    }

    /// The reader's message went in and nothing has come back yet: the "Thinking" line shows under it until the
    /// agent starts working or writes anything after it (60 s at most, in case neither is ever seen).
    private(set) var awaiting = false
    @ObservationIgnored private var awaitTimeout: Task<Void, Never>?

    /// The person pressed send: their message shows at once, before the agent has it, and the face goes to the end.
    /// Gives its id for `sendFailed`; nil when there is nothing to show (a command, images with no words).
    func sending(_ text: String, now: Date = Date()) -> UUID? {
        endRequests += 1
        if drawn.count > Self.drawnLimit { drawNewest() }
        setAwaiting(true)
        guard let text = Self.shownWhenSent(text) else { return nil }
        let id = UUID()
        going.append(id)
        withAnimation(Motion.standard) {
            if working {
                sent.append((id, text, now))
                queued = Self.queued(file: fileQueued, sent: sent)
            } else {
                fresh.append(ChatItem(ConversationEntry(id: id.uuidString, kind: .prompt, at: now, text: text, origin: .mac)))
            }
        }
        return id
    }

    /// It went in.
    func sendArrived(_ id: UUID?) { going.removeAll { $0 == id } }

    /// It didn't go in: its words are back in the message box, or Coral can't say, so it no longer shows as sent.
    /// `behind`: nor did any message that waited behind it (`SendLine`).
    func sendFailed(_ id: UUID?, behind: Bool) {
        let gone = Set(behind ? going + [id].compactMap { $0 } : [id].compactMap { $0 })
        going.removeAll { gone.contains($0) }
        if going.isEmpty { setAwaiting(false) }
        guard !gone.isEmpty else { return }
        withAnimation(Motion.standard) {
            sent.removeAll { gone.contains($0.id) }
            fresh.removeAll { message in gone.contains { $0.uuidString == message.id } }
            queued = Self.queued(file: fileQueued, sent: sent)
        }
    }

    /// What a sent message shows as before the file has it. A command (`/clear`, `!ls`) may never show as a prompt.
    private static func shownWhenSent(_ text: String?) -> String? {
        guard let text = normalized(text), !text.isEmpty, !text.hasPrefix("/"), !text.hasPrefix("!") else { return nil }
        return text
    }

    /// Fresh messages the file still doesn't show, and its prompts that are the others: any prompt of the person's
    /// written since (the agent may keep the words another way; one with no time counts when it isn't among the entries read `before`).
    /// One the agent queued shows in its queue instead.
    nonisolated static func stillFresh(_ fresh: [ChatItem], items: [ChatItem], before: Set<String> = [], fileQueued: [String] = [],
                                       now: Date = Date()) -> (left: [ChatItem], takenBy: Set<String>) {
        guard !fresh.isEmpty else { return ([], []) }
        var prompts = items.filter { $0.entry.kind == .prompt && $0.fromMod == nil && !$0.unverifiedMod }
        var inQueue = fileQueued.compactMap { normalized(withoutPlaceholders($0)) }
        var takenBy: Set<String> = []
        let left = fresh.filter { message in
            guard let at = message.entry.at, now.timeIntervalSince(at) < sentLimit else { return false }
            if let i = inQueue.firstIndex(of: message.entry.text) {
                inQueue.remove(at: i)
                return false
            }
            guard let i = prompts.firstIndex(where: { prompt in
                prompt.entry.at.map { $0 >= at - 1 } ?? !before.contains(prompt.id)
            }) else { return true }
            takenBy.insert(prompts.remove(at: i).id)
            return false
        }
        return (left, takenBy)
    }

    /// The reader's message went in: the face shows the end and follows the reply. Sent while the agent works, the
    /// message waits as queued until the agent's file has it (an idle agent reads it at once). A command (`/clear`,
    /// `!ls`) may never show as a prompt, so it doesn't wait.
    func showEnd(sent text: String? = nil) {
        endRequests += 1
        setAwaiting(true)
        guard working, let text = Self.shownWhenSent(text) else { return }
        sent.append((UUID(), text, Date()))
        withAnimation(Motion.standard) { queued = Self.queued(file: fileQueued, sent: sent) }
    }

    /// A card of Coral's own opened at the end (/mcp): the reader sees it, and nothing is awaited of the agent.
    func showCard() { endRequests += 1 }

    /// As the host types it and the agent's file keeps it: one kind of line break, no space around.
    nonisolated static func normalized(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Messages sent from Chat that the file doesn't show yet: each prompt (since 5 s before it was sent) or queued
    /// line in the file takes one with the same text; older than `sentLimit`, it's dropped. A message sent with
    /// images (T5.7) is in the file with the agent's placeholders around its words ("[Image #7] and in dark mode"):
    /// it is the same message.
    nonisolated static func unseen(_ sent: [(id: UUID, text: String, at: Date)], items: [ChatItem], fileQueued: [String],
                                   now: Date = Date()) -> [(id: UUID, text: String, at: Date)] {
        var prompts = items.filter { $0.entry.kind == .prompt }
            .map { (text: normalized($0.entry.text) ?? "", plain: normalized(withoutPlaceholders($0.entry.text)) ?? "",
                    at: $0.entry.at) }
        var inQueue = fileQueued.compactMap(normalized)
        return sent.filter { message in
            guard now.timeIntervalSince(message.at) < sentLimit else { return false }
            if let i = prompts.firstIndex(where: {
                ($0.text == message.text || $0.plain == message.text) && ($0.at ?? .distantFuture) >= message.at - 5
            }) {
                prompts.remove(at: i)
                return false
            }
            if let i = inQueue.firstIndex(where: { $0 == message.text || normalized(withoutPlaceholders($0)) == message.text }) {
                inQueue.remove(at: i)
                return false
            }
            return true
        }
    }

    /// `text` without the agents' image placeholders ("[Image #7]"), each with the space after it.
    nonisolated static func withoutPlaceholders(_ text: String) -> String {
        guard text.contains(ImagePlaceholders.marker) else { return text }
        return text.replacing(#/\[Image #[1-9][0-9]{0,8}\] ?/#, with: "")
    }

    nonisolated static func queued(file: [String], sent: [(id: UUID, text: String, at: Date)]) -> [Queued] {
        file.enumerated().map { Queued(id: "file-\($0.offset)-\($0.element.hashValue)", text: $0.element) }
            + sent.map { Queued(id: $0.id.uuidString, text: $0.text) }
    }

    private func setAwaiting(_ on: Bool) {
        awaitTimeout?.cancel()
        if awaiting != on { withAnimation(Motion.standard) { awaiting = on } }
        guard on else { return }
        awaitTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.setAwaiting(false)
        }
    }

    /// The pill was used or the view reached the end.
    func clearAppended() {
        guard appended != 0 else { return }
        withAnimation(Motion.standard) { appended = 0 }
    }

    // MARK: Reading (off the main actor)

    struct ReadResult: Sendable {
        struct Page: Sendable {
            var items: [ChatItem]
            var hasOlder: Bool
            var now: String?
            var queued: [String] = []
            var codeFiles: [String: String] = [:]
            var mentions: [String: String] = [:]
        }

        /// nil: the file is gone or can't be read.
        var page: Page?
        var modified: Date?
        /// Whether the file itself says its newest turn ended (`turnEnded`); nil when it says nothing either way.
        var turnEnded: Bool?
    }

    /// A live tab's agent finished its turn (true) or started one (false), by its own file (`turnEnded`). The window
    /// uses it only for a tab whose agent's hooks never reached the host.
    @ObservationIgnored var onTurn: (@MainActor (Bool) -> Void)?
    /// What the file last said, so `onTurn` hears only changes (and the first word).
    @ObservationIgnored private var lastTurnEnded: Bool?

    /// Whether the newest turn in the agent's file ended, from the file alone: Claude Code's last message line ends
    /// it (`stop_reason` `end_turn`, or a tool that ends the turn) and anything after a prompt keeps it going; Codex's
    /// newest `task_complete` or `turn_aborted` against its newest `task_started`; agy's
    /// `AntigravityTranscript.turnEnded`. Nil when no line decides.
    nonisolated static func interrupted(_ content: JSONValue?) -> Bool {
        let marker = "[Request interrupted by user"
        if let text = content?.string { return text.hasPrefix(marker) }
        return (content?.array ?? []).contains { block in
            if block["text"]?.string?.hasPrefix(marker) == true { return true }
            if block["content"]?.string?.hasPrefix(marker) == true { return true }
            return (block["content"]?.array ?? []).contains { $0["text"]?.string?.hasPrefix(marker) == true }
        }
    }

    /// Claude Code's own `/model` or `/effort`, and what it answered: written as the person's lines, but no turn runs.
    nonisolated private static func localCommand(_ content: JSONValue?) -> Bool {
        guard let text = content?.string else { return false }
        return ["<command-name>", "<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>"]
            .contains(where: text.hasPrefix)
    }

    nonisolated static func turnEnded(_ lines: [JSONValue]) -> Bool? {
        // agy writes no turn end of its own: its newest prompt, reply or cancel decides.
        if AntigravityTranscript.matches(lines) { return AntigravityTranscript.turnEnded(lines) }
        if PiTranscript.matches(lines) { return PiTranscript.turnEnded(lines) }
        for line in lines.reversed() {
            if line["type"]?.string == "event_msg" {
                switch line["payload"]?["type"]?.string {
                case "task_complete", "turn_aborted": return true
                case "task_started": return false
                default: continue
                }
            }
            switch line["type"]?.string {
            case "assistant":
                let reason = line["message"]?["stop_reason"]?.string
                return reason == "end_turn" || reason == "stop_sequence"
            case "user":
                if line["isMeta"]?.bool == true || localCommand(line["message"]?["content"]) { continue }
                // Esc mid-turn: Claude Code writes "[Request interrupted by user]" (or "… for tool use") and stops.
                return line["toolEndsTurn"]?.bool == true || interrupted(line["message"]?["content"])
            default:
                continue
            }
        }
        return nil
    }

    nonisolated static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// The files read last, decoded: a file is read again on every change while its Chat shows.
    nonisolated private static let cache = TranscriptCache()

    /// `known`: entries read before; one that didn't change is used again, its text already laid out in blocks.
    nonisolated static func read(_ path: String, before: String?, working: Bool, folder: String? = nil,
                                 known: [ChatItem] = []) -> ReadResult {
        let modified = modificationDate(path)
        // The newest page only: an older one says nothing about now.
        let ended = before != nil ? nil
            : Transcript.tail(path, minBytes: 64 << 10, maxBytes: 256 << 10) { turnEnded($0) != nil }.flatMap(turnEnded)
        guard let page = ConversationReader.page(transcriptAt: path, before: before, limit: pageSize, working: working,
                                                 cache: cache)
        else { return ReadResult(page: nil, modified: modified, turnEnded: ended) }
        let byID = Dictionary(known.map { ($0.entry.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = page.entries.filter { $0.kind != .unknown }.map { entry in
            if let old = byID[entry.id], old.entry == entry { return old }
            return ChatItem(entry)
        }
        let mentions = CodeFiles.mentions(items, folder: folder)
        return ReadResult(page: .init(items: items, hasOlder: page.hasOlder, now: page.now, queued: page.queued,
                                      codeFiles: CodeFiles.match(items, also: Array(mentions.values)),
                                      mentions: mentions),
                          modified: modified, turnEnded: ended)
    }

    /// Told the images of the messages in each page that is read (T5.7): the tab's own images among them were
    /// sent (`SentImages`).
    @ObservationIgnored var onImages: (([ConversationImage]) -> Void)?

    private func apply(_ result: ReadResult) {
        modified = result.modified
        if let onImages, let found = result.page?.items.flatMap(\.entry.images), !found.isEmpty { onImages(found) }
        if let ended = result.turnEnded, ended != lastTurnEnded {
            lastTurnEnded = ended
            onTurn?(ended)
        }
        // What is on screen as the file has it: a mod's marks go back on after the merge.
        let current = Self.unmarked(items)
        var read = result.page
        // Coral's own /mcp reconnects aren't the person's words, for anything that reads this conversation.
        read?.items.removeAll { MCPCards.shared.typedByCoral($0, tab: tabID) }
        guard let page = read, !(page.items.isEmpty && current.isEmpty) else {
            // A mod's message that just went in still shows (I3.3) while the file has nothing.
            let pending = Self.marking([], marks: modMarks, session: modSession, since: modSessionSince)
            withAnimation(Motion.standard) {
                items = pending
                hasOlder = false
                now = nil
                state = pending.isEmpty ? .empty : .loaded
            }
            change = .reset
            revision += 1
            return
        }
        let first = state != .loaded
        // The start task was on screen (T5.16): the file's own copy of it takes its place, where it is.
        let startTakenBy = startTask.flatMap { Self.takesStart($0, page: page) }
        // Keep older entries already on screen: everything before the new page's first entry stays.
        var merged = page.items
        var olderKept = false
        if let head = page.items.first?.id, let i = current.firstIndex(where: { $0.id == head }) {
            merged = Array(current[..<i]) + page.items
            olderKept = i > 0
        }
        let lastOld = current.last?.id
        var newAtEnd = 0
        if let lastOld, let j = merged.lastIndex(where: { $0.id == lastOld }) {
            newAtEnd = merged.count - j - 1
        }
        // "Thinking" goes by the file's own entries, never a mod's bubble placed among them.
        let lastReal = merged.last
        merged = Self.marking(merged, marks: modMarks, session: modSession, since: modSessionSince)
        fileQueued = page.queued
        if !page.codeFiles.isEmpty { codeFiles.merge(page.codeFiles) { _, new in new } }
        if !page.mentions.isEmpty { mentions.merge(page.mentions) { _, new in new } }
        sent = Self.unseen(sent, items: merged, fileQueued: page.queued)
        let waiting = Self.queued(file: page.queued, sent: sent)
        let (left, takenBy) = Self.stillFresh(fresh, items: merged, before: Set(current.map(\.id)), fileQueued: page.queued)
        let changed = merged != items || page.now != now || waiting != queued || left != fresh
        guard changed || first else { return }
        // From the start task the column fades to the file's entries; its own copy of the task swaps in place.
        withAnimation(first && startTask == nil ? nil : Motion.standard) {
            if startTask != nil {
                startTaskTakenBy = startTakenBy
                startTask = nil
            }
            items = merged
            freshTakenBy.formUnion(takenBy)
            fresh = left
            hasOlder = olderKept ? hasOlder : page.hasOlder
            now = page.now
            queued = waiting
            state = .loaded
            if !first { appended += newAtEnd }
            if newAtEnd > 0, let last = lastReal, last.entry.kind != .prompt { awaiting = false }
        }
        if first { drawNewest() }
        change = first ? .reset : .updated
        revision += 1
    }

    /// The id of the page's prompt that is the start task's own copy: the conversation's first prompt, same text.
    nonisolated static func takesStart(_ start: ChatItem, page: ReadResult.Page) -> String? {
        guard !page.hasOlder, let prompt = page.items.first(where: { $0.entry.kind == .prompt }),
              normalized(prompt.entry.text) == normalized(start.entry.text) else { return nil }
        return prompt.id
    }

    // MARK: A mod's messages (I3.3)

    /// What mods sent into this tab, oldest first (the window's `AgentSendQueue`), and the agent session its file is
    /// now: each shows as Coral's bubble, at once and then on the file's own copy of it. Another session (`/clear`, a
    /// resume) starts over: no prompt in a new conversation is ever marked.
    func setModMarks(_ marks: [ModSendMark], session: String?) {
        guard marks != modMarks || session != modSession else { return }
        if session != modSession { modSessionSince = Date() }
        modMarks = marks
        modSession = session
        let marked = Self.marking(Self.unmarked(items), marks: marks, session: session, since: modSessionSince)
        guard marked != items else { return }
        // The strip leaves as the bubble comes in (0.3 s).
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            items = marked
            if state != .loaded, !marked.isEmpty { state = .loaded }
        }
        change = .updated
        revision += 1
    }

    /// `items` as the file has them: no mark's bubble waiting, every prompt plain.
    nonisolated static func unmarked(_ items: [ChatItem]) -> [ChatItem] {
        items.compactMap { item in
            if item.isPendingMod { return nil }
            return item.fromMod != nil || item.unverifiedMod ? ChatItem(item.entry) : item
        }
    }

    /// Each mark on the file's prompt that is its send: the frame's nonce (unique to that send) and the same text,
    /// the earliest such prompt written at or after it went in, in the session it went to when both are known. Any
    /// other prompt framed like Coral's (another nonce, another text, a second copy) is an unverified mod message:
    /// never drawn as the person's own words. A mark the file doesn't have yet shows as its own bubble where its time
    /// puts it, for `ModSendMark.matchWindow`, and only in the conversation it went to: its session, or with none
    /// known, one that was this tab's already (`since`).
    nonisolated static func marking(_ items: [ChatItem], marks: [ModSendMark], session: String?, since: Date? = nil,
                                    now: Date = Date()) -> [ChatItem] {
        var out = items
        // The prompts framed like a send, by index: their nonce (nil for one that only looks framed), and their text
        // as it is compared.
        var framed: [Int: (nonce: String?, text: String)] = [:]
        for (i, item) in out.enumerated()
        where item.fromMod == nil && item.entry.kind == .prompt && AgentSendText.looksFramed(item.entry.text) {
            framed[i] = (AgentSendText.frameNonce(item.entry.text), normalized(item.entry.text) ?? "")
        }
        var pending: [ChatItem] = []
        for mark in marks {
            if let a = mark.sessionID, let b = session, a != b { continue }
            let text = normalized(mark.text) ?? ""
            let candidates = framed.filter { i, prompt in
                guard prompt.nonce == mark.nonce, prompt.text == text, let at = out[i].entry.at else { return false }
                return at >= mark.at - 1
            }
            if let i = candidates.keys.min(by: { (out[$0].entry.at ?? .distantFuture) < (out[$1].entry.at ?? .distantFuture) }) {
                out[i] = ChatItem(mark: mark, entry: out[i].entry)
                framed[i] = nil
            } else if now.timeIntervalSince(mark.at) < ModSendMark.matchWindow,
                      mark.sessionID != nil ? mark.sessionID == session : mark.at >= (since ?? .distantPast) {
                pending.append(ChatItem(mark: mark))
            }
        }
        for i in framed.keys { out[i] = ChatItem(unverified: out[i].entry) }
        // Each waiting bubble where its time puts it, among the file's entries.
        for item in pending {
            let at = item.entry.at ?? now
            let i = out.firstIndex { ($0.entry.at ?? .distantPast) > at } ?? out.endIndex
            out.insert(item, at: i)
        }
        return out
    }
}

/// A window's chat sessions, one per agent tab, and which file each reads. The sample tabs read made-up
/// conversations (`SampleChats`), or with `realSessions` the user's newest Claude Code and Codex sessions
/// (`SessionFiles`); the Sample menu can point a tab elsewhere. A live tab (T5.1, a
/// started Claude Code or Codex tab) reads only its own session, by the id its agent reported or the one it was
/// started with, and never a sample file.
@MainActor
@Observable
final class ChatStore {
    @ObservationIgnored private var sessions: [String: ChatSession] = [:]
    /// Files picked with "Open session file…", in memory only.
    @ObservationIgnored private var overrides: [String: URL] = [:]
    @ObservationIgnored private var assigned: [String: URL] = [:]
    @ObservationIgnored private var newest: (claude: [URL], codex: [URL])?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var tabs: [(id: String, kind: AgentKind)] = []
    /// Drafts in the message box, per tab. Kept while the window is open.
    @ObservationIgnored var drafts: [String: String] = [:]
    /// A tab's conversation was read and its messages carry these images (T5.7). The window points it at what
    /// marks the tab's own images sent.
    @ObservationIgnored var imagesInMessages: @MainActor (_ tab: String, _ found: [ConversationImage]) -> Void = { _, _ in }
    /// The images waiting in each tab's message box (T5.7), kept the same way.
    @ObservationIgnored let draftImages = DraftImages()
    /// The files waiting there with them, kept the same way.
    @ObservationIgnored let draftFiles = DraftFiles()
    /// Which stored picture each image of a conversation turned out to be (T5.7), for the thumbnails under a prompt.
    @ObservationIgnored let transcriptImages = TranscriptImages()
    /// A live tab's agent, the session id it was started with (Claude Code's `--session-id`; Codex has none until
    /// its first hook), the folder it runs in, and its launch key (a start again makes a new one). nil for any other
    /// tab. The window points it at its launches.
    @ObservationIgnored var liveTab: @MainActor (String) -> LiveTab? = { _ in nil }
    /// A live tab's agent finished (true) or started (false) a turn, by its own file (`ChatSession.onTurn`).
    @ObservationIgnored var turnChanged: @MainActor (_ tab: String, _ ended: Bool) -> Void = { _, _ in }
    typealias LiveTab = (kind: AgentKind, sessionID: String?, folder: String?, key: String?)
    /// The session id each live tab's agent last reported (`setAgentSession`), with the launch key it came under.
    @ObservationIgnored private(set) var reported: [String: Report] = [:]
    /// The launch key each live tab's session last followed, so a start again points it anew.
    @ObservationIgnored private var followed: [String: String?] = [:]
    /// A live tab's start task (T5.16); nil or blank for none. The window points it at its launches.
    @ObservationIgnored var startTask: @MainActor (String) -> String? = { _ in nil }
    /// Whether a live tab's agent has drawn its screen (T5.16). The window reads the tab's screen and hooks.
    @ObservationIgnored var agentShowing: @MainActor (String) -> Bool = { _ in true }
    /// Whether a live tab's start still runs: Chat shows already, its agent doesn't yet.
    @ObservationIgnored var launching: @MainActor (String) -> Bool = { _ in false }
    /// When each live tab's launch (by its key) was first seen started (`launchChanged`).
    @ObservationIgnored private var startedAt: [String: (key: String, at: Date)] = [:]
    /// A launch older than this shows no start task: its file says what it was asked.
    nonisolated static let startTaskWindow: TimeInterval = 120

    struct Report: Equatable {
        var id: String
        var key: String?
    }

    let files: SessionFiles
    /// Sample tabs read the user's newest sessions instead of `SampleChats` (Debug, `-SampleRealSessions 1`).
    let realSessions: Bool
    /// What mods hold for and sent into this window's agents (`agents.send`, I3): the strip over a tab's message box
    /// and the marks on its messages. The window gives it its seams.
    let sends = AgentSendQueue()
    /// What the person sent while the agent worked, held until it stops (docs/42 item 3).
    let prompts = PromptQueue()
    /// The agents mentioned in this window's messages, and what each mention allows (T5.24).
    let mentions = MentionGrants()

    init(files: SessionFiles = SessionFiles(), realSessions: Bool = SampleChats.realSessions) {
        self.files = files
        self.realSessions = realSessions
        sends.onDelivered = { [weak self] tab, _ in self?.showModMarks(tab) }
    }

    /// The tab's session, made on first use. `tabs`: every tab in the window, in order, for the sample mapping.
    /// Called while a view draws, so the session starts reading on the next turn of the main loop.
    func session(for tab: TabItem, in tabs: [TabItem]) -> ChatSession {
        if let session = sessions[tab.id] { return session }
        let session = ChatSession(tabID: tab.id, starting: launching(tab.id))
        sessions[tab.id] = session
        session.onImages = { [weak self] found in self?.imagesInMessages(tab.id, found) }
        self.tabs = tabs.filter { liveTab($0.id) == nil }.map { ($0.id, $0.kind) }
        let working = tab.status == .working
        let kind = tab.kind
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            session.setWorking(working)
            self.showModMarks(tab.id)
            if let url = self.overrides[tab.id] {
                session.setFile(url)
            } else if self.liveTab(tab.id) != nil {
                self.follow(tab.id, session)
            } else if kind != .claudeCode && kind != .codex {
                session.setFile(nil)
            } else if !self.realSessions {
                session.setFile(SampleImages.chatFile(for: tab.id))
            } else if self.newest != nil {
                session.setFile(self.file(for: tab.id))
            } else {
                self.scan()
            }
        }
        return session
    }

    /// The chat the tab's edited drafts belong to (`DraftEdits`): its session file, once it has one. The
    /// whole path: every Antigravity and Copilot session file has the same name.
    func draftsKey(for tabID: String) -> String? { sessions[tabID]?.file?.path }

    /// "Open session file…": the tab reads this file instead (until the window closes).
    func open(_ url: URL, for tab: TabItem) {
        overrides[tab.id] = url
        sessions[tab.id]?.setFile(url, working: tab.status == .working)
    }

    /// The agent in a live tab reported its session id (T5.1). A new one (`/clear` in Claude Code starts one) points
    /// the tab's Chat at that conversation. Ids that couldn't name a file are ignored.
    func setAgentSession(_ id: String, for tabID: String) {
        guard AgentSessionEvent.isValidID(id), let live = liveTab(tabID) else { return }
        let report = Report(id: id, key: live.key)
        guard reported[tabID] != report else { return }
        reported[tabID] = report
        guard overrides[tabID] == nil, let session = sessions[tabID] else { return }
        follow(tabID, session)
    }

    /// The tab's launch changed: started again (Try again), its session follows the new launch's own id.
    func launchChanged(_ tabID: String, now: Date = Date()) {
        if launching(tabID) {
            startedAt[tabID] = nil
        } else if let key = liveTab(tabID)?.key, startedAt[tabID]?.key != key {
            startedAt[tabID] = (key, now)
            // Chat followed this launch while it was starting.
            if followed[tabID] == .some(key) { sessions[tabID]?.launched(at: now) }
        }
        guard overrides[tabID] == nil, let session = sessions[tabID], let live = liveTab(tabID),
              followed[tabID] != .some(live.key) else { return }
        follow(tabID, session)
    }

    /// A link to the agents came or went, so a tab may be live now that wasn't when its session was made (something
    /// read the session while its agent's link was still coming up, behind a folder-trust ask for one): those follow
    /// their agent from now on, instead of staying on "No session yet".
    func linksChanged() {
        for (tabID, session) in sessions where overrides[tabID] == nil {
            guard let live = liveTab(tabID), followed[tabID] != .some(live.key) else { continue }
            follow(tabID, session)
        }
    }

    /// The tab closed: its session and what its agent reported go.
    func forget(_ tabID: String) {
        sessions[tabID] = nil
        reported[tabID] = nil
        followed[tabID] = nil
        startedAt[tabID] = nil
        modelWatches[tabID] = nil
        modelHolds[tabID] = nil
    }

    /// The id a live tab follows: the one its agent reported under the same launch, else the one it started with.
    /// A report from an earlier launch is dropped.
    // MARK: Turns from the file (T0.14)

    /// A started agent's file, watched for its turns while no hook reaches its host (`checkTurn`).
    private final class TurnWatch {
        let lookup: LiveLookup
        var file: URL?
        var modified: Date?
        var last: Bool?
        var checking = false

        init(lookup: LiveLookup) { self.lookup = lookup }
    }

    @ObservationIgnored private var turnWatches: [String: TurnWatch] = [:]

    /// Checks the file of a started agent no hook reached, whether or not Chat follows it (a Terminal-only tab too), and
    /// reports a turn that ended or started (`turnChanged`). Reads only when the file changed. `sessionID`: the id the
    /// agent was started with, or reported; without one (a Codex tab before its first hook) there is nothing to find.
    func checkTurn(_ tabID: String, kind: AgentKind, sessionID: String?, folder: String?) {
        guard let id = reported[tabID]?.id ?? sessionID else { return }
        var watch = turnWatches[tabID]
        if watch?.lookup.id != id || watch?.lookup.kind != kind {
            watch = TurnWatch(lookup: LiveLookup(files: files, kind: kind, id: id, folder: folder))
            turnWatches[tabID] = watch
        }
        guard let watch, !watch.checking else { return }
        watch.checking = true
        let known = watch.file
        let seen = watch.modified
        let lookup = watch.lookup
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) { () -> (URL?, Date?, Bool?) in
                guard let file = known ?? lookup.find() else { return (nil, nil, nil) }
                let modified = ChatSession.modificationDate(file.path)
                guard modified != seen else { return (file, modified, nil) }
                let lines = Transcript.tail(file.path, minBytes: 64 << 10, maxBytes: 256 << 10) {
                    ChatSession.turnEnded($0) != nil
                }
                return (file, modified, lines.flatMap(ChatSession.turnEnded))
            }.value
            watch.checking = false
            watch.file = read.0
            watch.modified = read.1
            guard let ended = read.2, ended != watch.last, let self, self.turnWatches[tabID] === watch else { return }
            watch.last = ended
            self.turnChanged(tabID, ended)
        }
    }

    /// The tab's hooks reach its host now, or it closed: its file isn't watched any more.
    func stopTurnWatch(_ tabID: String) {
        turnWatches[tabID] = nil
    }

    // MARK: The model from the file

    /// A live tab's file, read for the model it runs on (`checkModel`).
    private final class ModelWatch {
        let lookup: LiveLookup
        var file: URL?
        var modified: Date?
        var last: SessionModel?
        var checking = false

        init(lookup: LiveLookup) { self.lookup = lookup }
    }

    @ObservationIgnored private var modelWatches: [String: ModelWatch] = [:]
    /// A live tab's own file names the model it runs on, whoever picked it. Told on every check: the tab may have lost
    /// it since (another agent typed in it).
    @ObservationIgnored var modelRead: @MainActor (_ tab: String, _ model: SessionModel) -> Void = { _, _ in }

    /// Reads which model a live tab's agent runs on, whether or not Chat shows. Reads only when its file changed.
    func checkModel(_ tabID: String) {
        guard let live = liveTab(tabID), let id = sessionID(for: tabID, live) else { return }
        var watch = modelWatches[tabID]
        if watch?.lookup.id != id || watch?.lookup.kind != live.kind {
            watch = ModelWatch(lookup: LiveLookup(files: files, kind: live.kind, id: id, folder: live.folder,
                                                       allKinds: true))
            modelWatches[tabID] = watch
        }
        guard let watch, !watch.checking else { return }
        watch.checking = true
        let (known, seen, lookup) = (watch.file, watch.modified, watch.lookup)
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) { () -> (URL?, Date?, SessionModel?) in
                guard let file = known ?? lookup.find() else { return (nil, nil, nil) }
                let modified = ChatSession.modificationDate(file.path)
                guard modified != seen else { return (file, modified, nil) }
                return (file, modified, SessionModel.read(transcriptAt: file.path))
            }.value
            watch.checking = false
            watch.file = read.0
            watch.modified = read.1
            if var found = read.2 {
                // pi names its level only when it changes, maybe far back.
                if found.effort == nil, live.kind == .pi, let last = watch.last { found.effort = last.effort }
                watch.last = found
            }
            guard let model = watch.last, let self, self.modelWatches[tabID] === watch else { return }
            // The file is behind a change just made until the agent writes its next line (Codex: its next turn).
            if let held = self.modelHolds[tabID] {
                if held.id == id, model.at.map({ $0 <= held.at }) ?? true { return }
                self.modelHolds[tabID] = nil
            }
            self.modelRead(tabID, model)
        }
    }

    @ObservationIgnored private var modelHolds: [String: (id: String?, at: Date)] = [:]

    /// What the agent just confirmed it runs on (`ModelSwitch`): it stands until its file says something newer.
    func holdModel(_ model: SessionModel, tab: String, at: Date = Date()) {
        modelHolds[tab] = (liveTab(tab).flatMap { sessionID(for: tab, $0) }, at)
        modelRead(tab, model)
    }

    func sessionID(for tabID: String, _ live: LiveTab) -> String? {
        if let report = reported[tabID] {
            if report.key == live.key { return report.id }
            reported[tabID] = nil
        }
        return live.sessionID
    }

    /// The person pressed send in the tab's message box (`ChatSession.sending`).
    func sending(_ tabID: String, text: String) -> UUID? { sessions[tabID]?.sending(text) }

    func sendArrived(_ tabID: String, _ id: UUID?) { sessions[tabID]?.sendArrived(id) }

    func sendFailed(_ tabID: String, _ id: UUID?, behind: Bool) { sessions[tabID]?.sendFailed(id, behind: behind) }

    /// The reader's message went into the tab's agent (T5.1): its Chat face scrolls to the end.
    func showEnd(_ tabID: String, sent text: String? = nil) {
        sessions[tabID]?.showEnd(sent: text)
    }

    func showCard(_ tabID: String) { sessions[tabID]?.showCard() }

    /// Reads the tab's file again now, instead of on the next 2 s check (the agent just changed state, a message
    /// just went in).
    func poke(_ tabID: String) {
        Task { await sessions[tabID]?.refreshIfChanged() }
    }

    /// The tab's Chat marks what mods sent into it, in the session it follows now (I3.3).
    func showModMarks(_ tabID: String) {
        guard let session = sessions[tabID] else { return }
        let current = liveTab(tabID).flatMap { sessionID(for: tabID, $0) }
        session.setModMarks(sends.delivered[tabID] ?? [], session: current)
    }

    /// Points a live tab's session at its own file, by the id its agent reported or the one it started with.
    private func follow(_ tabID: String, _ session: ChatSession) {
        guard let live = liveTab(tabID) else { return }
        // Every way a live tab comes to follow its agent reports its turns (the session may exist before the launch).
        session.onTurn = { [weak self] ended in self?.turnChanged(tabID, ended) }
        // A new launch: its task shows at once and Chat says it's starting until the agent draws (T5.16).
        if followed[tabID] != .some(live.key) {
            let started = launching(tabID) ? Date() : startedAt[tabID].flatMap { $0.key == live.key ? $0.at : nil }
            let fresh = started.map { Date().timeIntervalSince($0) < Self.startTaskWindow } == true
            session.setStart(task: fresh ? startTask(tabID) : nil, startedAt: started,
                             launching: { [weak self] in self?.launching(tabID) ?? false },
                             showing: { [weak self] in self?.agentShowing(tabID) ?? true })
        }
        followed[tabID] = .some(live.key)
        session.folder = live.folder
        let files = files
        let locate: (@Sendable () -> URL?)? = sessionID(for: tabID, live).map { id in
            let lookup = LiveLookup(files: files, kind: live.kind, id: id, folder: live.folder)
            return { lookup.find() }
        }
        session.follow(locate)
        // Another conversation: the marks start over in it.
        showModMarks(tabID)
    }

    /// Drops a file picked with "Open session file…" (or the Hebrew sample): the tab reads its own file again.
    func closeOverride(for tabID: String) {
        guard overrides.removeValue(forKey: tabID) != nil, let session = sessions[tabID] else { return }
        if liveTab(tabID) != nil {
            follow(tabID, session)
            return
        }
        guard realSessions else {
            session.setFile(SampleImages.chatFile(for: tabID))
            return
        }
        session.setFile(file(for: tabID))
        // Never scanned (the tab read the override from the start): find its own file now.
        if newest == nil { scan() }
    }

    private func file(for tab: String) -> URL? {
        if let url = overrides[tab] { return url }
        if assigned[tab] == nil, let newest {
            // New tabs since the last mapping: map again, keeping what earlier tabs already show.
            assigned.merge(SessionFiles.assign(tabs, claude: newest.claude, codex: newest.codex)) { old, _ in old }
        }
        return assigned[tab]
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        let files = files
        let count = max(12, tabs.count)
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                (files.newestClaude(count), files.newestCodex(count))
            }.value
            guard let self else { return }
            self.scanning = false
            self.newest = (found.0, found.1)
            for (id, session) in self.sessions
            where session.file == nil && (session.state == .loading || session.state == .empty)
                && self.liveTab(id) == nil && self.overrides[id] == nil {
                let kind = self.tabs.first { $0.id == id }?.kind
                guard kind == .claudeCode || kind == .codex else { continue }
                session.setFile(self.file(for: id))
            }
        }
    }
}
