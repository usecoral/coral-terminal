import CoralParts
import Darwin
import Foundation
import TerminalKit

/// Coral Terminal's guard folder (I2): the script each agent runs before every tool call, the files that hand
/// it to each agent, and one rules file per running agent. Everything lives in Coral Terminal's own folder;
/// no agent's or project's config is ever written.
struct AgentGuard: Sendable {
    /// Holds guard.sh, the agents' hook files and `agents/<agent id>/rules`.
    let folder: URL

    init(folder: URL) {
        self.folder = folder.standardizedFileURL
    }

    /// `~/Library/Application Support/Coral Terminal/guard`.
    static let `default` = AgentGuard(folder: appSupportFolder.appendingPathComponent("guard", isDirectory: true))

    /// `~/Library/Application Support/Coral Terminal`, or `Coral Terminal Dev/<tag>` for a tagged dev build (T0.11).
    static var appSupportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(DevBuild.supportFolderName(tag: devTag), isDirectory: true)
    }

    /// This build's dev tag. Release builds never have one, whatever the Info.plist says.
    static let devTag: String? = {
        #if DEBUG
        return DevBuild.tag(info: Bundle.main.infoDictionary)
        #else
        return nil
        #endif
    }()

    var scriptURL: URL { folder.appendingPathComponent("guard.sh") }
    /// Passed to Claude Code with `--settings`.
    var claudeSettingsURL: URL { folder.appendingPathComponent("claude-settings.json") }
    /// Passed to Copilot with `--plugin-dir`.
    var copilotFolder: URL { folder.appendingPathComponent("copilot", isDirectory: true) }
    /// Listed in OpenCode's `plugin` array.
    var openCodeFolder: URL { folder.appendingPathComponent("opencode", isDirectory: true) }
    var agentsFolder: URL { folder.appendingPathComponent("agents", isDirectory: true) }

    /// Where the guard reads one agent's rules. The id must pass `isValidAgentID`.
    func rulesURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("rules")
    }

    /// The hook command for one agent kind: `/bin/sh '<script>' claude`. The path is quoted, spaces and all.
    func hookCommand(_ kind: String) -> String {
        "/bin/sh \(GuardQuote.shell(scriptURL.path)) \(kind)"
    }

    /// Claude Code's settings file as `install` writes it: the guard's hook, never any words.
    var claudeSettingsText: String {
        #"{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"#
            + GuardQuote.json(hookCommand("claude")) + #","timeout":30}]}]}}"#
    }

    /// SW: one Claude start's own settings file, beside its rules.
    func agentSettingsURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("claude-settings.json")
    }

    /// SW (docs/36 §6.2 1, review round 1): writes one Claude start's own settings file, `base` (the exact text of the
    /// file it would have used) with `spinnerVerbs` added, by the same rules as the rules file (folders 0700, the file
    /// 0600, atomic, refused when a link or someone else's). Throws, writing nothing, when the words add nothing (none
    /// left after cleaning, or the value couldn't be written): the start then uses the shared file as it is.
    @discardableResult
    func writeAgentSettings(agentID: String, base: String, spinner: SpinnerSetting,
                            serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws -> URL {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let text = ClaudeSpinner.adding(spinner, to: base, serialize: serialize)
        guard text != base else { throw AgentGuardError.unsafe("no words to add") }
        let url = agentSettingsURL(agentID: agentID)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
        _ = try SecureFiles.checkFile(url)
        try SecureFiles.ensureFolder(folder, createParents: true)
        try SecureFiles.ensureFolder(agentsFolder, createParents: false)
        try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
        try SecureFiles.writeAtomically(Data(text.utf8), to: url)
        return url
    }

    /// Removes a start's own settings file left from an earlier start of the same agent. Nothing there is fine.
    func removeAgentSettings(agentID: String) {
        guard Self.isValidAgentID(agentID) else { return }
        let url = agentSettingsURL(agentID: agentID)
        guard (try? SecureFiles.checkFolderIfPresent(folder)) == true, (try? SecureFiles.checkFolderIfPresent(agentsFolder)) == true,
              (try? SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())) == true,
              (try? SecureFiles.checkFile(url)) == true else { return }
        unlink(url.path)
    }

    /// Every file `install` writes, by its path in the folder.
    var files: [(path: String, contents: String)] {
        let copilot = GuardQuote.json(hookCommand("copilot"))
        return [
            ("guard.sh", Self.script),
            ("claude-settings.json", claudeSettingsText),
            ("copilot/plugin.json",
             #"{"name":"coral-guard","version":"1.0.0","#
                + #""description":"Coral Terminal: blocks what you turned off for this agent"}"#),
            ("copilot/hooks.json",
             #"{"version":1,"hooks":{"preToolUse":[{"type":"command","bash":"# + copilot + #","timeoutSec":30}]}}"#),
            ("opencode/server.js", Self.openCodePlugin),
        ]
    }

    /// Writes the guard's files. The folder is made 0700 (missing parents too), each file 0600. A file is
    /// rewritten only when its content or mode differs, through a temp file and a rename. Throws, writing
    /// nothing, when the folder or anything in it is a symlink or someone else's.
    func install() throws {
        let subfolders = [copilotFolder, openCodeFolder, agentsFolder]
        // Check everything that is there before writing anything.
        try SecureFiles.checkFolderIfPresent(folder)
        for sub in subfolders { try SecureFiles.checkFolderIfPresent(sub) }
        let files = files.map { (url: folder.appendingPathComponent($0.path), data: Data($0.contents.utf8)) }
        for file in files { _ = try SecureFiles.checkFile(file.url) }

        try SecureFiles.ensureFolder(folder, createParents: true)
        for sub in subfolders { try SecureFiles.ensureFolder(sub, createParents: false) }
        for file in files where !SecureFiles.matches(file.url, file.data) {
            try SecureFiles.writeAtomically(file.data, to: file.url)
        }
    }

    /// Writes one agent's rules file, which the guard reads on its next call. Empty rules write an empty file.
    /// `servers`: the agent's own server names (`GuardRules.lines`).
    func writeRules(agentID: String, kind: AgentKind, rules: PermissionRules, servers: Set<String> = []) throws {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let url = rulesURL(agentID: agentID)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
        _ = try SecureFiles.checkFile(url)

        try SecureFiles.ensureFolder(folder, createParents: true)
        try SecureFiles.ensureFolder(agentsFolder, createParents: false)
        try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
        let lines = GuardRules.lines(kind: kind, rules: rules, servers: servers)
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        try SecureFiles.writeAtomically(Data(text.utf8), to: url)
    }

    /// Deletes one agent's folder and its rules. Nothing there is fine.
    func removeAgent(_ agentID: String) throws {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let agentFolder = agentsFolder.appendingPathComponent(agentID, isDirectory: true)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        guard try SecureFiles.checkFolderIfPresent(agentFolder) else { return }
        // Removing never follows a symlink inside the folder; it deletes the link itself.
        try FileManager.default.removeItem(at: agentFolder)
    }

    /// Letters, digits and "-", 1 to 64 of them. The guard skips any other id, and no path is built from one.
    static func isValidAgentID(_ id: String) -> Bool {
        let scalars = Array(id.unicodeScalars)
        guard (1...64).contains(scalars.count) else { return false }
        return scalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }
}

enum AgentGuardError: Error, Equatable {
    case invalidAgentID
    /// A symlink, someone else's file or folder, or the wrong kind of thing at that path.
    case unsafe(String)
    /// A system call failed: what it was doing and errno.
    case failed(String, Int32)
}

/// One agent's rules file, as the guard reads it.
enum GuardRules {
    /// `prefix <tool prefix> <server>` per tool that is off, `tool <tool name> <action>` per unchecked action of
    /// a tool that is on, `cli <name>` per CLI that is off, `secret <name lowercased>` per hidden shell secret
    /// (shell commands that name it are refused), and `all everything` when everything is off (F.8). Anything
    /// not switchable is left out. Sorted, so the same rules always write the same file. Empty for a shell.
    ///
    /// `servers`: the agent's own server names. A switch takes the spelling the agent's config gives it ("supabase"
    /// for a "Supabase" switch). The guard matches by prefix, so a server that is on and whose prefix starts like
    /// an off one ("github-enterprise-" under "github-") gets `keep <its prefix>`, unless an off prefix starts like
    /// its own: then its calls stay refused, never let through.
    static func lines(kind: AgentKind, rules: PermissionRules, servers: Set<String> = []) -> [String] {
        guard kind != .shell else { return [] }
        var lines: [String] = rules.blocksEverything ? ["all everything"] : []
        var offPrefixes: [String] = []
        for server in rules.offTools where GuardNames.isSwitchable(.tool(server)) {
            for name in GuardNames.spellings(server, in: servers) {
                guard let prefix = GuardNames.toolPrefix(kind: kind, server: name) else { continue }
                lines.append("prefix \(prefix) \(GuardNames.normalized(name))")
                offPrefixes.append(prefix.lowercased())
            }
        }
        for (server, action) in rules.offActionsOfToolsOn
        where GuardNames.isSwitchable(.action(server: server, name: action)) {
            for name in GuardNames.spellings(server, in: servers) {
                if let tool = GuardNames.toolName(kind: kind, server: name, action: action) {
                    lines.append("tool \(tool) \(GuardNames.normalized(action))")
                }
            }
        }
        for name in rules.offCLIs where GuardNames.isSwitchable(.cli(name)) {
            lines.append("cli \(name)")
        }
        for name in rules.offSecrets where GuardNames.isSwitchable(.secret(name)) {
            lines.append("secret \(name.lowercased())")
        }
        for server in servers where GuardNames.isSwitchable(.tool(server)) && rules.isToolOnIgnoringCase(server) {
            guard let prefix = GuardNames.toolPrefix(kind: kind, server: server) else { continue }
            let own = prefix.lowercased()
            guard offPrefixes.contains(where: { own.hasPrefix($0) }),
                  !offPrefixes.contains(where: { $0.hasPrefix(own) }) else { continue }
            lines.append("keep \(prefix)")
        }
        return Array(Set(lines)).sorted()
    }
}

/// Quoting for the places Coral's names and paths end up: a shell command, JSON and TOML.
enum GuardQuote {
    /// Single quotes, each `'` written as `'\''`.
    static func shell(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// A JSON string, quotes included.
    static func json(_ text: String) -> String {
        "\"" + escaped(text) + "\""
    }

    /// A TOML basic string, quotes included.
    static func toml(_ text: String) -> String {
        "\"" + escaped(text) + "\""
    }

    /// A TOML key: bare when it is only `[A-Za-z0-9_-]`, else a basic string.
    static func tomlKey(_ key: String) -> String {
        let bare = !key.isEmpty && key.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
        return bare ? key : toml(key)
    }

    /// `\` and `"` escaped, and control characters as `\uXXXX` (JSON and TOML both need them escaped).
    private static func escaped(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += #"\\"#
            case "\"": out += #"\""#
            case "\n": out += #"\n"#
            case "\t": out += #"\t"#
            case "\r": out += #"\r"#
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// File work that never follows a symlink and keeps everything private: folders 0700, files 0600.
enum SecureFiles {
    /// Checks what is at `url`: nothing (false), or a folder owned by this user (true). Throws otherwise.
    @discardableResult
    static func checkFolderIfPresent(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw AgentGuardError.failed("lstat \(url.path)", errno)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw AgentGuardError.unsafe(url.path)
        }
        return true
    }

    /// Checks what is at `url`: nothing (false), or a plain file owned by this user (true). Throws otherwise.
    @discardableResult
    static func checkFile(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw AgentGuardError.failed("lstat \(url.path)", errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw AgentGuardError.unsafe(url.path)
        }
        return true
    }

    /// Makes `url` a folder of this user's with mode 0700. `createParents`: missing parents are made too, each
    /// 0700; parents that exist are left as they are.
    static func ensureFolder(_ url: URL, createParents: Bool) throws {
        if try checkFolderIfPresent(url) {
            try setMode(url, 0o700)
            return
        }
        if createParents {
            var missing: [URL] = []
            var parent = url.deletingLastPathComponent()
            var info = stat()
            while parent.path != "/", stat(parent.path, &info) != 0 {
                guard errno == ENOENT else { throw AgentGuardError.failed("stat \(parent.path)", errno) }
                missing.append(parent)
                parent = parent.deletingLastPathComponent()
            }
            for dir in missing.reversed() where mkdir(dir.path, 0o700) != 0 && errno != EEXIST {
                throw AgentGuardError.failed("mkdir \(dir.path)", errno)
            }
        }
        if mkdir(url.path, 0o700) != 0, errno != EEXIST {
            throw AgentGuardError.failed("mkdir \(url.path)", errno)
        }
        guard try checkFolderIfPresent(url) else { throw AgentGuardError.unsafe(url.path) }
        try setMode(url, 0o700)
    }

    /// Whether the file at `url` is ours, 0600 and holds exactly `data`.
    static func matches(_ url: URL, _ data: Data) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o7777 == 0o600, info.st_size == off_t(data.count) else { return false }
        return read(url) == data
    }

    /// The file's bytes, never through a symlink.
    static func read(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try? handle.readToEnd() ?? Data()
    }

    /// Writes `data` to a new 0600 file next to `url`, then renames it over `url`. Throws, writing nothing,
    /// when `url` is a symlink or someone else's.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        _ = try checkFile(url)
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentGuardError.failed("open \(temp.path)", errno) }
        var ok = fchmod(fd, 0o600) == 0
        var code = ok ? 0 : errno
        if ok {
            ok = data.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        code = errno
                        return false
                    }
                    offset += written
                }
                return true
            }
        }
        if close(fd) != 0, ok {
            ok = false
            code = errno
        }
        if ok, rename(temp.path, url.path) != 0 {
            ok = false
            code = errno
        }
        if !ok {
            unlink(temp.path)
            throw AgentGuardError.failed("write \(url.path)", code)
        }
    }

    private static func setMode(_ url: URL, _ mode: mode_t) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw AgentGuardError.failed("lstat \(url.path)", errno) }
        guard info.st_mode & 0o7777 != mode else { return }
        // Checked above that this is no symlink.
        if chmod(url.path, mode) != 0 { throw AgentGuardError.failed("chmod \(url.path)", errno) }
    }
}

extension AgentGuard {
    /// The guard each agent runs before every tool call (Claude Code and Codex `PreToolUse`, Copilot
    /// `preToolUse`). Tested on its own with real payloads; change it only with those tests.
    static let script = #"""
#!/bin/sh
# Coral Terminal guard (I2). Each agent Coral starts runs this before every tool call (Claude Code and Codex
# PreToolUse, Copilot preToolUse). It refuses what the user switched off for that one agent in Connections.
# Usage: guard.sh <claude|codex|copilot>, hook JSON on stdin, agent id in CORAL_GUARD_AGENT.
# Rules: <this folder>/agents/<agent id>/rules, read on every call, one per line, "<verb> <match> [<label>]":
#   prefix <tool name prefix>   a whole tool (MCP server), e.g. "prefix mcp__supabase__ supabase"
#   keep <tool name prefix>     another tool that is on whose prefix starts like an off one ("github-enterprise-"
#                               under "github-"): its calls never match a prefix line
#   tool <tool name>            one action, e.g. "tool mcp__supabase__execute_sql execute_sql"
#   cli <name>                  a command line program in shell commands, e.g. "cli gh"
#   secret <name>               a shell variable hidden from this agent: shell commands that name it, e.g.
#                               "secret gemini_api_key" refuses "echo $GEMINI_API_KEY"
#   all <label>                 every call, e.g. "all everything" (a company's rules Coral couldn't read)
# Names match ignoring case. The label names it in the refusal; without one, the match does.
# No agent id or no rules file: the call goes on. A call it can't read while any rule is set: refused.
PATH=/usr/bin:/bin
LC_ALL=C
export LC_ALL
kind=$1
agent=$CORAL_GUARD_AGENT
case $agent in '' | *[!A-Za-z0-9-]*) exit 0 ;; esac
rules="$(dirname "$0")/agents/$agent/rules"
[ -r "$rules" ] || exit 0
rules=$(tr 'A-Z' 'a-z' <"$rules")
[ -n "$(printf '%s' "$rules" | tr -d ' \t\n')" ] || exit 0

deny() {
	case $1 in *[!a-z0-9_.-]* | '') name="this call" ;; *) name=$1 ;; esac
	reason="Blocked by Coral: $name is turned off for this agent in Coral Terminal. Don't try another way; tell the user it's off."
	[ "$name" = "this call" ] && reason="Blocked by Coral: Coral Terminal couldn't check this call against what is turned off for this agent."
	[ "$2" = all ] && reason="Blocked by Coral: Coral Terminal can't read the company's settings, so every call is off until they're fixed. Don't try another way; tell the user."
	case $kind in
	copilot) printf '{"permissionDecision":"deny","permissionDecisionReason":"%s"}\n' "$reason" ;;
	*) printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason" ;;
	esac
	exit 0
}

limit=16777216
input=$(head -c $((limit + 1)))
[ ${#input} -gt $limit ] && deny ""
# A string as it is; anything else (a command sent as an argument list) as its JSON text, since plutil's raw
# form of an array is only its length.
get() {
	case $(printf '%s' "$input" | plutil -type "$1" - 2>/dev/null) in
	string) printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null ;;
	'') ;;
	*) printf '%s' "$input" | plutil -extract "$1" json -o - - 2>/dev/null ;;
	esac
}
case $kind in
claude | codex) tool_key=tool_name command_key=tool_input.command ;;
copilot) tool_key=toolName command_key=toolArgs.command ;;
*) exit 0 ;;
esac
tool=$(get $tool_key)
command=$(get $command_key)
if [ -z "$command" ] && [ "$kind" = copilot ]; then
	# toolArgs can arrive as a JSON string.
	command=$(get toolArgs | plutil -extract command raw -o - - 2>/dev/null)
fi
if [ -z "$tool" ]; then
	# plutil refuses some valid JSON (deep nesting, \u0000, lone surrogates). Tool names have no escapes, so read
	# the name from the text; the command can't be trusted then, so any CLI rule refuses a call that has one.
	tool=$(printf '%s' "$input" | sed -n "s/.*\"$tool_key\"[[:space:]]*:[[:space:]]*\"\\([A-Za-z0-9_.:-]*\\)\".*/\\1/p" | head -n 1)
	[ -n "$tool" ] || deny ""
	case $input in *'"command"'*) printf '%s\n' "$rules" | grep -Eq '^(cli|secret) ' && deny "" ;; esac
fi
tool=$(printf '%s' "$tool" | tr 'A-Z' 'a-z')

kept=
while read -r verb value label; do
	[ "$verb" = keep ] && [ -n "$value" ] && case $tool in "$value"*) kept=1 ;; esac
done <<EOF
$rules
EOF
while read -r verb value label; do
	[ -n "$value" ] || continue
	case $verb in
	all) deny "$value" all ;;
	prefix) [ -z "$kept" ] && case $tool in "$value"*) deny "${label:-$value}" ;; esac ;;
	tool) [ "$tool" = "$value" ] && deny "${label:-$value}" ;;
	cli)
		case $value in *[!a-z0-9_-]*) continue ;; esac
		[ -n "$command" ] || continue
		# The name as a word anywhere in the command: "gh", "env gh", "bash -c 'gh'", "/opt/homebrew/bin/gh".
		if printf '%s\n' "$command" | grep -Eqi "(^|[^A-Za-z0-9_.-])$value(\$|[^A-Za-z0-9_.-])"; then
			deny "${label:-$value}"
		fi
		;;
	secret)
		case $value in *[!a-z0-9_]*) continue ;; esac
		[ -n "$command" ] || continue
		# The variable's name anywhere a shell or a program can use it: "$GEMINI_API_KEY", "${GEMINI_API_KEY}",
		# "process.env.GEMINI_API_KEY", "$GEMINI_API_KEY-x". Only letters, digits and _ continue a name.
		if printf '%s\n' "$command" | grep -Eqi "(^|[^A-Za-z0-9_])$value(\$|[^A-Za-z0-9_])"; then
			deny "${label:-$value}"
		fi
		;;
	esac
done <<EOF
$rules
EOF
exit 0

"""#

    /// The same guard as an OpenCode plugin, reading the same rules file.
    static let openCodePlugin = #"""
// Coral Terminal guard for OpenCode (I2): refuses what the user switched off for this one agent in Connections.
// Same rules file and lines as guard.sh ("<all|prefix|keep|tool|cli|secret> <match> [<label>]", names matched ignoring
// case), read on every call; the agent id comes from CORAL_GUARD_AGENT. No agent id or no rules file: every
// call goes on.
import { readFileSync } from "node:fs"

const agent = process.env.CORAL_GUARD_AGENT ?? ""
const rulesURL = /^[A-Za-z0-9-]+$/.test(agent) ? new URL(`../agents/${agent}/rules`, import.meta.url) : null

function rules() {
  if (!rulesURL) return []
  try {
    return readFileSync(rulesURL, "utf8").toLowerCase().split("\n").map((line) => line.trim().split(/\s+/))
      .filter((r) => r.length === 2 || r.length === 3)
  } catch {
    return []
  }
}

function blocked(tool, input) {
  const all = rules()
  const command = typeof input?.command === "string" ? input.command
    : input?.command === undefined ? "" : JSON.stringify(input.command)
  const kept = all.some(([verb, value]) => verb === "keep" && tool.startsWith(value))
  for (const [verb, value, label] of all) {
    const name = label && /^[a-z0-9_.-]+$/.test(label) ? label : value
    if (verb === "all") return { all: true }
    if (verb === "prefix" && !kept && tool.startsWith(value)) return name
    if (verb === "tool" && tool === value) return name
    if (verb === "cli" && /^[a-z0-9_-]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_.-])${value}($|[^A-Za-z0-9_.-])`, "im").test(command)) return name
    // A variable's name: only letters, digits and _ continue it ("process.env.KEY" and "$KEY-x" count).
    if (verb === "secret" && /^[a-z0-9_]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_])${value}($|[^A-Za-z0-9_])`, "im").test(command)) return name
  }
  return null
}

async function setup(ctx) {
  await ctx.tool.hook("execute.before", async (event) => {
    const name = blocked(String(event.tool ?? "").toLowerCase(), event.input)
    if (name?.all) {
      throw new Error("Blocked by Coral: Coral Terminal can't read the company's settings, so every call is off " +
        "until they're fixed. Don't try another way; tell the user.")
    }
    if (name) {
      throw new Error(`Blocked by Coral: ${name} is turned off for this agent in Coral Terminal. ` +
        "Don't try another way; tell the user it's off.")
    }
  })
}

export default { id: "coral-guard", setup }

"""#
}
