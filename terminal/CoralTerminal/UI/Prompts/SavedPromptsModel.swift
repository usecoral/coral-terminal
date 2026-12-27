import AppKit
import Foundation
import Observation

/// The user's saved prompts (T5.12), read from and written to the terminal's database. One per app; the Chat
/// face's `/` menu and Settings › Saved prompts both read it, so an edit in one shows in the other at once.
@MainActor
@Observable
final class SavedPromptsModel {
    static let shared = SavedPromptsModel(database: TerminalSettings.shared.database)

    /// The setting that shows the agent's own `/` commands under the saved prompts.
    nonisolated static let showCommandsKey = "prompts.showAgentCommands"

    private(set) var prompts: [SavedPromptRecord] = []
    /// Settings › Saved prompts › "Show the agent's own / commands too".
    var showAgentCommands = true {
        didSet {
            guard showAgentCommands != oldValue else { return }
            try? database?.setSetting(showAgentCommands, for: Self.showCommandsKey)
        }
    }
    /// Why the last change didn't stick, in plain words; nil once one does.
    private(set) var lastError: String?
    /// A sent message's bookmark was clicked: the open tab's message box shows the save sheet for it.
    var saveRequest: SaveRequest?

    struct SaveRequest: Equatable {
        let id = UUID()
        let text: String
    }

    /// The bookmark on a sent message (SP3).
    func requestSave(_ text: String) {
        saveRequest = SaveRequest(text: text)
    }

    @ObservationIgnored let database: TerminalDatabase?

    init(database: TerminalDatabase?) {
        self.database = database
        reload()
        if let stored = (try? database?.setting(Self.showCommandsKey, as: Bool.self)) ?? nil {
            showAgentCommands = stored
        }
    }

    func reload() {
        prompts = (try? database?.savedPrompts()) ?? []
    }

    /// The prompts for a tab in `project` (its key, `PromptContext.projectKey`): every-project ones and its own.
    func prompts(for project: String?) -> [SavedPromptRecord] {
        prompts.filter { $0.project == nil || $0.project == project }
    }

    /// Another prompt (not `except`) that answers to `/word` where this one would.
    func taken(word: String, project: String?, except id: String?) -> SavedPromptRecord? {
        prompts.first { other in
            other.id != id && other.word == word
                && (other.project == nil || project == nil || other.project == project)
        }
    }

    /// Saves it. False, with `lastError` set, when the store refused it (a key in the text, an empty field).
    @discardableResult
    func save(_ prompt: SavedPromptRecord) -> Bool {
        guard let database else {
            lastError = "Couldn't open Coral Terminal's data, so the prompt wasn't saved."
            return false
        }
        do {
            try database.save(prompt)
            lastError = nil
            reload()
            return true
        } catch SavedPromptError.looksLikeAKey(let kind) {
            lastError = "This looks like a \(kind), so it wasn't saved."
        } catch {
            lastError = "Couldn't save the prompt."
        }
        return false
    }

    func delete(_ id: String) {
        do {
            try database?.deleteSavedPrompt(id: id)
            lastError = nil
        } catch {
            lastError = "Couldn't delete the prompt."
        }
        reload()
    }

    /// Counts a use: the prompt went into a box or was sent.
    func recordUse(_ id: String) {
        try? database?.recordUse(ofPrompt: id, at: Date())
        reload()
    }
}

/// What the save sheet starts from: a message's text (or a prompt to edit) and the tab's project.
struct SavePromptDraft: Identifiable {
    let id = UUID()
    var text: String
    var projectKey: String?
    var projectName: String?
    /// Editing this prompt (Settings › Edit); nil for a new one.
    var existing: SavedPromptRecord?
}

/// What the message box knows about its tab, for the `/` menu, blanks and the save sheet.
struct PromptContext {
    let agent: AgentKind
    let agentName: String
    /// The project's folder, or its id when it has none: what "this project only" keys on.
    let projectKey: String?
    let projectName: String?
    /// Where the agent works: its commands and the picks (branches) are read from here.
    let folder: String?
    let branch: String
    /// The last message the user sent in this tab, or nil.
    let lastMessage: @MainActor () -> String?
    /// Files the agent changed in this session, full paths.
    let changedFiles: @MainActor () -> [String]
}

/// SP2 picks: values Coral already knows for a blank, by its name. Branches for "branch", tags for "tag" or
/// "version", the session's changed files for "file" or "path", test files for "test". Other names get none.
enum PromptPicks {
    static let limit = 6
    static let timeout: Duration = .seconds(3)

    enum Kind: Equatable { case branch, tag, file, test }

    static func kind(of blank: String) -> Kind? {
        let name = blank.lowercased()
        if name.contains("branch") { return .branch }
        if name.contains("test") || name.contains("spec") { return .test }
        if name.contains("tag") || name.contains("version") || name.contains("release") { return .tag }
        if name.contains("file") || name.contains("path") { return .file }
        return nil
    }

    static func isTestFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.contains("test") || name.contains("spec")
    }

    /// Up to `limit` picks for `blank`. Git runs as /usr/bin/git, never through a shell, with
    /// `GitChanges.safeOptions` so its config can't run anything.
    static func picks(for blank: String, folder: String?, branch: String, changed: [String]) async -> [String] {
        guard let kind = kind(of: blank) else { return [] }
        let relative = changed.map { relativePath($0, in: folder) }
        switch kind {
        case .file:
            return Array(unique(relative).prefix(limit))
        case .test:
            var out = relative.filter(isTestFile)
            if out.count < limit, let folder,
               let run = await git(folder, ["ls-files", "--", "*test*", "*Test*", "*spec*"]) {
                out += run.split(separator: "\n").map(String.init)
            }
            return Array(unique(out).prefix(limit))
        case .branch:
            guard let folder, let run = await git(folder, ["for-each-ref", "--sort=-committerdate",
                                                           "--format=%(refname:short)", "refs/heads"]) else {
                return branch.isEmpty ? [] : [branch]
            }
            let all = run.split(separator: "\n").map(String.init)
            return Array(unique((branch.isEmpty ? [] : [branch]) + all).prefix(limit))
        case .tag:
            guard let folder, let run = await git(folder, ["tag", "--sort=-creatordate"]) else { return [] }
            return Array(unique(run.split(separator: "\n").map(String.init)).prefix(limit))
        }
    }

    private static func git(_ folder: String, _ arguments: [String]) async -> String? {
        guard let run = await ConnectionsReader.runCLI(Worktrees.git, GitChanges.safeOptions + ["-C", folder] + arguments, timeout,
                                                       environment: GitChanges.safeEnvironment, cap: ConnectionsReader.outputCap),
              run.status == 0 else { return nil }
        return run.out
    }

    static func relativePath(_ path: String, in folder: String?) -> String {
        guard let folder, path.hasPrefix(folder + "/") else { return path }
        return String(path.dropFirst(folder.count + 1))
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.count <= 200, seen.insert(clean).inserted else { return nil }
            return clean
        }
    }
}
