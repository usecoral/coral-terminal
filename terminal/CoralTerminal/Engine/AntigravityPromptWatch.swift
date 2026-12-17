import CoralKit
import Foundation
import TerminalKit

/// Antigravity CLI shows its own permission prompt with no hook, and Esc ends a turn with none either; both are written
/// to agy's log (`AntigravityLog`, one file per agy process). This follows those logs while a tab runs agy and tells the
/// window holding that tab, so the tab needs you while agy's prompt waits (answered in the tab itself, where agy draws
/// it). Each window registers its agy tabs by conversation id (the host's `agentSession`); one agy process runs in one
/// tab, so any registered conversation a log file names is that file's tab (a subagent's conversation never is one).
/// See terminal/docs/antigravity.md.
@MainActor
final class AntigravityPromptWatch {
    enum Change: Equatable {
        /// agy's prompt is up: the tab needs you.
        case asking
        /// Answered (in the tab): the turn goes on.
        case answered
        /// Esc ended the turn.
        case cancelled
    }

    static let shared = AntigravityPromptWatch()

    /// Conversation id -> who to tell, with the tab and working folder.
    private var listeners: [String: (tab: String, folder: String?, tell: (String, Change) -> Void)] = [:]
    private let tail: AntigravityLog.Tail
    private var task: Task<Void, Never>?
    /// Conversation -> the step whose prompt is up.
    private(set) var asking: [String: Int] = [:]

    init(logs: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity-cli/log", directoryHint: .isDirectory)) {
        tail = AntigravityLog.Tail(folder: logs)
    }

    /// `tab` runs agy's conversation `id`; `tell` gets its changes. Starts following the logs.
    func register(conversation id: String, tab: String, folder: String? = nil, tell: @escaping (String, Change) -> Void) {
        guard AgentSessionEvent.isValidID(id) else { return }
        listeners = listeners.filter { $0.value.tab != tab }
        listeners[id] = (tab, folder, tell)
        start()
    }

    /// The registered conversation id for `tab`, if any.
    func conversation(forTab tab: String) -> String? {
        listeners.first { $0.value.tab == tab }?.key
    }

    /// Atomically removes and returns the registered `(id, folder)` for `tab`, stopping log polling when none remain.
    func takeSession(forTab tab: String) -> (id: String, folder: String?)? {
        guard let match = listeners.first(where: { $0.value.tab == tab }) else { return nil }
        listeners = listeners.filter { $0.value.tab != tab }
        asking[match.key] = nil
        if listeners.isEmpty { stop() }
        return (match.key, match.value.folder)
    }

    /// The tab closed or runs something else now.
    func forget(tab: String) {
        _ = takeSession(forTab: tab)
    }

    private func start() {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.poll()
            }
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        tail.reset()
        asking = [:]
    }

    /// Reads what agy's logs gained (`AntigravityLog.Tail`).
    func poll() {
        guard !listeners.isEmpty else { return }
        for e in tail.read() { handle(e.event, conversations: e.conversations) }
    }

    /// The one registered conversation among a file's, else nil.
    private func registered(_ conversations: [String]) -> String? {
        let known = Set(conversations.filter { listeners[$0] != nil })
        return known.count == 1 ? known.first : nil
    }

    func handle(_ event: AntigravityLog.LogEvent, conversations: [String]) {
        switch event {
        case .conversation:
            break
        case .surfaced(_, let step):
            guard let id = registered(conversations), let listener = listeners[id] else { return }
            asking[id] = step
            listener.tell(listener.tab, .asking)
        case .resolved(let conversation, let step, _):
            guard let id = registered(conversations + [conversation]), asking[id] == step,
                  let listener = listeners[id] else { return }
            asking[id] = nil
            listener.tell(listener.tab, .answered)
        case .cancelled(let conversation):
            guard let id = registered(conversations + [conversation]), let listener = listeners[id] else { return }
            asking[id] = nil
            listener.tell(listener.tab, .cancelled)
        }
    }
}
