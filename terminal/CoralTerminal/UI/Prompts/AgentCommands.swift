import Foundation

/// One of the agent's own `/` commands, as the menu lists it (SP1). Read from the agent's files each time the menu
/// opens and kept only in memory: never copied into Coral's store.
struct AgentCommand: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// Ships with the agent.
        case builtIn
        /// The user's own (`~/.claude/commands`, `~/.claude/skills`).
        case user
        /// The project's (`.claude/commands`, `.claude/skills` in the folder).
        case project
        /// From an installed plugin, by the plugin's name.
        case plugin(String)
    }

    /// The word after the slash: "compact", "figma:figma-use".
    let word: String
    /// What it does in plain words: "Compact the chat", or the file's own description.
    let label: String
    let source: Source
    /// The agent draws its own screen for it (a picker): it runs in the Terminal face.
    let opensInTerminal: Bool
    /// Coral draws it itself, in Chat (/mcp): one Enter runs it.
    var opensHere = false

    var id: String { word }

    /// The row's quiet trailing words.
    var trailing: String {
        if opensHere { return "opens here" }
        if opensInTerminal { return "opens in Terminal" }
        switch source {
        case .builtIn: return "built in"
        case .user: return "yours"
        case .project: return "this project"
        case .plugin(let name): return name
        }
    }
}

/// Where each agent keeps its `/` commands (T5.12 research, 2026-10-29, on Claude Code 2.1.312 and Codex 0.137):
/// - Claude Code: built-ins (below, the ones that work from a message box); the user's `~/.claude/commands/**/*.md`
///   and `~/.claude/skills/<name>/SKILL.md`; the project's `.claude/commands` and `.claude/skills`; and the
///   commands and skills of plugins turned on in `~/.claude/settings.json` (`enabledPlugins`), installed per
///   `~/.claude/plugins/installed_plugins.json`, named `plugin:name`. A file in a commands subfolder keeps its
///   own name. A skill with `user-invocable: false` (or "off") has no `/` name.
/// - Codex: built-ins only. This version has no custom prompts folder (its skills are called with `$`, not `/`).
/// - Other agents: nothing, until their sources are known.
enum AgentCommands {
    /// Bounds for reading another program's files: how many files, how deep, how much of each.
    static let maxFiles = 400
    static let maxDepth = 3
    static let maxHeaderBytes = 4096
    static let maxLabel = 120

    /// Claude Code's built-ins that make sense from Chat, in the order the menu shows them.
    static let claudeBuiltIns: [AgentCommand] = [
        .init(word: "compact", label: "Compact the chat", source: .builtIn, opensInTerminal: false),
        .init(word: "clear", label: "Start a new chat", source: .builtIn, opensInTerminal: false),
        .init(word: "security-review", label: "Security review", source: .builtIn, opensInTerminal: false),
        .init(word: "init", label: "Write a CLAUDE.md for this project", source: .builtIn, opensInTerminal: false),
        .init(word: "rename", label: "Rename the chat", source: .builtIn, opensInTerminal: false),
        .init(word: "model", label: "Pick a model", source: .builtIn, opensInTerminal: true),
        .init(word: "effort", label: "Set the effort", source: .builtIn, opensInTerminal: true),
        .init(word: "resume", label: "Open an earlier chat", source: .builtIn, opensInTerminal: true),
        .init(word: "permissions", label: "Allow and deny tools", source: .builtIn, opensInTerminal: true),
        .init(word: "mcp", label: "Manage MCP servers", source: .builtIn, opensInTerminal: false, opensHere: true),
        .init(word: "usage", label: "Show usage and limits", source: .builtIn, opensInTerminal: true),
        .init(word: "config", label: "Open Claude Code's settings", source: .builtIn, opensInTerminal: true),
    ]

    /// Codex's built-ins that make sense from Chat.
    static let codexBuiltIns: [AgentCommand] = [
        .init(word: "compact", label: "Compact the chat", source: .builtIn, opensInTerminal: false),
        .init(word: "new", label: "Start a new chat", source: .builtIn, opensInTerminal: false),
        .init(word: "init", label: "Write an AGENTS.md for this project", source: .builtIn, opensInTerminal: false),
        .init(word: "review", label: "Review my changes", source: .builtIn, opensInTerminal: true),
        .init(word: "model", label: "Pick a model", source: .builtIn, opensInTerminal: true),
        .init(word: "permissions", label: "Choose what Codex may do", source: .builtIn, opensInTerminal: true),
        .init(word: "resume", label: "Open an earlier chat", source: .builtIn, opensInTerminal: true),
        .init(word: "diff", label: "Show the diff", source: .builtIn, opensInTerminal: true),
        .init(word: "status", label: "Show the session's settings", source: .builtIn, opensInTerminal: true),
        .init(word: "mcp", label: "List MCP tools", source: .builtIn, opensInTerminal: true),
    ]

    /// Every command for `kind`: built-ins first, then the project's, the user's and plugins', each by word.
    /// Reads files, so call it off the main thread.
    static func load(kind: AgentKind, folder: String?, home: URL) -> [AgentCommand] {
        switch kind {
        case .claudeCode:
            var seen = Set(claudeBuiltIns.map(\.word))
            var out = claudeBuiltIns
            var budget = maxFiles
            func add(_ list: [AgentCommand]) {
                for command in list.sorted(by: { $0.word < $1.word }) where seen.insert(command.word).inserted {
                    out.append(command)
                }
            }
            if let folder {
                let claude = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".claude")
                add(commands(in: claude.appendingPathComponent("commands"), source: .project, budget: &budget))
                add(skills(in: claude.appendingPathComponent("skills"), source: .project, budget: &budget))
            }
            let user = home.appendingPathComponent(".claude", isDirectory: true)
            add(commands(in: user.appendingPathComponent("commands"), source: .user, budget: &budget))
            add(skills(in: user.appendingPathComponent("skills"), source: .user, budget: &budget))
            add(plugins(home: home, folder: folder, budget: &budget))
            return out
        case .codex:
            return codexBuiltIns
        case .copilot, .openCode, .antigravity, .pi, .shell:
            return []
        }
    }

    /// `*.md` files under `folder` (subfolders too, up to `maxDepth`): each is `/<file name>`.
    static func commands(in folder: URL, source: AgentCommand.Source, prefix: String = "",
                         budget: inout Int) -> [AgentCommand] {
        var out: [AgentCommand] = []
        for file in markdownFiles(in: folder, depth: 0, budget: &budget) {
            let name = file.deletingPathExtension().lastPathComponent
            guard isCommandWord(name) else { continue }
            let header = frontMatter(of: file)
            out.append(AgentCommand(word: prefix + name, label: label(header["description"], fallback: name),
                                    source: source, opensInTerminal: false))
        }
        return out
    }

    /// `<name>/SKILL.md` in each subfolder of `folder`: `/<name from the file, else the folder>`, unless the skill
    /// says it isn't for the user to call.
    static func skills(in folder: URL, source: AgentCommand.Source, prefix: String = "",
                       budget: inout Int) -> [AgentCommand] {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles]) else { return [] }
        var out: [AgentCommand] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard budget > 0 else { break }
            let file = entry.appendingPathComponent("SKILL.md")
            guard isRegularFile(file) else { continue }
            budget -= 1
            let header = frontMatter(of: file)
            let invocable = header["user-invocable"]?.lowercased()
            if invocable == "false" || invocable == "off" { continue }
            let name = header["name"].flatMap { isCommandWord($0) ? $0 : nil } ?? entry.lastPathComponent
            guard isCommandWord(name) else { continue }
            out.append(AgentCommand(word: prefix + name, label: label(header["description"], fallback: name),
                                    source: source, opensInTerminal: false))
        }
        return out
    }

    /// Commands and skills of the plugins turned on in `~/.claude/settings.json`: user-wide installs, and project
    /// installs for this folder.
    static func plugins(home: URL, folder: String?, budget: inout Int) -> [AgentCommand] {
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        guard let settings = json(claude.appendingPathComponent("settings.json")),
              let enabled = settings["enabledPlugins"] as? [String: Any],
              let installed = json(claude.appendingPathComponent("plugins/installed_plugins.json")),
              let plugins = installed["plugins"] as? [String: Any] else { return [] }
        let pluginsRoot = Worktrees.canonical(claude.appendingPathComponent("plugins").path)
        var out: [AgentCommand] = []
        for key in enabled.keys.sorted() where (enabled[key] as? Bool) == true {
            guard let installs = plugins[key] as? [[String: Any]] else { continue }
            let name = String(key.split(separator: "@").first ?? Substring(key))
            guard isCommandWord(name) else { continue }
            let install = installs.first { entry in
                let scope = entry["scope"] as? String
                if scope == "user" { return true }
                guard scope == "project" || scope == "local", let folder,
                      let project = entry["projectPath"] as? String else { return false }
                return Worktrees.canonical(project) == Worktrees.canonical(folder)
            }
            // Only a plugin inside Claude Code's own plugins folder: a path from the file never sends the
            // reader elsewhere on this Mac.
            guard let path = install?["installPath"] as? String else { continue }
            let root = Worktrees.canonical(path)
            guard root.hasPrefix(pluginsRoot + "/") else { continue }
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            out += commands(in: rootURL.appendingPathComponent("commands"), source: .plugin(name),
                            prefix: name + ":", budget: &budget)
            out += skills(in: rootURL.appendingPathComponent("skills"), source: .plugin(name),
                          prefix: name + ":", budget: &budget)
        }
        return out
    }

    // MARK: Reading files

    /// "review-merge", "git_commit", "frontend:component": letters, digits, "-", "_", ":" and ".", 1 to 64.
    static func isCommandWord(_ word: String) -> Bool {
        guard let first = word.first, word.count <= 64, first.isLetter || first.isNumber else { return false }
        return word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_:.".contains($0)) }
    }

    /// The top of a Markdown file's `---` front matter as flat `key: value` pairs (lowercased keys, quotes
    /// dropped). Reads at most `maxHeaderBytes`; anything else is ignored.
    static func frontMatter(of file: URL) -> [String: String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [:] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxHeaderBytes) else { return [:] }
        return frontMatter(String(decoding: data, as: UTF8.self))
    }

    static func frontMatter(_ text: String) -> [String: String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).makeIterator()
        guard lines.next()?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var out: [String: String] = [:]
        while let line = lines.next() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            guard !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty, out[key] == nil { out[key] = value }
        }
        return out
    }

    /// A one-line label: control characters dropped, at most `maxLabel` characters; `fallback` when empty.
    static func label(_ text: String?, fallback: String) -> String {
        let clean = String((text ?? "").unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
            .trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean != ">" , clean != "|" else { return fallback }
        return clean.count > maxLabel ? String(clean.prefix(maxLabel - 1)) + "…" : clean
    }

    private static func markdownFiles(in folder: URL, depth: Int, budget: inout Int) -> [URL] {
        guard depth <= maxDepth, budget > 0 else { return [] }
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard budget > 0 else { break }
            if entry.pathExtension.lowercased() == "md", isRegularFile(entry) {
                budget -= 1
                out.append(entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                out += markdownFiles(in: entry, depth: depth + 1, budget: &budget)
            }
        }
        return out
    }

    /// A regular file (after links), under 1 MB.
    private static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        else { return false }
        return values.isRegularFile == true && (values.fileSize ?? 0) < 1_000_000
    }

    /// A small JSON object file (a regular file under 4 MB), or nil.
    private static func json(_ url: URL) -> [String: Any]? {
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) < 4_000_000,
              let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
