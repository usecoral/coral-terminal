import Foundation

/// Host to app (v10, T1.9): what the shell at a session's prompt is doing, for command suggestions. The host reads the
/// typed line from its own copy of the screen (`line`, `away`), and passes on what Coral's shell integration reports in
/// its signed OSC (`command`, `finished`, `report`; `ShellReports` in coral-pty-host). Not kept or synced: a client
/// that subscribes late hears the next change.
public struct ShellEvent: Sendable, Equatable {
    public var session: UUID
    public var kind: Kind

    public enum Kind: Sendable, Equatable {
        /// At a shell prompt: the line typed so far.
        case line(ShellLine)
        /// Not at a prompt any more: a command runs, a full-screen app or another program has the screen.
        case away
        /// A command started, typed in `folder`.
        case command(folder: String, text: String)
        /// The last command ended with `exit`.
        case finished(exit: Int32)
        /// The shell's setup, sent at each prompt: `ShellReport` names the keys.
        case report([String: String])
        /// Tab at a zsh prompt: what zsh's own completion offers, for Coral's list (AC3).
        case choices(ShellChoices)
    }

    public init(session: UUID, kind: Kind) {
        self.session = session
        self.kind = kind
    }

    /// The longest text any field may carry; the host drops a longer one.
    public static let maxText = 16 * 1024

    enum Tag: UInt8 {
        case line = 1, away, command, finished, report, choices
    }

    func encode(into p: inout [UInt8]) {
        p.appendUUID(session)
        switch kind {
        case .line(let line):
            p.append(Tag.line.rawValue)
            p.appendBigEndian(line.prompt)
            p.append(line.atEnd ? 1 : 0)
            p.appendBigEndian(line.column)
            p.appendBigEndian(line.row)
            p += Array(line.text.utf8)
        case .away:
            p.append(Tag.away.rawValue)
        case .command(let folder, let text):
            p.append(Tag.command.rawValue)
            p += Array(folder.utf8)
            p.append(0)
            p += Array(text.utf8)
        case .finished(let exit):
            p.append(Tag.finished.rawValue)
            p.appendBigEndian(UInt32(bitPattern: exit))
        case .report(let fields):
            p.append(Tag.report.rawValue)
            for (i, (key, value)) in fields.sorted(by: { $0.key < $1.key }).enumerated() {
                if i > 0 { p.append(0) }
                p += Array("\(key)=\(value)".utf8)
            }
        case .choices(let choices):
            p.append(Tag.choices.rawValue)
            p.appendBigEndian(choices.list)
            p.appendBigEndian(choices.column)
            p.appendBigEndian(choices.row)
            for choice in choices.items {
                p.append(choice.kind.rawValue)
                p += Array(choice.word.utf8)
                p.append(0)
                p += Array(choice.line.utf8)
                p.append(0)
            }
        }
    }

    static func decode(_ p: [UInt8]) -> ShellEvent? {
        guard p.count >= 17, let tag = Tag(rawValue: p[16]) else { return nil }
        let session = p.uuid(at: 0)
        let rest = Array(p[17...])
        func text(_ bytes: ArraySlice<UInt8>) -> String? {
            guard bytes.count <= maxText, let s = String(bytes: bytes, encoding: .utf8) else { return nil }
            return s
        }
        switch tag {
        case .line:
            guard rest.count >= 9, let line = text(rest[9...]) else { return nil }
            return ShellEvent(session: session, kind: .line(ShellLine(
                prompt: rest.bigEndianUInt32(at: 0), text: line, atEnd: rest[4] & 1 != 0,
                column: rest.bigEndianUInt16(at: 5), row: rest.bigEndianUInt16(at: 7))))
        case .away:
            return rest.isEmpty ? ShellEvent(session: session, kind: .away) : nil
        case .command:
            guard let zero = rest.firstIndex(of: 0), let folder = text(rest[..<zero]),
                  let command = text(rest[(zero + 1)...]) else { return nil }
            return ShellEvent(session: session, kind: .command(folder: folder, text: command))
        case .finished:
            guard rest.count == 4 else { return nil }
            return ShellEvent(session: session, kind: .finished(exit: Int32(bitPattern: rest.bigEndianUInt32(at: 0))))
        case .report:
            var fields: [String: String] = [:]
            for item in rest.split(separator: 0, omittingEmptySubsequences: true) {
                guard let s = text(item), let eq = s.firstIndex(of: "=") else { return nil }
                fields[String(s[..<eq])] = String(s[s.index(after: eq)...])
            }
            return ShellEvent(session: session, kind: .report(fields))
        case .choices:
            guard rest.count >= 8 else { return nil }
            var items: [ShellChoice] = []
            var i = 8
            while i < rest.count {
                guard let kind = ShellChoice.Kind(rawValue: rest[i]),
                      let wordEnd = rest[(i + 1)...].firstIndex(of: 0),
                      let lineEnd = rest[(wordEnd + 1)...].firstIndex(of: 0),
                      let word = text(rest[(i + 1)..<wordEnd]), let line = text(rest[(wordEnd + 1)..<lineEnd])
                else { return nil }
                items.append(ShellChoice(word: word, line: line, kind: kind))
                i = lineEnd + 1
            }
            guard (2...ShellChoices.most).contains(items.count) else { return nil }
            return ShellEvent(session: session, kind: .choices(ShellChoices(
                list: rest.bigEndianUInt32(at: 0), items: items, column: rest.bigEndianUInt16(at: 4), row: rest.bigEndianUInt16(at: 6))))
        }
    }
}

/// The line at a shell prompt, read from the screen: the cells the terminal tagged as typed input on the cursor's row.
public struct ShellLine: Sendable, Equatable {
    /// Counts prompts in the session, so a line is never matched with an older prompt's.
    public var prompt: UInt32
    /// What is typed so far, up to the end of the input (not only to the cursor).
    public var text: String
    /// The cursor is right after the last typed character, on a line that starts and ends on the cursor's row: the
    /// only place a suggestion shows.
    public var atEnd: Bool
    /// The cursor in the host's copy of the screen, in cells from the top-left of the active area. A window draws at
    /// it, not at its own cursor, which may not have the latest letters yet.
    public var column: UInt16
    public var row: UInt16

    public init(prompt: UInt32, text: String, atEnd: Bool, column: UInt16 = 0, row: UInt16 = 0) {
        self.prompt = prompt
        self.text = text
        self.atEnd = atEnd
        self.column = column
        self.row = row
    }
}

/// What zsh's completion offers on Tab (AC3): the list's number in its shell, and each choice in zsh's order.
public struct ShellChoices: Sendable, Equatable {
    /// More than this and zsh lists them itself.
    public static let most = 300
    /// Counts lists in the shell, so a pick from an older one does nothing.
    public var list: UInt32
    public var items: [ShellChoice]
    /// The cursor's cell when Tab was pressed, as in `ShellLine`: the list hangs from its line.
    public var column: UInt16
    public var row: UInt16

    public init(list: UInt32, items: [ShellChoice], column: UInt16 = 0, row: UInt16 = 0) {
        self.list = list
        self.items = items
        self.column = column
        self.row = row
    }
}

public struct ShellChoice: Sendable, Equatable {
    /// As zsh would put it in, quoted: `my\ dir`.
    public var word: String
    /// zsh's own line for it, as its list would show it ("checkout  -- switch branches"); empty when it has none.
    public var line: String
    public var kind: Kind

    public enum Kind: UInt8, Sendable {
        case other = 0x2d, file = 0x66, folder = 0x64   // "-", "f", "d", as the script sends them
    }

    public init(word: String, line: String, kind: Kind) {
        self.word = word
        self.line = line
        self.kind = kind
    }
}

/// App to host, version 10: put choice `index` (from 1; 0 runs zsh's own Tab) of Tab list `list` in at `session`'s
/// prompt (AC3). The host
/// types `bytes` only while that list's prompt still shows; the shell's script checks the list and the line again.
public struct ShellPickRequest: Codable, Equatable, Sendable {
    public var session: UUID
    public var list: UInt32
    public var index: Int

    public init(session: UUID, list: UInt32, index: Int) {
        self.session = session
        self.list = list
        self.index = index
    }

    /// What the host types: ESC [ 6973 ; <list> ; <index> ~, a key sequence only Coral's zsh script binds.
    public var bytes: [UInt8] { Array("\u{1b}[6973;\(list);\(index)~".utf8) }
}

/// The keys of a `ShellEvent.Kind.report`, as Coral's shell scripts send them.
public enum ShellReport {
    /// zsh, bash or fish.
    public static let shell = "shell"
    /// The shell's folder at this prompt.
    public static let folder = "d"
    /// The shell's history file, when it has one.
    public static let historyFile = "hist"
    /// The shell's own grey suggestions: `zsh-autosuggestions`, `fish` or `ble.sh`. Absent when there are none.
    public static let autosuggest = "as"
    /// The line editor's keymap: `vicmd` in vi command mode, `main` otherwise.
    public static let keymap = "km"
}
