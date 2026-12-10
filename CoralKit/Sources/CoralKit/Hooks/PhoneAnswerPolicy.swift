import Foundation

/// What a paired phone may answer. The Mac (and the server relay, `coral-relay`) decides; the phone only shows it
/// (`QueueItem.policy`).
///
/// - Questions: any answer.
/// - Permissions: allow once or deny, after Face ID (the phone's signing key needs it for every signature).
/// - Destructive commands, anything touching secrets, and edits to files that run code on their own
///   (hooks, shell startup files, agent settings): deny only; allowing needs the Mac.
/// - "Always allow" never: it changes the agent's settings. One exception: a plan's (`PlanApproval`) fast option
///   only switches this session's mode, like the terminal's own option, so it's judged as allow once.
/// - Input longer than `maxPhoneDetail` reaches the phone cut, so it's deny only too: the phone mustn't allow
///   what it can't show.
///
/// The rules err on the side of "needs the Mac": a command whose program can't be read plainly (built
/// from variables, escaped, quoted oddly) or that runs inline code through an interpreter counts as risky.
public enum PhoneAnswerPolicy {
    public static let alwaysNeedsMac = "Always allow needs your Mac."
    public static let destructiveNeedsMac = "This one can delete or expose data. Allow it on your Mac."
    public static let tooLongNeedsMac = "This one is too long to check on your phone. Allow it on your Mac."
    /// Characters of detail the phone gets. Keeps a snapshot with several queued items well under the relay's
    /// message limit.
    public static let maxPhoneDetail = 8_000

    /// What the policy looks at in a held request.
    public struct Request: Equatable, Sendable {
        public enum Content: Equatable, Sendable {
            /// `phoneDetail`: the detail the phone shows before `phoneDetail(_:)` cuts it.
            case permission(phoneDetail: String?)
            case questions
        }

        public var toolName: String
        public var toolInput: JSONValue
        public var agentKind: AgentKind
        public var content: Content

        public init(toolName: String, toolInput: JSONValue, agentKind: AgentKind = .claudeCode, content: Content) {
            self.toolName = toolName
            self.toolInput = toolInput
            self.agentKind = agentKind
            self.content = content
        }
    }

    public static func policy(for request: Request) -> PhonePolicy {
        switch request.content {
        case .questions: .answer
        case .permission(let detail):
            isRisky(tool: request.toolName, input: request.toolInput, kind: request.agentKind)
                || isTooLong(phoneDetail: detail) ? .macOnly : .faceID
        }
    }

    /// The detail reaches the phone cut.
    public static func isTooLong(phoneDetail: String?) -> Bool {
        (phoneDetail?.count ?? 0) > maxPhoneDetail
    }

    /// The detail as the phone gets it: whole, or cut to `maxPhoneDetail` with "…".
    public static func phoneDetail(_ detail: String?) -> String? {
        guard let detail else { return nil }
        return detail.count > maxPhoneDetail ? String(detail.prefix(maxPhoneDetail - 1)) + "…" : detail
    }

    /// Nil when the phone may give this answer; otherwise why not. Assumes `AnswerVerifier` already
    /// checked that the choice fits the item. Denying is always allowed: it can't run anything.
    public static func refusal(_ choice: Answer.Choice, for request: Request) -> AnswerResult.Outcome? {
        switch choice {
        case .deny: return nil
        case .allowAlways where request.toolName != PlanApproval.tool: return .needsMac(reason: alwaysNeedsMac)
        case .allow, .allowAlways, .answers:
            guard policy(for: request) == .macOnly else { return nil }
            if case .permission(let detail) = request.content, isTooLong(phoneDetail: detail),
               !isRisky(tool: request.toolName, input: request.toolInput, kind: request.agentKind) {
                return .needsMac(reason: tooLongNeedsMac)
            }
            return .needsMac(reason: destructiveNeedsMac)
        }
    }

    // MARK: Risk

    /// `kind`: OpenCode's tools (`bash`, `edit`, `write`, `read`, `webfetch`, with `filePath`) are judged as
    /// their Claude Code equivalents. Copilot shares some of those names, so only `.openCode` maps them.
    public static func isRisky(tool: String, input: JSONValue, kind: AgentKind = .claudeCode) -> Bool {
        // Access outside the project opens every later tool call there: the Mac only.
        if kind == .openCode, tool == "external_directory" { return true }
        if kind == .openCode, let claude = openCodeTools[tool] {
            return isRisky(tool: claude, input: claudeShaped(input))
        }
        switch tool {
        case "Bash":
            guard let command = input["command"]?.string else { return true }
            return isRiskyCommand(command)
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            guard let path = input["file_path"]?.string ?? input["notebook_path"]?.string else { return true }
            // Through a symlink (`s -> .ssh`), the file it reaches counts too.
            let resolved = resolvedPath(path)
            return isSecretPath(path) || isControlPath(path)
                || resolved != path && (isSecretPath(resolved) || isControlPath(resolved))
        case "Read":
            guard let path = input["file_path"]?.string else { return true }
            let resolved = resolvedPath(path)
            return isSecretPath(path) || resolved != path && isSecretPath(resolved)
        case "apply_patch":
            // Codex: `command` is the patch text.
            guard let patch = input["command"]?.string ?? input["patch"]?.string ?? input["input"]?.string
            else { return true }
            return isRiskyPatch(patch)
        default:
            // MCP tools and the rest: judged by their name and every string in their input.
            return isRiskyTool(tool, input: input)
        }
    }

    /// OpenCode's tool ids and the Claude Code tools they match.
    private static let openCodeTools = ["bash": "Bash", "edit": "Edit", "write": "Write", "read": "Read",
                                        "webfetch": "WebFetch"]

    /// OpenCode's input with `filePath` renamed `file_path`, as the Claude Code tools name it.
    private static func claudeShaped(_ input: JSONValue) -> JSONValue {
        guard case .object(var fields) = input, let path = fields.removeValue(forKey: "filePath") else { return input }
        if fields["file_path"] == nil { fields["file_path"] = path }
        return .object(fields)
    }

    /// An absolute path standardized, with symlinks resolved on the deepest part that exists and the rest
    /// appended (as `ApprovalRules.resolve`); a relative path as it is.
    public static func resolvedPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var head = NSString(string: path).standardizingPath
        var tail: [String] = []
        // lstat, not stat: a dangling symlink still counts as there.
        while head != "/", head != "", (try? FileManager.default.attributesOfItem(atPath: head)) == nil {
            tail.insert(NSString(string: head).lastPathComponent, at: 0)
            head = NSString(string: head).deletingLastPathComponent
        }
        let base = NSString(string: head).resolvingSymlinksInPath
        return tail.reduce(base) { NSString(string: $0).appendingPathComponent($1) }
    }

    // MARK: Commands

    /// A shell command the phone must not approve. Errs on the side of "needs the Mac".
    /// `strict` (the default): a program that can't be read plainly is risky. Off for free text that isn't
    /// known to be a command (MCP tool input), where Markdown bullets would otherwise count.
    public static func isRiskyCommand(_ command: String, strict: Bool = true) -> Bool {
        if mentionsSecret(command) { return true }
        // `~/.s""sh`, `.z''shrc`, `.g\it`: quotes and escapes split a path the patterns would see.
        let dequoted = command.filter { $0 != "\"" && $0 != "'" && $0 != "\\" }
        if mentionsSecret(dequoted) { return true }
        let lower = command.lowercased()
        // Piping into a shell or a bare interpreter runs code nobody has read.
        if lower.range(of: #"\|\s*(sudo\s+)?(ba|z|da|k|fi)?sh\b"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"\|\s*(sudo\s+)?(python[\d.]*|node|perl|ruby|php)\s*(-\s*)?($|[;&|)])"#,
                       options: .regularExpression) != nil { return true }
        if mentionsDestructiveSQL(lower) { return true }
        // Writing to a device.
        if lower.range(of: #">\s*/dev/(?!null\b|stdout\b|stderr\b)"#, options: .regularExpression) != nil { return true }
        // awk runs commands: `system(…)`, `print | "sh"`, `"cmd" | getline`, `|&`.
        if lower.range(of: #"\b[gmn]?awk\b.*(\bsystem\s*\(|\|\s*"|"\s*\|\s*getline|\|&)"#,
                       options: .regularExpression) != nil { return true }
        let segments = segments(of: command)
        if mentionsControlPath(command) || mentionsControlPath(dequoted), !isReadOnly(command, segments) { return true }
        if downloadsThenRuns(segments) { return true }
        return segments.contains { isRiskySegment($0[...], strict: strict) }
    }

    /// `curl -o x … && chmod +x x && ./x`: a download, then a chmod, a program run by path, or a shell or
    /// interpreter (`sh x`, `python3 x.py`).
    private static func downloadsThenRuns(_ segments: [[String]]) -> Bool {
        let firsts = segments.map(programWord)
        func name(_ raw: String) -> String { NSString(string: clean(raw)).lastPathComponent.lowercased() }
        return firsts.indices.contains { d in
            guard let download = firsts[d], ["curl", "wget"].contains(name(download)) else { return false }
            return firsts.indices.contains { i in
                guard i != d, let raw = firsts[i] else { return false }
                let program = name(raw)
                return program == "chmod" || raw.contains("/") || shells.contains(program)
                    || interpreters.contains(program) || program.hasPrefix("python")
            }
        }
    }

    /// A segment's first word after leading assignments and shell keywords, raw.
    private static func programWord(_ tokens: [String]) -> String? {
        var words = tokens[...]
        while let first = words.first, isAssignment(first) || keywords.contains(first) { words = words.dropFirst() }
        return words.first
    }

    /// The simple commands of a command line: split on `;`, `&`, `|`, newlines, `$(`, backticks and parentheses.
    /// Tokens are raw (quotes kept); `clean` strips them.
    public static func segments(of command: String) -> [[String]] {
        command
            .components(separatedBy: CharacterSet(charactersIn: ";&|\n`()"))
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { !$0.isEmpty }
    }

    /// A token without surrounding quotes or `$`.
    public static func clean(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'$"))
    }

    /// A token without surrounding quotes; `$` stays, so `"$CMD"` is still a variable.
    public static func unquote(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    /// Prefixes that run a later word as the command, possibly after flags and their values.
    public static let wrappers: Set<String> = [
        "env", "nohup", "time", "command", "exec", "nice", "xargs", "builtin", "timeout", "caffeinate", "stdbuf",
        "npx", "bunx", "watch", "parallel", "flock", "unbuffer", "ionice", "chronic",
    ]
    /// Shell words that come before the real command (`then rm -rf x`, `{ rm -rf x`).
    private static let keywords: Set<String> = ["if", "then", "else", "elif", "fi", "do", "done", "while", "until",
                                                "!", "{", "}"]
    private static let alwaysRisky: Set<String> = [
        "sudo", "doas", "su", "dd", "mkfs", "shred", "srm", "diskutil", "fdisk", "launchctl", "csrutil", "eval",
        "osascript", "function", "alias", "rimraf", "dropdb", "crontab", "nvram", "spctl", "tccutil", "systemsetup",
    ]
    public static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    /// Interpreters that can run code given inline (`-c`, `-e`) or on stdin (`-`, a heredoc).
    public static let interpreters: Set<String> = ["node", "nodejs", "deno", "bun", "ruby", "perl", "php", "lua",
                                                    "rscript", "pwsh", "powershell", "swift"]
    private static let inlineFlags: Set<String> = ["-c", "-e", "-E", "-r", "-p", "--eval", "--print", "eval", "-",
                                                   "-command", "-Command"]
    /// CLIs that manage remote or local infrastructure; a delete-like verb anywhere means Mac only.
    private static let infra: Set<String> = [
        "aws", "gcloud", "gsutil", "az", "kubectl", "helm", "terraform", "tofu", "pulumi", "docker", "podman", "gh",
        "heroku", "vercel", "netlify", "fly", "flyctl", "supabase", "firebase", "doctl", "redis-cli", "wrangler",
        "railway",
    ]

    /// `strict`: the first word is the real program, so one that can't be read plainly is risky. Off when
    /// guessing which word after a wrapper is the program (`xargs -I {} cp {} x`).
    public static func isRiskySegment(_ tokens: [String]) -> Bool {
        isRiskySegment(tokens[...], strict: true)
    }

    private static func isRiskySegment(_ tokens: ArraySlice<String>, strict: Bool) -> Bool {
        var words = tokens
        while let first = words.first {
            if isAssignment(first) {
                words = words.dropFirst()
                // `X="a b" rm -rf ~`: the quoted value runs on to the token that closes it.
                if let quote = first.first(where: { $0 == "\"" || $0 == "'" }), first.filter({ $0 == quote }).count == 1 {
                    while let next = words.first {
                        words = words.dropFirst()
                        if next.contains(quote) { break }
                    }
                }
            } else if keywords.contains(first) {
                words = words.dropFirst()
            } else {
                break
            }
        }
        guard let raw = words.first else { return false }
        let bare = unquote(raw)
        // A stray quote left by splitting `echo "$(date)"`.
        if bare.isEmpty || bare == "[" || bare == "[[" { return false }
        // `\rm`, `r''m`, `$CMD`, `"$CMD"`, `${RM:-rm}`, `$(…)`, `*.sh`: can't tell what runs.
        if strict, bare.rangeOfCharacter(from: CharacterSet(charactersIn: "$\\'\"`*?{}[]")) != nil { return true }
        let program = NSString(string: clean(raw)).lastPathComponent.lowercased()
        let args = words.dropFirst().map(clean)
        // `~/.s[s]h`, `~/${D}h`, `$HOME/.z*rc`, `.g?t`: an expanded path the patterns can't read.
        if strict, words.dropFirst().contains(where: { isExpandedPath(unquote($0)) }) { return true }
        if wrappers.contains(program) {
            // `nice -n 5 rm -rf x`, `xargs -I {} rm -rf {}`: the first plain word is most likely the program;
            // any later word may be too.
            let rest = words.dropFirst()
            let firstPlain = rest.firstIndex { !$0.hasPrefix("-") && !isFlagValue($0) }
            return rest.indices.contains { i in
                !rest[i].hasPrefix("-") && isRiskySegment(rest[i...], strict: strict && i == firstPlain)
            }
        }
        if alwaysRisky.contains(program) || program.hasPrefix("mkfs.") { return true }
        if shells.contains(program) {
            // `bash -c 'rm -rf x'`, `bash -lc …`: judge the inline script's first command (its later commands
            // are already their own segments).
            guard let flag = args.firstIndex(where: { isShortCluster($0, containing: "c") }) else { return false }
            let script = words.dropFirst().dropFirst(flag + 1)
            return script.isEmpty || isRiskySegment(script.map(unquote)[...], strict: true)
        }
        if program.hasPrefix("python") {
            return args.contains { $0 == "-" || $0.hasPrefix("<<") || isShortCluster($0, containing: "c") }
        }
        if interpreters.contains(program) {
            return args.contains { inlineFlags.contains($0) || $0.hasPrefix("<<") }
        }
        if infra.contains(program) { return isRiskyInfra(args.map { $0.lowercased() }) }
        switch program {
        case "rm", "rmdir":
            // Plain `rm file` is fine; recursive is not.
            return program == "rm" && args.contains { has($0, short: ["r", "R"], long: ["--recursive"]) }
        case "chmod", "chown", "chgrp":
            return args.contains { has($0, short: ["R"], long: ["--recursive"]) }
        case "find":
            return args.contains { $0 == "-delete" || $0 == "-exec" || $0 == "-execdir" || $0 == "-ok" }
        case "rsync":
            return args.contains { $0.hasPrefix("--delete") || $0 == "--remove-source-files" }
        case "git":
            return isRiskyGit(args)
        case "kill", "killall", "pkill":
            return args.contains { $0 == "-9" || $0 == "-KILL" || $0 == "-s" }
        case "npm", "pnpm", "yarn":
            return args.first == "unpublish"
        default:
            return false
        }
    }

    /// A path argument with an expansion (`$*?[]{}`) that may reach home, the root, a variable's folder or a
    /// dot file. `src/*.swift` and `$PATH` aren't.
    private static func isExpandedPath(_ t: String) -> Bool {
        guard t.rangeOfCharacter(from: CharacterSet(charactersIn: "$*?[]{}")) != nil else { return false }
        return t.hasPrefix("~") || t.hasPrefix("/") || t.contains("$HOME") || t.contains("${HOME")
            || t.hasPrefix("$") && t.contains("/")
            || t.hasPrefix(".") && !t.hasPrefix("./") && !t.hasPrefix("../")
    }

    /// `5` in `nice -n 5`, `10s` in `timeout 10s`, `{}` in `xargs -I {}`.
    private static func isFlagValue(_ token: String) -> Bool {
        token == "{}" || token == "%" || token.range(of: #"^[\d.]+[smhd]?$"#, options: .regularExpression) != nil
    }

    private static func isAssignment(_ token: String) -> Bool {
        token.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\+?="#, options: .regularExpression) != nil
    }

    /// `-c`, `-lc`, `-ec`: a single-dash cluster of letters that includes `flag`.
    private static func isShortCluster(_ arg: String, containing flag: Character) -> Bool {
        guard arg.hasPrefix("-"), !arg.hasPrefix("--"), arg.count > 1 else { return false }
        let letters = arg.dropFirst()
        return letters.allSatisfy(\.isLetter) && letters.contains(flag)
    }

    /// `kubectl delete`, `aws s3 rb`, `gh repo delete`, `heroku apps:destroy`, `docker system prune`,
    /// `terraform destroy`, `docker compose down -v`.
    public static func isRiskyInfra(_ args: [String]) -> Bool {
        let verbs: Set<String> = ["rm", "rmi", "rb", "prune", "purge", "reset", "drop", "destroy", "delete", "remove",
                                  "unpublish", "flushall", "flushdb", "-destroy"]
        if args.contains(where: { verbs.contains($0) || $0.contains("delete") || $0.contains("destroy") }) { return true }
        return args.contains("down") && args.contains { $0 == "-v" || $0 == "--volumes" }
    }

    /// `git push --force`, `reset --hard`, `clean -f`, `branch -D`, `checkout -- …`, `restore`, `filter-branch`…
    public static func isRiskyGit(_ args: [String]) -> Bool {
        // Skip global options (`-C dir`, `-c k=v`) to find the subcommand.
        var rest = args[...]
        while let first = rest.first, first.hasPrefix("-") {
            // `-c alias.x=!sh`, `--config-env`, `--exec-path`: config and programs of the caller's choosing.
            if first == "-c" || first.hasPrefix("--config-env") || first.hasPrefix("--exec-path") { return true }
            rest = rest.dropFirst()
            if first == "-C" { rest = rest.dropFirst() }
        }
        guard let sub = rest.first else { return false }
        let opts = Array(rest.dropFirst())
        // Options that run a program (`--upload-pack=sh`, `grep -Osh`, `--extcmd`).
        let runs = ["--upload-pack", "--receive-pack", "--exec", "--open-files-in-pager", "--extcmd", "--template",
                    "--config"]
        if opts.contains(where: { o in o.hasPrefix("-O") || runs.contains { o == $0 || o.hasPrefix($0 + "=") } }) {
            return true
        }
        if ["fetch", "pull", "clone", "ls-remote", "archive"].contains(sub),
           opts.contains(where: { $0.hasPrefix("-u") && !$0.hasPrefix("--") }) { return true }
        switch sub {
        case "push":
            return opts.contains {
                has($0, short: ["f"], long: ["--force", "--delete", "--mirror", "--prune"])
                    || $0.hasPrefix("--force-with-lease") || $0.hasPrefix("+") || $0.hasPrefix(":")
            }
        case "reset": return opts.contains("--hard") || opts.contains("--merge") || opts.contains("--keep")
        case "clean": return opts.contains { has($0, short: ["f"], long: ["--force"]) }
        case "branch":
            return opts.contains { has($0, short: ["D"], long: []) }
                || opts.contains("--delete") && opts.contains("--force")
        case "checkout":
            return opts.contains("--") || opts.contains(".") || opts.contains { has($0, short: ["f"], long: ["--force"]) }
        case "restore", "filter-branch", "filter-repo", "update-ref", "reflog", "gc", "prune": return true
        case "stash": return opts.first == "drop" || opts.first == "clear"
        case "submodule": return opts.contains("foreach")
        case "bisect": return opts.first == "run"
        case "rebase", "difftool", "mergetool": return opts.contains("-x")
        case "credential": return true
        case "config":
            // Reading is fine; setting `core.hooksPath`, `core.fsmonitor` or an alias runs programs later.
            let reads: Set<String> = ["--get", "--get-all", "--get-regexp", "--list", "-l", "--global", "--local",
                                      "--system", "--show-origin", "--show-scope", "--name-only", "--null", "-z"]
            let plain = opts.filter { !$0.hasPrefix("-") }
            let onlyReads = opts.allSatisfy { !$0.hasPrefix("-") || reads.contains($0) }
                && (plain.count <= 1 || ["get", "list"].contains(plain[0]) && plain.count <= 2)
            return !onlyReads
        default: return false
        }
    }

    /// `-rf` has `r`; `--recursive` matches long. Short flags only count in a single-dash cluster.
    private static func has(_ arg: String, short: Set<Character>, long: Set<String>) -> Bool {
        if arg.hasPrefix("--") { return long.contains(arg) || long.contains { arg.hasPrefix($0 + "=") } }
        guard arg.hasPrefix("-"), arg.count > 1 else { return false }
        return arg.dropFirst().contains { short.contains($0) }
    }

    /// Only viewers (`cat`, `grep`, `ls`…) and no redirection: looking at a control file is fine.
    private static func isReadOnly(_ command: String, _ segments: [[String]]) -> Bool {
        let viewers: Set<String> = ["cat", "less", "more", "head", "tail", "grep", "egrep", "fgrep", "rg", "ag", "ls",
                                    "wc", "diff", "cmp", "file", "stat", "bat"]
        guard !command.contains(">") else { return false }
        return segments.allSatisfy { tokens in
            viewers.contains(NSString(string: clean(tokens[0])).lastPathComponent.lowercased())
        }
    }

    // MARK: Patches and other tools

    /// A Codex patch: risky when it touches a secret or control file, or names no file at all.
    public static func isRiskyPatch(_ patch: String) -> Bool {
        let headers = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
        let paths = patch.components(separatedBy: .newlines).compactMap { line -> String? in
            guard let header = headers.first(where: { line.hasPrefix($0) }) else { return nil }
            return String(line.dropFirst(header.count)).trimmingCharacters(in: .whitespaces)
        }
        return paths.isEmpty || paths.contains { isSecretPath($0) || isControlPath($0) }
    }

    /// MCP tools and the rest: a delete-like tool name, or any string in the input that is a secret or
    /// control path, destructive SQL or a risky command.
    public static func isRiskyTool(_ tool: String, input: JSONValue) -> Bool {
        let name = tool.components(separatedBy: "__").last ?? tool
        // snake_case, kebab-case and camelCase words: `delete_repo`, `dropTable`.
        let spaced = name.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .lowercased()
        let words = Set(spaced.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let verbs: Set<String> = ["delete", "drop", "destroy", "remove", "purge", "wipe", "truncate", "reset",
                                  "revoke", "unpublish", "deprovision", "rm"]
        if !words.isDisjoint(with: verbs) { return true }
        return strings(in: input).contains { text in
            mentionsSecret(text) || mentionsControlPath(text) || mentionsDestructiveSQL(text.lowercased())
                || isRiskyCommand(text, strict: false)
        }
    }

    /// Every string leaf in `value`. Object keys aren't included.
    private static func strings(in value: JSONValue) -> [String] {
        switch value {
        case .string(let s): [s]
        case .array(let items): items.flatMap(strings(in:))
        case .object(let fields): fields.values.flatMap(strings(in:))
        default: []
        }
    }

    /// `DROP TABLE`, `TRUNCATE TABLE`, `DELETE FROM t` without a `WHERE`. Expects lowercase text.
    public static func mentionsDestructiveSQL(_ lower: String) -> Bool {
        if lower.range(of: #"\b(drop|truncate)\s+(table|database|schema|index|view|user|role)\b"#,
                       options: .regularExpression) != nil { return true }
        if lower.range(of: #"\bdelete\s+from\s+[\w."]+\s*($|[;"')])"#, options: .regularExpression) != nil { return true }
        return lower.range(of: #"\bflushall\b"#, options: .regularExpression) != nil
    }

    // MARK: Secrets and control files

    /// A path to credentials or keys: `.env*`, `~/.ssh`, `~/.aws`, key files and the like.
    public static func isSecretPath(_ path: String) -> Bool {
        mentionsSecret(path)
    }

    /// A file that makes code run later on its own: git hooks and config, agent settings and MCP config,
    /// shell startup files, direnv, launch agents.
    public static func isControlPath(_ path: String) -> Bool {
        mentionsControlPath(path)
    }

    /// Any secret-looking path or tool anywhere in `text`.
    public static func mentionsSecret(_ text: String) -> Bool {
        let lower = text.lowercased()
        return secretPatterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    public static func mentionsControlPath(_ text: String) -> Bool {
        let lower = text.lowercased()
        return controlPatterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static let secretPatterns = [
        // `.env`, `.env.local`, `prod.env`; not `.envrc` or `environment`.
        #"(^|[\s/'"=:])[\w.-]*\.env(\.[\w.-]+)?($|[\s/'";,])"#,
        #"(^|[\s/'"=:])\.?(ssh|aws|gnupg|kube|docker)/"#,
        // The folder itself (`ln -s ~/.ssh s`); the dot is required, so `docker ps` isn't.
        #"(^|[\s/'"=:])\.(ssh|aws|gnupg|kube|docker)($|[\s'";,])"#,
        #"(^|[\s/'"=:])\.(npmrc|netrc|pgpass|pypirc|git-credentials)\b"#,
        #"\bid_(rsa|dsa|ecdsa|ed25519)\b"#,
        #"\.(pem|p12|pfx|key|keystore|jks|mobileprovision)\b"#,
        #"\bcredentials?\b"#,
        #"\bsecrets?\b"#,
        #"\bkeychain\b"#,
        #"\bsecurity\s+(find|dump|export)-"#,
        #"\bprintenv\b"#,
    ]

    private static let controlPatterns = [
        // Git hooks and config (`core.hooksPath`, `core.fsmonitor` run programs); husky hooks.
        #"(^|[\s/'"=:])\.git/"#,
        #"(^|[\s/'"=:])\.husky/"#,
        // The folders themselves (`ln -s .git g`), not `.gitignore`; global git config.
        #"(^|[\s/'"=:])\.git($|[\s'";,])"#,
        #"(^|[\s/'"=:])\.gitconfig\b"#,
        #"\.config/git/"#,
        #"(^|[\s/'"=:])\.husky($|[\s'";,])"#,
        // Claude Code and Codex settings, where hooks and MCP servers are defined.
        #"(^|[\s/'"=:])\.claude/settings[\w.-]*\.json"#,
        #"(^|[\s/'"=:])\.claude\.json\b"#,
        #"(^|[\s/'"=:])\.mcp\.json\b"#,
        #"(^|[\s/'"=:])\.codex/(hooks\.json|config\.toml)"#,
        // OpenCode's project and global config, where plugins, MCP servers and permissions are defined.
        #"(^|[\s/'"=:])\.opencode/"#,
        #"(^|[\s/'"=:])opencode\.jsonc?\b"#,
        #"\.config/opencode/"#,
        // Shell startup files and direnv.
        #"(^|[\s/'"=:])\.(zshrc|zshenv|zprofile|zlogin|zlogout|bashrc|bash_profile|bash_login|profile|envrc)($|[\s/'";,])"#,
        #"\.config/fish/config\.fish\b"#,
        #"library/launch(agents|daemons)/"#,
    ]
}
