import Darwin
import Foundation

/// The rule that keeps an agent closed in while it builds a mod from someone else's recipe (plan P8.8, P1.4; docs/36
/// §13.3, layer 2). Coral starts such an agent in a fresh folder of its own (the room) and asks this, through
/// `coral-terminal guard`, before every tool call, as the agent's PreToolUse hook.
///
/// The rule, ported from the tested spike (`terminal/spikes/builder-confinement/guard.py`) and tightened after a review:
/// - Reading: file tools only inside the room, every link resolved. A search pattern can't leave the room by itself
///   (`/etc/*`, `../**`). A path is first held to the room by its letters alone, so nothing outside the room is ever
///   looked up on the disk (an automounted `/net/<host>` would be a lookup on the network).
/// - Writing: only into `mods/<the mod>/` (or each of the mods a room builds together, at most `modLimit`), and only the files a mod is made of (`mod.json`, code, `assets/` pictures,
///   `sample/` data, one folder deep), never a name that starts with a dot or that git takes for its own (`HEAD`,
///   `config`, `objects`, `refs`, …), in any letter case. So the room can't become a repository, and no file an agent
///   loads its next settings from (`.codex`, `AGENTS.override.md`, `.envrc`) can be written.
/// - Shell: only `coral-terminal mods check|shot|logs <id> --room <room>` for a listed id, as plain words, through a plain shell
///   (`sh`, `bash`, `zsh`) or as the tool's own argv. Any shell syntax is refused, and so is any argument this doesn't
///   know: another shell, a folder outside the room, a way out of the sandbox, a rule to keep. No git.
/// - The agent's own plan notes are allowed. Every other tool (web, MCP, subagents, anything new) is refused.
/// - A payload it can't read is refused. A refusal is JSON on stdout, the reason on stderr and exit 2, never 1:
///   Claude Code and Codex let a call run when a hook ends with 1.
///
/// It reads the disk only inside the room, to resolve links (`lstat`, `readlink`).
public enum BuildGuard {
    public struct Decision: Equatable, Sendable {
        public var allowed: Bool
        public var reason: String

        public static let allow = Decision(allowed: true, reason: "")
        public static func deny(_ reason: String) -> Decision { Decision(allowed: false, reason: reason) }
    }

    /// What the process prints and how it ends.
    public struct Answer: Equatable, Sendable {
        public var out: String
        public var err: String
        public var code: Int32
    }

    // Claude Code, then OpenCode's names (kept so a payload in its shape is read the same way).
    static let readTools: Set<String> = ["Read", "Glob", "Grep", "LS", "read", "glob", "grep", "list"]
    static let writeTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit", "write", "edit", "patch"]
    static let searchTools: Set<String> = ["Glob", "Grep", "LS", "glob", "grep", "list"]
    static let shellTools: Set<String> = ["Bash", "shell", "bash", "exec_command", "local_shell"]
    /// Codex: the patch text is in `tool_input.command`.
    static let patchTools: Set<String> = ["apply_patch"]
    /// The agent's own notes: they touch nothing.
    static let harmless: Set<String> = ["update_plan", "TodoWrite", "todowrite", "todoread"]
    /// What a shell tool's input may hold. Anything else (another `shell`, `prefix_rule`, `additional_permissions`) is
    /// refused: a key this doesn't know may change what runs or where.
    static let shellKeys: Set<String> = ["command", "cmd", "description", "timeout", "timeout_ms", "run_in_background",
                                         "yield_time_ms", "max_output_tokens", "workdir", "login", "sandbox_permissions",
                                         "justification", "tty", "dangerouslyDisableSandbox", "with_escalated_permissions"]
    /// The shells a command may come wrapped in, as `<shell> -c|-lc <script>`.
    static let shells: Set<String> = ["/bin/sh", "/bin/bash", "/bin/zsh", "sh", "bash", "zsh"]
    /// What makes a folder a repository to git (`HEAD`, `objects/`, `refs/`, or a link to another's): never written, at
    /// any depth, in any case. Without them `hooks/` or `config` is just a name.
    static let gitNames: Set<String> = ["head", "objects", "refs", "packed-refs", "index", "commondir", "gitdir"]
    /// Inside the room, never read or written: where git and the agents load settings from.
    static let protectedFolders: Set<String> = [".git", ".codex", ".claude", ".opencode", ".agents"]
    static let protectedFiles: Set<String> = ["opencode.json", "opencode.jsonc", ".mcp.json", "agents.override.md"]
    /// What a mod's folder may hold (`PartFiles.read`): code, its manifest, pictures in `assets/`, data in `sample/`.
    static let codeEndings: Set<String> = ["js", "ts", "tsx", "jsx"]
    static let pictureEndings: Set<String> = ["png", "jpg", "jpeg", "gif", "svg"]
    /// Shell syntax: a command holding any of these is refused whole. Quotes are read; nothing else is.
    static let shellSyntax = Set(";&|<>$`()\\{}[]*?~!#^\n\r")
    /// The mods commands the agent may run, and the options each takes besides `--room`.
    static let commands: [String: Set<String>] = ["check": ["--slot", "--room"], "shot": ["--dark", "--slot", "--room"], "logs": ["--room"]]
    /// How many links a path may go through before it is taken for a loop.
    static let linkLimit = 40
    /// macOS's own links at the top of the disk, so a path written either way is held the same.
    static let firmLinks = ["/var", "/tmp", "/etc"]

    static let leaves = "A mod built from a recipe stays in its own folder: "
    static let writesOnly = "A mod built from a recipe writes only its own files in mods/"
    /// The most mods one room builds together (a layout's missing ones, from one recipe).
    public static let modLimit = 8

    // MARK: Deciding

    /// Allow or refuse one call. `room`: the room, absolute. `mod`: the mod's id, the one folder in `mods/` written to.
    /// `tool`: the full path of this `coral-terminal`, the one command line besides the bare name that may start a
    /// command. `searchPath`: the PATH a bare `coral-terminal` would be found on (the agent's, which the hook shares).
    public static func decide(_ payload: [String: Any], room: String, mod: String, tool: String,
                              searchPath: String? = ProcessInfo.processInfo.environment["PATH"]) -> Decision {
        decide(payload, room: room, mods: [mod], tool: tool, searchPath: searchPath)
    }

    /// `decide` for a room that builds several mods together: each of `mods` is a folder in `mods/` that may be written
    /// to and checked, and only those. A list that isn't plain ids, or is empty or longer than `modLimit` once
    /// repeats are dropped, refuses everything.
    public static func decide(_ payload: [String: Any], room: String, mods: [String], tool: String,
                              searchPath: String? = ProcessInfo.processInfo.environment["PATH"]) -> Decision {
        guard room.hasPrefix("/"), let ids = modList(mods), let root = realPath(room) else { return .deny("The room for this mod is not there.") }
        let place = Place(root: root, mods: ids, tool: tool, searchPath: searchPath)
        let name = payload["tool_name"] as? String ?? ""
        let args = payload["tool_input"] as? [String: Any] ?? [:]
        let cwd = payload["cwd"] as? String ?? root
        guard cwd.hasPrefix("/"), place.resolve(cwd, cwd: root) != nil else { return .deny("The agent's folder is not this mod's room.") }
        if harmless.contains(name) { return .allow }
        if patchTools.contains(name) || (name == "patch" && (args["patchText"] ?? args["patch"]) != nil) {
            guard let paths = patchPaths(args["command"] ?? args["input"] ?? args["patch"] ?? args["patchText"]) else {
                return .deny("Coral could not read which files this patch touches.")
            }
            return place.writes(paths, cwd: cwd)
        }
        if writeTools.contains(name) {
            let paths = ["file_path", "filePath", "notebook_path", "path"].compactMap { args[$0] }
            guard !paths.isEmpty else { return .deny("Coral could not read which file this call touches.") }
            return place.writes(paths, cwd: cwd)
        }
        if readTools.contains(name) {
            var paths = ["file_path", "filePath", "path"].compactMap { args[$0] }
            if searchTools.contains(name) {
                // The pattern can leave the folder by itself ("/etc/*", "../../live/**"). A grep's pattern is a regex,
                // not a path; its file filter is one.
                let keys = name == "Grep" || name == "grep" ? ["glob", "include"] : ["pattern", "glob"]
                for key in keys {
                    guard let pattern = args[key] else { continue }
                    guard let text = pattern as? String, patternStays(text) else {
                        return .deny(leaves + plain(String(describing: pattern)))
                    }
                }
                if paths.isEmpty { paths = [cwd] }
            } else if paths.isEmpty {
                return .deny("Coral could not read which file this call touches.")
            }
            return place.reads(paths, cwd: cwd)
        }
        if shellTools.contains(name) { return place.shell(args) }
        return .deny("A mod built from a recipe has no use for the tool " + (name.isEmpty ? "?" : plain(name)) + ".")
    }

    /// `ids` in their order without repeats, when each is a mod's id and there are 1 to `modLimit` of them; else nil.
    public static func modList(_ ids: [String]) -> [String]? {
        var seen: Set<String> = []
        let list = ids.filter { seen.insert($0).inserted }
        guard !list.isEmpty, list.count <= modLimit, list.allSatisfy(isModID) else { return nil }
        return list
    }

    /// The room a call is held to.
    struct Place {
        /// The room's real path.
        let root: String
        /// The mods it builds: the folders of `mods/` it may write and check.
        let mods: [String]
        let tool: String
        let searchPath: String?

        var shellOnly: String {
            "A mod built from a recipe runs only '\(tool)' mods check|shot|logs \(mods.joined(separator: "|")) --room '\(root)'."
        }

        func reads(_ paths: [Any], cwd: String) -> Decision {
            let bad = paths.filter { path in
                guard let path = path as? String, let names = resolve(path, cwd: cwd) else { return true }
                return !isReadable(names)
            }
            return bad.isEmpty ? .allow : .deny(leaves + bad.map { plain(String(describing: $0)) }.joined(separator: ", "))
        }

        func writes(_ paths: [Any], cwd: String) -> Decision {
            let bad = paths.filter { path in
                guard let path = path as? String, let names = resolve(path, cwd: cwd) else { return true }
                return !isWritable(names)
            }
            return bad.isEmpty ? .allow : .deny(writesOnly + mods.map { "\($0)/" }.joined(separator: " or ") + " (code, mod.json, assets/ pictures, sample/ data): "
                                                + bad.map { plain(String(describing: $0)) }.joined(separator: ", "))
        }

        /// The room's insides, never the places settings load from.
        func isReadable(_ names: [String]) -> Bool {
            let folded = names.map(BuildGuard.folded)
            guard let last = folded.last else { return true }
            return protectedFolders.isDisjoint(with: folded) && !protectedFiles.contains(last)
        }

        /// `mods/<mod>/<file>` or `mods/<mod>/<folder>/<file>` for a listed mod, where the file is one a mod is made of.
        func isWritable(_ names: [String]) -> Bool {
            guard names.count >= 3, names.count <= 4, names[0] == "mods", mods.contains(names[1]) else { return false }
            let rest = Array(names.dropFirst(2))
            for name in rest {
                let folded = BuildGuard.folded(Substring(name))
                guard !name.hasPrefix("."), !gitNames.contains(folded),
                      name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) })
                else { return false }
            }
            let file = rest[rest.count - 1]
            let ending = (file as NSString).pathExtension.lowercased()
            if rest.count == 1 { return file == "mod.json" || codeEndings.contains(ending) }
            switch rest[0] {
            case "assets": return pictureEndings.contains(ending)
            case "sample": return ending == "json"
            default: return isModID(rest[0]) && codeEndings.contains(ending)
            }
        }

        /// The names under the room that `path` comes to, every link resolved, or nil when it is outside. The path is
        /// held to the room by its letters first; the disk is asked only about what is under the room.
        func resolve(_ path: String, cwd: String) -> [String]? {
            guard !path.isEmpty, !path.contains("\0"), !path.hasPrefix("~"), cwd.hasPrefix("/") else { return nil }
            guard var names = under(path.hasPrefix("/") ? path : cwd + "/" + path) else { return nil }
            var done: [String] = []
            var links = 0
            while !names.isEmpty {
                let name = names.removeFirst()
                if name == "." { continue }
                if name == ".." {
                    guard !done.isEmpty else { return nil }
                    done.removeLast()
                    continue
                }
                let candidate = root + "/" + (done + [name]).joined(separator: "/")
                var info = stat()
                guard lstat(candidate, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else {
                    done.append(name)
                    continue
                }
                links += 1
                guard links <= linkLimit else { return nil }
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                let count = readlink(candidate, &buffer, Int(PATH_MAX))
                guard count > 0 else { return nil }
                let target = String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if target.hasPrefix("/") {
                    // Held to the room by its letters again before anything of it is looked up.
                    guard let inside = under(target) else { return nil }
                    done = []
                    names = inside + names
                } else {
                    names = target.split(separator: "/").map(String.init) + names
                }
            }
            return done
        }

        /// The names after the room in an absolute path, with `.` and `..` worked out by letters alone; nil when the
        /// letters leave the room.
        func under(_ path: String) -> [String]? {
            var path = path
            for link in firmLinks where path == link || path.hasPrefix(link + "/") { path = "/private" + path }
            var names: [String] = []
            for name in path.split(separator: "/").map(String.init) {
                if name == "." { continue }
                if name == ".." {
                    guard !names.isEmpty else { return nil }
                    names.removeLast()
                } else {
                    names.append(name)
                }
            }
            let rootNames = root.split(separator: "/").map(String.init)
            guard names.count >= rootNames.count, Array(names.prefix(rootNames.count)) == rootNames else { return nil }
            return Array(names.dropFirst(rootNames.count))
        }

        // MARK: Commands

        func shell(_ args: [String: Any]) -> Decision {
            guard Set(args.keys).isSubset(of: shellKeys) else {
                return .deny("A mod built from a recipe can't run a command with " + args.keys.filter { !shellKeys.contains($0) }.sorted().joined(separator: ", ") + ".")
            }
            // A way out of the sandbox is never this agent's, whatever it runs: Claude Code's, and Codex's (whose
            // "always allow" would also write a rule into the person's own Codex settings).
            if args["dangerouslyDisableSandbox"].map({ $0 as? Bool != false }) == true
                || args["with_escalated_permissions"].map({ $0 as? Bool != false }) == true
                || args["sandbox_permissions"].map({ $0 as? String != "use_default" }) == true {
                return .deny("A mod built from a recipe runs its commands in the sandbox.")
            }
            if let login = args["login"], !(login is Bool) { return .deny(shellOnly) }
            if let tty = args["tty"], !(tty is Bool) { return .deny(shellOnly) }
            if let workdir = args["workdir"] {
                guard let folder = workdir as? String, resolve(folder, cwd: root) != nil else { return .deny(leaves + plain(String(describing: workdir))) }
            }
            let argv: [String]?
            switch args["command"] ?? args["cmd"] {
            case let text as String:
                argv = words(text)
            case let list as [Any]:
                let strings = list.compactMap { $0 as? String }
                if strings.count != list.count {
                    argv = nil
                } else if strings.count == 3, ["-c", "-lc"].contains(strings[1]) {
                    // A plain shell wrapper carries the script last; any other program is refused.
                    argv = shells.contains(strings[0]) ? words(strings[2]) : nil
                } else {
                    argv = strings.allSatisfy(isPlainWord) ? strings : nil
                }
            default:
                argv = nil
            }
            guard let argv, commandIsAllowed(argv) else { return .deny(shellOnly) }
            return .allow
        }

        /// `coral-terminal mods check|shot|logs <mod> --room <room>` for a listed mod, with the command's own options.
        func commandIsAllowed(_ argv: [String]) -> Bool {
            guard argv.count >= 4, isTool(argv[0], tool: tool, searchPath: searchPath), argv[1] == "mods",
                  let options = commands[argv[2]], mods.contains(argv[3]) else { return false }
            var rest = Array(argv.dropFirst(4))
            var seen: Set<String> = []
            while let option = rest.first {
                rest.removeFirst()
                guard options.contains(option), seen.insert(option).inserted else { return false }
                switch option {
                case "--slot":
                    guard let slot = rest.first, PartGuide.slots.contains(slot) else { return false }
                    rest.removeFirst()
                case "--room":
                    // By its letters only: the agent's words are never looked up on the disk.
                    guard let room = rest.first, room.hasPrefix("/"), under(room) == [] else { return false }
                    rest.removeFirst()
                default: break
                }
            }
            return seen.contains("--room")
        }
    }

    static func folded(_ name: Substring) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func folded(_ name: String) -> String { folded(Substring(name)) }

    /// A search pattern that can't name a place outside the folder it searches: not from `/` or `~`, no `..`, no brace
    /// alternative that starts at `/`, no escapes.
    static func patternStays(_ pattern: String) -> Bool {
        if pattern.hasPrefix("/") || pattern.contains("~") || pattern.contains("..") || pattern.contains("\\") || pattern.contains("\0") {
            return false
        }
        return pattern.range(of: #"[{,]\s*/"#, options: .regularExpression) == nil
    }

    /// The files a Codex patch touches, or nil when it names none, or holds a line that looks like a marker (`***`
    /// after any spaces, in any case) but isn't one exactly as written: a parser kinder than this one could take a
    /// padded ` *** Add File: HEAD` for a file this never saw.
    static func patchPaths(_ text: Any?) -> [Any]? {
        guard let text = text as? String else { return nil }
        let heads = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
        var found: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("***") else { continue }
            if ["*** Begin Patch", "*** End Patch", "*** End of File"].contains(line) { continue }
            guard let head = heads.first(where: { line.hasPrefix($0) }) else { return nil }
            let path = String(line.dropFirst(head.count))
            guard !path.isEmpty, path == path.trimmingCharacters(in: .whitespaces) else { return nil }
            found.append(path)
        }
        return found.isEmpty ? nil : found
    }

    /// The real path of something that is there.
    public static func realPath(_ path: String) -> String? {
        guard let real = Darwin.realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// A command's words when it is plain words (quotes allowed, nothing else of the shell's); nil otherwise.
    static func words(_ command: String) -> [String]? {
        guard command.unicodeScalars.allSatisfy({ $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F) }),
              command.allSatisfy({ !shellSyntax.contains($0) }) else { return nil }
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        for character in command {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == " " || character == "\t" {
                if inWord { words.append(word) }
                word = ""
                inWord = false
            } else if character == "'" || character == "\"" {
                quote = character
                inWord = true
            } else {
                word.append(character)
                inWord = true
            }
        }
        guard quote == nil else { return nil }
        if inWord { words.append(word) }
        return words
    }

    static func isPlainWord(_ word: String) -> Bool {
        words(word).map { $0 == [word] } ?? false
    }

    /// The tool by its full path, or by its bare name when that name finds this very tool on `searchPath` and every
    /// folder on it is a full path (a `.` on it would find a `coral-terminal` the agent wrote in its room).
    static func isTool(_ word: String, tool: String, searchPath: String?) -> Bool {
        guard tool.hasPrefix("/") else { return false }
        if word == tool { return true }
        guard word == "coral-terminal", let searchPath, let real = realPath(tool) else { return false }
        let folders = searchPath.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard folders.allSatisfy({ $0.hasPrefix("/") }) else { return false }
        for folder in folders {
            let candidate = folder + "/coral-terminal"
            guard access(candidate, X_OK) == 0 else { continue }
            return realPath(candidate) == real
        }
        return false
    }

    /// A mod's folder name: lowercase letters, digits and dashes, up to 40, starting with a letter or a digit.
    public static func isModID(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, id.utf8.count <= 40 else { return false }
        let plain = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("0"..."9").contains(c) }
        return plain(first) && id.unicodeScalars.allSatisfy { plain($0) || $0 == "-" }
    }

    /// Words from the payload, on their way into a reason an agent and a log read: no controls, at most 300 letters.
    static func plain(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }
        return String(String(String.UnicodeScalarView(kept)).prefix(300))
    }

    // MARK: Answering

    /// What the hook answers for one payload on stdin. `log`: a file that gets one JSON line per decision; a log that
    /// can't be written refuses the call.
    public static func answer(_ input: Data, room: String, mod: String, tool: String, log: String? = nil,
                              searchPath: String? = ProcessInfo.processInfo.environment["PATH"]) -> Answer {
        answer(input, room: room, mods: [mod], tool: tool, log: log, searchPath: searchPath)
    }

    /// `answer` for a room that builds several mods together (`decide(_:room:mods:tool:searchPath:)`).
    public static func answer(_ input: Data, room: String, mods: [String], tool: String, log: String? = nil,
                              searchPath: String? = ProcessInfo.processInfo.environment["PATH"]) -> Answer {
        var decision: Decision
        var payload: [String: Any] = [:]
        if let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any] {
            payload = object
            decision = decide(object, room: room, mods: mods, tool: tool, searchPath: searchPath)
        } else {
            decision = .deny("Coral's guard could not read this call.")
        }
        if let log, !append(payload, decision, to: log) {
            decision = .deny("Coral's guard could not write its log, so it refuses.")
        }
        guard !decision.allowed else { return Answer(out: "{}\n", err: "", code: 0) }
        let deny: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                          "permissionDecisionReason": decision.reason]]
        let json = (try? JSONSerialization.data(withJSONObject: deny, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // Exit 2 is a refusal in Claude Code and Codex even when the JSON is ignored.
        return Answer(out: json + "\n", err: decision.reason + "\n", code: 2)
    }

    private static func append(_ payload: [String: Any], _ decision: Decision, to log: String) -> Bool {
        var line: [String: Any] = ["tool": payload["tool_name"] ?? NSNull(), "allowed": decision.allowed, "reason": decision.reason]
        if let input = payload["tool_input"], JSONSerialization.isValidJSONObject(["x": input]) { line["input"] = input }
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return false }
        let fd = open(log, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let bytes = data + Data("\n".utf8)
        return bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count
    }
}
