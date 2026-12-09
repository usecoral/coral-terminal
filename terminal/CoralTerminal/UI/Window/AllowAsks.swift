import Foundation
import Observation

/// The settings file Coral adds a tab's allowed rules to (Figma AL1 to AL5), and how it says where they apply.
struct AllowTarget: Equatable, Sendable {
    /// Absolute: "/Users/me/ops/.claude/settings.json".
    let path: String
    /// Where the rules apply: the project's folder name, or "all projects" for the home folder's file.
    let scope: String
    /// As the card shows it: ".claude/settings.json", "~/.claude/settings.json".
    let shown: String

    /// The file the reply named when it is one Claude Code reads for this tab: the project folder's
    /// `.claude/settings.json` or `.claude/settings.local.json`, or the home folder's `.claude/settings.json`. Any
    /// other name (or none) gives the project's `.claude/settings.local.json`, the file Claude Code's own "always
    /// allow" writes, so nothing outside those three is ever touched.
    nonisolated static func resolve(named: String?, folder: String, home: String) -> AllowTarget {
        let folder = (folder as NSString).standardizingPath
        let home = (home as NSString).standardizingPath
        let fallback = AllowTarget(path: folder + "/.claude/settings.local.json", scope: name(of: folder),
                                   shown: ".claude/settings.local.json")
        guard var named, !named.isEmpty else { return fallback }
        if named.hasPrefix("~/") { named = home + named.dropFirst(1) }
        let path = ((named.hasPrefix("/") ? named : folder + "/" + named) as NSString).standardizingPath
        for file in ["settings.json", "settings.local.json"] where path.hasSuffix("/.claude/" + file) {
            let owner = String(path.dropLast(("/.claude/" + file).count))
            if owner == folder {
                return AllowTarget(path: path, scope: name(of: folder), shown: ".claude/" + file)
            }
            if owner == home, file == "settings.json" {
                return AllowTarget(path: path, scope: "all projects", shown: "~/.claude/settings.json")
            }
        }
        return fallback
    }

    private nonisolated static func name(of folder: String) -> String {
        let last = (folder as NSString).lastPathComponent
        return last.isEmpty ? folder : last
    }
}

/// Reading and writing a settings file for an allow, off the main thread. Never through a link, never a file over
/// 1 MB, never one that isn't JSON Coral can read (`AllowRules.adding` checks what it writes reads back right).
enum AllowFile {
    enum Problem: Error, Equatable {
        /// The file or its `.claude` folder is a link: where it points is not for Coral to change.
        case link
        /// Not JSON Coral can read, too big, or `permissions` isn't what Claude Code reads.
        case unreadable
        /// Couldn't write (no permission, disk full).
        case unwritable
    }

    static let maxBytes = 1 << 20

    /// Adds the rules; returns the ones that weren't there before (what Undo takes out).
    nonisolated static func add(_ rules: [AllowRule], to path: String) throws(Problem) -> [AllowRule] {
        let data = try read(path, creating: true)
        let before: [String]
        let after: Data
        do {
            before = try AllowRules.allowed(in: data)
            after = try AllowRules.adding(rules, to: data)
        } catch {
            throw .unreadable
        }
        let added = rules.filter { !before.contains($0.text) }
        guard after != data else { return added }
        try write(after, to: path)
        return added
    }

    /// Takes the rules out again (Undo).
    nonisolated static func remove(_ rules: [AllowRule], from path: String) throws(Problem) {
        let data = try read(path, creating: false)
        let after: Data
        do {
            after = try AllowRules.removing(rules, from: data)
        } catch {
            throw .unreadable
        }
        guard after != data else { return }
        try write(after, to: path)
    }

    /// The file's bytes, empty when it isn't there yet. `creating`: its `.claude` folder is made when missing (in a
    /// folder that exists).
    private nonisolated static func read(_ path: String, creating: Bool) throws(Problem) -> Data {
        let fm = FileManager.default
        let folder = (path as NSString).deletingLastPathComponent
        if let type = try? fm.attributesOfItem(atPath: folder)[.type] as? FileAttributeType {
            guard type == .typeDirectory else { throw .link }
        } else {
            guard creating else { throw .unreadable }
            do {
                try fm.createDirectory(atPath: folder, withIntermediateDirectories: false)
            } catch {
                throw .unwritable
            }
        }
        guard let attributes = try? fm.attributesOfItem(atPath: path) else { return Data() }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw .link }
        guard (attributes[.size] as? Int ?? 0) <= maxBytes,
              let data = fm.contents(atPath: path) else { throw .unreadable }
        return data
    }

    /// Whole or not at all (a new file moved into place), keeping the old file's permissions.
    private nonisolated static func write(_ data: Data, to path: String) throws(Problem) {
        let fm = FileManager.default
        let permissions = (try? fm.attributesOfItem(atPath: path))?[.posixPermissions]
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }
        } catch {
            throw .unwritable
        }
    }

    nonisolated static func words(_ problem: Problem, file: String) -> String {
        switch problem {
        case .link: "\(file) is a link. Open it to add them by hand."
        case .unreadable: "Coral can't read \(file). Open it to add them by hand."
        case .unwritable: "Couldn't save \(file)."
        }
    }
}

/// The rules each tab's agent asked to allow, and what the person did with them (Figma AL1 to AL5). One per window;
/// the Terminal face's pill and underlines and the Chat face's card read the same state, so allowing in one shows in
/// the other.
@MainActor
@Observable
final class AllowAsks {
    /// A reply that asks for rules.
    struct Ask: Equatable, Identifiable {
        /// The reply's id.
        let id: String
        let tab: String
        let rules: [AllowRule]
        let target: AllowTarget
    }

    enum State: Equatable {
        case open
        /// Writing the file.
        case saving
        /// Added: the rules that weren't there before (Undo takes these out).
        case allowed([AllowRule])
        /// "Not now".
        case dismissed
        /// The file couldn't be written; what to tell the person.
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    /// Rules the person allowed in this window, by settings file and text: their lines say "✓ allowed".
    private(set) var allowedRules: Set<String> = []

    private static func key(_ rule: AllowRule, _ target: AllowTarget) -> String { target.path + "\u{0}" + rule.text }

    /// The rule is in the ask's settings file because the person allowed it here.
    func isAllowed(_ rule: AllowRule, in ask: Ask) -> Bool { allowedRules.contains(Self.key(rule, ask.target)) }

    @ObservationIgnored weak var window: WorkspaceWindowController?
    /// Each reply's rules and named file, by its id and length: a reply is read once, not on every look.
    @ObservationIgnored private var parsed: [String: (length: Int, rules: [AllowRule], named: String?)] = [:]

    func state(_ ask: Ask) -> State { states[ask.id] ?? .open }

    // MARK: Lines to add to a file (FE1)

    @ObservationIgnored private var parsedAdds: [String: (length: Int, adds: [FileAdd])] = [:]

    /// What one reply asks to add to files.
    func adds(in item: ChatItem) -> [FileAdd] {
        guard item.entry.kind == .reply else { return [] }
        let length = item.entry.text.utf8.count
        if let cached = parsedAdds[item.entry.id], cached.length == length { return cached.adds }
        let adds = FileAdds.adds(inReply: item.entry.text)
        parsedAdds[item.entry.id] = (length, adds)
        return adds
    }

    /// Every add in the tab's recent replies, oldest first: what its screen's rows are matched against.
    func adds(in tab: String) -> [FileAdd] {
        guard let window else { return [] }
        return window.agentReplies(in: tab).flatMap { adds(in: $0) }
    }

    // MARK: SQL (SQ1)

    @ObservationIgnored private var parsedSQL: [String: (length: Int, blocks: [String])] = [:]

    /// The sql blocks of one reply.
    func sql(in item: ChatItem) -> [String] {
        guard item.entry.kind == .reply else { return [] }
        let length = item.entry.text.utf8.count
        if let cached = parsedSQL[item.entry.id], cached.length == length { return cached.blocks }
        let blocks = SQLScan.blocks(inReply: item.entry.text)
        parsedSQL[item.entry.id] = (length, blocks)
        return blocks
    }

    /// Every sql block in the tab's recent replies, oldest first.
    func sql(in tab: String) -> [String] {
        guard let window else { return [] }
        return window.agentReplies(in: tab).flatMap { sql(in: $0) }
    }

    func add(_ add: FileAdd, tab: String) { window?.addToFile(add, tab: tab) }

    func open(_ add: FileAdd, tab: String) { window?.openAddFile(add, tab: tab) }

    /// The ask in one reply, or nil when it asks for none. Only Claude Code's rules are known.
    func ask(in item: ChatItem, tab: String) -> Ask? {
        // Claude Code's rules only: another agent's reply never writes Claude's settings.
        guard item.entry.kind == .reply, let window, window.agentKind(of: tab) == .claudeCode,
              let folder = window.allowFolder(of: tab) else { return nil }
        let text = item.entry.text
        let length = text.utf8.count
        let found: (rules: [AllowRule], named: String?)
        if let cached = parsed[item.entry.id], cached.length == length {
            found = (cached.rules, cached.named)
        } else {
            found = (AllowRules.rules(inReply: text), AllowRules.namedFile(inReply: text))
            parsed[item.entry.id] = (length, found.rules, found.named)
        }
        guard !found.rules.isEmpty else { return nil }
        let target = AllowTarget.resolve(named: found.named, folder: folder, home: NSHomeDirectory())
        return Ask(id: item.entry.id, tab: tab, rules: found.rules, target: target)
    }

    /// Every ask in the tab's recent replies, oldest first: what the rule lines on its screen are matched against.
    func asks(in tab: String) -> [Ask] {
        guard let window else { return [] }
        return window.agentReplies(in: tab).compactMap { ask(in: $0, tab: tab) }
    }

    /// The ask the tab's pill is about: rules in the newest reply, with nothing the person sent after it, not
    /// dismissed. Once allowed it stays (with Undo and Tell) until the person sends something.
    func current(in tab: String) -> Ask? {
        guard let window, window.agentKind(of: tab) == .claudeCode else { return nil }
        let items = window.allowItems(in: tab)
        guard let reply = items.last(where: { $0.entry.kind == .reply }),
              let replyIndex = items.lastIndex(where: { $0.entry.id == reply.entry.id }),
              !items[(replyIndex + 1)...].contains(where: { $0.entry.kind == .prompt }),
              let ask = ask(in: reply, tab: tab), state(ask) != .dismissed else { return nil }
        return ask
    }

    func dismiss(_ ask: Ask) { states[ask.id] = .dismissed }

    func reopen(_ ask: Ask) { states[ask.id] = .open }

    /// Writes the rules into the ask's file, on the person's click. Broad rules (AL4) never go in this way.
    func allow(_ ask: Ask, rules: [AllowRule]) {
        let rules = rules.filter { $0.reach != .broad && ask.rules.contains($0) }
        guard !rules.isEmpty, state(ask) != .saving else { return }
        states[ask.id] = .saving
        let target = ask.target
        Task { [weak self] in
            let result = await Task.detached { () -> Result<[AllowRule], AllowFile.Problem> in
                do throws(AllowFile.Problem) {
                    return .success(try AllowFile.add(rules, to: target.path))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch result {
            case .success(let added):
                self.states[ask.id] = .allowed(added)
                self.allowedRules.formUnion(rules.map { Self.key($0, target) })
            case .failure(let problem):
                self.states[ask.id] = .failed(AllowFile.words(problem, file: target.shown))
            }
        }
    }

    /// Undo: the rules this allow added come out of the file again.
    func undo(_ ask: Ask) {
        guard case .allowed(let added) = state(ask) else { return }
        states[ask.id] = .saving
        let target = ask.target
        Task { [weak self] in
            let problem = await Task.detached { () -> AllowFile.Problem? in
                do throws(AllowFile.Problem) {
                    try AllowFile.remove(added, from: target.path)
                    return nil
                } catch {
                    return error
                }
            }.value
            guard let self else { return }
            if let problem {
                // Still allowed: the file wasn't changed, so Undo stays there to try again.
                self.states[ask.id] = .allowed(added)
                self.window?.ui.showToast(Toast(text: AllowFile.words(problem, file: target.shown)))
            } else {
                self.states[ask.id] = .open
                // Only what this allow added: rules that were in the file before stay in force and stay marked.
                self.allowedRules.subtract(added.map { Self.key($0, target) })
            }
        }
    }

    /// "Tell Claude 1 to go on" (AL3): one line typed into the agent with a Return.
    func tellGoOn(_ ask: Ask) {
        send("Allowed. Go on.", ask: ask)
    }

    /// AL4: the rule is too broad; the agent is asked for narrower ones.
    func askNarrower(_ ask: Ask) {
        send("Those rules are too broad to allow in one click. Suggest narrower rules instead, one for each command you need.",
             ask: ask)
    }

    func openFile(_ ask: Ask) {
        window?.showAllowFile(ask.target.path, tab: ask.tab)
    }

    private func send(_ line: String, ask: Ask) {
        guard let window else { return }
        Task {
            if let problem = await window.sendAgentLine(line, tab: ask.tab) {
                window.ui.showToast(Toast(text: problem))
            }
        }
    }
}
