import Foundation

/// One action an MCP server offers. `readOnly` is the server's own hint, nil when it gave none.
struct ToolAction: Hashable, Sendable {
    var name: String
    var readOnly: Bool?
}

/// What one MCP server offers, where Coral learned it and when.
struct ToolList: Equatable, Sendable {
    enum Source: Equatable, Sendable { case claudeSession, copilotCache, claudeRefresh, codexRefresh }
    /// As the config names it.
    var server: String
    /// Sorted by name. Empty when the server needs a login first.
    var actions: [ToolAction]
    var needsLogin: Bool
    var source: Source
    /// The transcript's or cache file's mtime, or the refresh time.
    var date: Date

    /// A server that offers only these is waiting for a login, not offering actions.
    static let loginOnly: Set<String> = ["authenticate", "complete_authentication"]

    /// A list from raw actions: duplicates dropped, sorted, and a login only list turned into `needsLogin`.
    init(server: String, actions: [ToolAction], needsLogin: Bool = false, source: Source, date: Date) {
        var seen = Set<String>()
        let unique = actions.filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
        let onlyLogin = !unique.isEmpty && unique.allSatisfy { Self.loginOnly.contains($0.name) }
        self.server = server
        self.actions = needsLogin || onlyLogin ? [] : unique.sorted { $0.name < $1.name }
        self.needsLogin = needsLogin || onlyLogin
        self.source = source
        self.date = date
    }
}

/// The action lists agents already saved: Claude Code's session transcripts and Copilot's tool cache. Nothing is
/// started. Only server and action names leave a reader; every other part of a transcript or cache is dropped.
struct ToolLists: Sendable {
    let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// The newest saved list per server for this project, nothing started. `servers` holds the config names; a
    /// saved list under a normalized name ("claude_ai_Figma") comes back under its config name ("claude.ai Figma").
    /// An empty `servers` keeps every server, under the name the save used.
    func saved(projectPath: String, servers: Set<String>) -> [String: ToolList] {
        var best: [String: ToolList] = [:]
        for list in claudeSessions(projectPath: projectPath, servers: servers) + copilotCache(servers: servers) {
            if let current = best[list.server], current.date >= list.date { continue }
            best[list.server] = list
        }
        return best
    }

    // MARK: Names

    /// Claude Code's form of a server name in tool names: `GuardNames.normalized`, one "_" per UTF-16 unit
    /// outside `[A-Za-z0-9_-]`.
    static func normalized(_ name: String) -> String { GuardNames.normalized(name) }

    /// Normalized name to config name. A config name that is already normal wins a clash.
    static func configNames(_ servers: Set<String>) -> [String: String] {
        var map: [String: String] = [:]
        for name in servers.sorted() {
            let key = normalized(name)
            if map[key] == nil || name == key { map[key] = name }
        }
        return map
    }

    // MARK: Claude Code transcripts

    /// Only the newest transcripts are read.
    static let transcriptsRead = 5
    /// A transcript line longer than this is skipped unread.
    static let maxLine = 2 * 1024 * 1024
    /// Claude Code shortens folder names past this length and adds a hash.
    static let maxFolderName = 200

    /// Claude Code's folder name for a project path: every UTF-16 unit outside `[A-Za-z0-9]` becomes `-`.
    static func encodedProjectPath(_ path: String) -> String {
        String(path.utf16.map { unit -> Character in
            let isAlnum = (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
            return isAlnum ? Character(UnicodeScalar(UInt8(unit))) : "-"
        })
    }

    /// The project's transcript folders: the exact encoded name, or for a long path, the shortened name plus any
    /// hash (those transcripts are then checked against the path). The path is tried as given and with links resolved.
    func transcriptFolders(projectPath: String) -> [(folder: URL, checkPaths: Set<String>?)] {
        let root = home.appendingPathComponent(".claude/projects")
        let fm = FileManager.default
        var paths: [String] = []
        let trimmed = projectPath.count > 1 && projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
        for path in [trimmed, URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().path] where !paths.contains(path) {
            paths.append(path)
        }
        var folders: [(folder: URL, checkPaths: Set<String>?)] = []
        var names: [String]?
        for path in paths {
            let encoded = Self.encodedProjectPath(path)
            if encoded.count <= Self.maxFolderName {
                let folder = root.appendingPathComponent(encoded)
                if !folders.contains(where: { $0.folder == folder }) { folders.append((folder, nil)) }
            } else {
                if names == nil { names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] }
                let prefix = String(encoded.prefix(Self.maxFolderName)) + "-"
                for name in names ?? [] where name.hasPrefix(prefix) {
                    folders.append((root.appendingPathComponent(name), Set(paths)))
                }
            }
        }
        return folders
    }

    /// One list per server from the newest transcripts: the newest transcript that knew a server wins it.
    func claudeSessions(projectPath: String, servers: Set<String>) -> [ToolList] {
        let fm = FileManager.default
        var files: [(url: URL, date: Date, checkPaths: Set<String>?)] = []
        for (folder, checkPaths) in transcriptFolders(projectPath: projectPath) {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys:
                    [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for url in items where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true, let date = values.contentModificationDate else { continue }
                files.append((url, date, checkPaths))
            }
        }
        files.sort { $0.date > $1.date }

        let names = Self.configNames(servers)
        var found: [String: ToolList] = [:]
        for file in files.prefix(Self.transcriptsRead) {
            let tools = Self.replayDeltas(file.url, knownServers: Set(names.keys), checkPaths: file.checkPaths)
            for (normal, actions) in tools where !actions.isEmpty {
                let name: String
                if servers.isEmpty { name = normal } else if let config = names[normal] { name = config } else { continue }
                if found[name] != nil { continue }
                found[name] = ToolList(server: name, actions: actions.map { ToolAction(name: $0, readOnly: nil) },
                                       source: .claudeSession, date: file.date)
            }
        }
        return Array(found.values)
    }

    /// Normalized server name to its tool names at the end of one transcript, from its `deferred_tools_delta`
    /// records in order. `checkPaths`: when set, records whose `cwd` is another path are skipped.
    static func replayDeltas(_ url: URL, knownServers: Set<String>, checkPaths: Set<String>?) -> [String: Set<String>] {
        var tools: [String: Set<String>] = [:]
        let marker = Data("deferred_tools_delta".utf8)
        forEachLine(url, max: maxLine) { line in
            guard line.range(of: marker) != nil,
                  let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let attachment = object["attachment"] as? [String: Any],
                  attachment["type"] as? String == "deferred_tools_delta"
            else { return }
            if let checkPaths, let cwd = object["cwd"] as? String, !checkPaths.contains(cwd) { return }
            let names = { (key: String) in (attachment[key] as? [Any])?.compactMap { $0 as? String } ?? [] }
            // Removed first, so a tool removed and added back in one record stays.
            for full in names("removedNames") {
                guard let (server, tool) = splitToolName(full, knownServers: knownServers) else { continue }
                tools[server]?.remove(tool)
            }
            for full in names("addedNames") + names("readdedNames") {
                guard let (server, tool) = splitToolName(full, knownServers: knownServers) else { continue }
                tools[server, default: []].insert(tool)
            }
        }
        return tools
    }

    /// `mcp__<server>__<tool>` into its parts. The longest known server that fits wins; with none known, the
    /// server ends at the first `__`.
    static func splitToolName(_ full: String, knownServers: Set<String>) -> (server: String, tool: String)? {
        guard full.hasPrefix("mcp__") else { return nil }
        let rest = full.dropFirst(5)
        if let server = knownServers.filter({ rest.hasPrefix($0 + "__") && rest.count > $0.count + 2 })
            .max(by: { $0.count < $1.count }) {
            return (server, String(rest.dropFirst(server.count + 2)))
        }
        guard knownServers.isEmpty, let cut = rest.range(of: "__"), cut.lowerBound != rest.startIndex,
              cut.upperBound != rest.endIndex else { return nil }
        return (String(rest[..<cut.lowerBound]), String(rest[cut.upperBound...]))
    }

    /// Calls `body` with each line of the file, read in chunks. A line longer than `max` is skipped whole.
    static func forEachLine(_ url: URL, max: Int, _ body: (Data) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let newline = UInt8(ascii: "\n")
        var buffer = Data()
        var skipping = false
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            var start = chunk.startIndex
            while let end = chunk[start...].firstIndex(of: newline) {
                if skipping {
                    skipping = false
                } else if buffer.count + (end - start) <= max {
                    buffer.append(chunk[start..<end])
                    body(buffer)
                }
                buffer.removeAll(keepingCapacity: true)
                start = end + 1
            }
            if !skipping {
                if buffer.count + (chunk.endIndex - start) > max {
                    skipping = true
                    buffer.removeAll()
                } else {
                    buffer.append(chunk[start...])
                }
            }
        }
        if !skipping, !buffer.isEmpty { body(buffer) }
    }

    // MARK: Copilot cache

    /// A cache file bigger than this is skipped.
    static let maxCacheFile = 4 * 1024 * 1024

    /// Copilot's saved tool lists: one JSON file per server config, named by a hash. The newest file per server
    /// wins. Copilot's servers are not per project.
    func copilotCache(servers: Set<String>) -> [ToolList] {
        let folder = home.appendingPathComponent("Library/Caches/copilot/mcp-tools")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [] }
        let names = Self.configNames(servers)
        var found: [String: ToolList] = [:]
        for url in items where url.pathExtension == "json" {
            guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  let data = ConnectionsReader.readFile(url, max: Self.maxCacheFile),
                  var list = Self.copilotList(data, date: date) else { continue }
            if !servers.isEmpty, !servers.contains(list.server) {
                guard let config = names[Self.normalized(list.server)] else { continue }
                list.server = config
            }
            if let current = found[list.server], current.date >= date { continue }
            found[list.server] = list
        }
        return Array(found.values)
    }

    /// One cache file: `serverName` and `tools[].name`, plus `annotations.readOnlyHint` when present. Nothing else
    /// is read.
    static func copilotList(_ data: Data, date: Date) -> ToolList? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let server = root["serverName"] as? String, !server.isEmpty,
              let tools = root["tools"] as? [Any] else { return nil }
        let actions = tools.compactMap { item -> ToolAction? in
            guard let tool = item as? [String: Any], let name = tool["name"] as? String else { return nil }
            return ToolAction(name: name, readOnly: readOnlyHint(tool["annotations"]))
        }
        return ToolList(server: server, actions: actions, source: .copilotCache, date: date)
    }

    /// An MCP tool's `readOnlyHint`, or Claude Code's `readOnly` form of it.
    static func readOnlyHint(_ annotations: Any?) -> Bool? {
        guard let annotations = annotations as? [String: Any] else { return nil }
        return annotations["readOnlyHint"] as? Bool ?? annotations["readOnly"] as? Bool
    }
}
