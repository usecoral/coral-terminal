import Foundation
import os

/// T2.14: a saved command's alias, a short word typed at the prompt in Coral Terminal's tabs. Coral never writes the
/// user's dotfiles: the app writes `aliases.zsh`, `aliases.bash` and `aliases.fish` into the guard folder the shells
/// already read (`$CORAL_TERMINAL_HOOKS`), and the shell integration scripts read the one for their shell at each
/// prompt. Each file holds three lists, one entry per alias: its name, its project folder ("" for everywhere) and the
/// body of the function the shell defines for it. A function, not a shell alias, so the words typed after it pass on.
///
/// The scripts decide what is defined where: the global aliases, plus those of the deepest project `$PWD` is in, a
/// project's own winning over a global of the same name; never a name the shell already has; and only Coral's own
/// functions are ever removed.
enum CommandAliases {
    struct Alias: Equatable, Sendable {
        var name: String
        var command: String
        /// The project's folder, an absolute path; nil works everywhere.
        var projectFolder: String?

        init(name: String, command: String, projectFolder: String? = nil) {
            self.name = name
            self.command = command
            self.projectFolder = projectFolder
        }
    }

    enum Shell: CaseIterable, Sendable {
        case zsh, bash, fish

        /// The file in the guard folder the shell's script reads.
        var fileName: String {
            switch self {
            case .zsh: "aliases.zsh"
            case .bash: "aliases.bash"
            case .fish: "aliases.fish"
            }
        }
    }

    static let maxNameLength = 40

    /// Words a shell gives a meaning of its own (reserved words and builtins of zsh, bash and fish): an alias by one
    /// of these names would be skipped by the shells anyway, so the app refuses it up front.
    static let reservedNames: Set<String> = [
        // Reserved words.
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "case", "esac", "while", "until", "function",
        "time", "select", "coproc", "repeat", "foreach", "end", "nocorrect", "noglob", "not", "and", "or", "begin",
        "switch", "!", "{", "}", "[[", "]]",
        // Builtins.
        ".", "[", ":", "cd", "echo", "exit", "export", "source", "alias", "unalias", "set", "unset", "eval", "exec",
        "test", "true", "false", "builtin", "command", "type", "read", "return", "local", "pwd", "kill", "jobs", "fg",
        "bg", "wait", "trap", "declare", "typeset", "readonly", "shift", "break", "continue", "let", "printf", "hash",
        "history", "umask", "ulimit", "getopts", "shopt", "setopt", "unsetopt", "emulate", "whence", "where", "which",
        "autoload", "bindkey", "zle", "compdef", "functions", "unfunction", "bind", "enable", "disable", "help",
        "logout", "times", "dirs", "pushd", "popd", "disown", "suspend", "caller", "complete", "compgen", "mapfile",
        "readarray", "fc", "rehash", "zmodload", "print", "vared", "sched", "abbr", "status", "string", "math",
        "contains", "count", "argparse", "fish_prompt", "realpath", "r",
    ]

    /// `[A-Za-z_][A-Za-z0-9_.-]*`, at most 40 characters, and not a word the shells keep for themselves.
    static func isValidName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard let first = bytes.first, bytes.count <= maxNameLength, !reservedNames.contains(name) else { return false }
        func letter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F }
        guard letter(first) else { return false }
        return bytes.dropFirst().allSatisfy { letter($0) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D }
    }

    /// One alias as the files carry it: checked and tidied.
    private struct Entry: Equatable {
        var name: String
        /// "" for everywhere.
        var folder: String
        var command: String
    }

    /// The aliases the files carry, in order: invalid names, commands that are empty or hold a NUL, and project
    /// folders that aren't absolute paths are left out, and only the first of two aliases with the same name and
    /// folder is kept. Trailing white space goes from a command (the words typed after the name go on its last line),
    /// and trailing slashes from a folder; the folder "/" is everywhere.
    private static func entries(_ aliases: [Alias]) -> [Entry] {
        var out: [Entry] = []
        for alias in aliases {
            guard isValidName(alias.name), !alias.command.contains("\0") else { continue }
            let command = String(alias.command.reversed().drop { $0.isWhitespace || $0.isNewline }.reversed())
            guard !command.isEmpty else { continue }
            var folder = ""
            if let project = alias.projectFolder {
                guard project.hasPrefix("/"), !project.contains("\0") else { continue }
                folder = project
                while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
                if folder == "/" { folder = "" }
            }
            guard !out.contains(where: { $0.name == alias.name && $0.folder == folder }) else { continue }
            out.append(Entry(name: alias.name, folder: folder, command: command))
        }
        return out
    }

    /// The file for `shell`. Pure: the same aliases always give the same text.
    static func render(_ aliases: [Alias], shell: Shell) -> String {
        let list = entries(aliases)
        var text = "# Coral Terminal: aliases of the saved commands. The app writes this file and replaces it whole.\n"
        switch shell {
        case .zsh, .bash:
            func array(_ name: String, _ values: [String]) -> String {
                "_coral_ti_al_\(name)=(" + values.map(shQuote).joined(separator: " ") + ")\n"
            }
            text += array("names", list.map(\.name))
            text += array("dirs", list.map(\.folder))
            text += array("bodies", list.map(shBody))
        case .fish:
            func list_(_ name: String, _ values: [String]) -> String {
                "set -g __coral_terminal_al_\(name)" + values.map { " " + fishQuote($0) }.joined() + "\n"
            }
            text += list_("names", list.map(\.name))
            text += list_("dirs", list.map(\.folder))
            text += list_("bodies", list.map(fishBody))
        }
        return text
    }

    /// zsh and bash: the command runs as typed at the prompt, with the words after the name added (`"$@"` inside
    /// the evaluated text, so each word stays one word). A project's runs in a subshell in its folder, so the shell
    /// stays where it is, the exit status is the command's, and ^C stops it as it would the command.
    private static func shBody(_ entry: Entry) -> String {
        let run = "\\builtin eval " + shQuote(argsEnd(entry.command) + " \"$@\"")
        guard !entry.folder.isEmpty else { return run }
        return "( \\builtin cd -- \(shQuote(entry.folder)) || \\builtin exit; \(run) )"
    }

    /// fish: the words after the name are escaped onto the command. A project's goes to its folder and back,
    /// keeping the status; stopped with ^C before it went back, the script takes the shell back at the next prompt
    /// (`__coral_terminal_al_back`).
    private static func fishBody(_ entry: Entry) -> String {
        let run = "eval \(fishQuote(argsEnd(entry.command))) (string escape -- $argv)"
        guard !entry.folder.isEmpty else { return run }
        return """
            set -l __coral_back $PWD
            set -l __coral_mark 0
            if not set -q __coral_terminal_al_back
                set -g __coral_terminal_al_back $PWD
                set __coral_mark 1
            end
            if not builtin cd -- \(fishQuote(entry.folder))
                test $__coral_mark = 1; and set -e __coral_terminal_al_back
                return 1
            end
            \(run)
            set -l __coral_status $status
            builtin cd -- $__coral_back
            test $__coral_mark = 1; and set -e __coral_terminal_al_back
            return $__coral_status
            """
    }

    /// The command with trailing spaces and `;` taken off, so the words typed after the name join it (`npm test;`
    /// would run them as a command of their own).
    static func argsEnd(_ command: String) -> String {
        var text = Substring(command)
        while let last = text.last, last == ";" || last.isWhitespace { text = text.dropLast() }
        return String(text)
    }

    /// POSIX single quotes: each ' becomes '\''.
    static func shQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// fish single quotes: only \ and ' are escaped inside them.
    static func fishQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    /// Writes the three files into `folder` (made 0700 if missing), each 0600 and atomically, skipping a file that
    /// already holds the same text. With no alias left to carry, the files are removed instead, and each open shell
    /// removes Coral's functions at its next prompt. Throws, writing nothing more, when the folder or a file is a
    /// symlink or someone else's.
    static func write(_ aliases: [Alias], to folder: URL) throws {
        let present = try SecureFiles.checkFolderIfPresent(folder)
        if entries(aliases).isEmpty {
            guard present else { return }
            for shell in Shell.allCases {
                let url = folder.appendingPathComponent(shell.fileName, isDirectory: false)
                if try SecureFiles.checkFile(url) { try FileManager.default.removeItem(at: url) }
            }
            return
        }
        try SecureFiles.ensureFolder(folder, createParents: true)
        for shell in Shell.allCases {
            let url = folder.appendingPathComponent(shell.fileName, isDirectory: false)
            let data = Data(render(aliases, shell: shell).utf8)
            if SecureFiles.matches(url, data) { continue }
            try SecureFiles.writeAtomically(data, to: url)
        }
    }

    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "command-aliases")

    /// `write` into the app's guard folder (`AgentGuard.default.folder`, the `$CORAL_TERMINAL_HOOKS` of its shells,
    /// where the T1.9 flag files go too). A failure is logged: the shells keep what they had.
    static func sync(_ aliases: [Alias]) {
        do {
            try write(aliases, to: AgentGuard.default.folder)
        } catch {
            log.error("Couldn't write the aliases for the shells: \(error.localizedDescription, privacy: .public)")
        }
    }
}
