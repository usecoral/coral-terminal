import Foundation
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// What Coral's shell integration tells the host for command suggestions (T1.9), in a private OSC of its own:
///
///     ESC ] 6973 ; <key> ; <kind> ; <field>=<value> ; … (BEL | ESC \)
///
/// `kind` is `c` (a command starts: `d` its folder, `t` its text), `f` (it finished: `x` its exit code), `r` (the
/// shell's setup at each prompt, `ShellReport` keys) or `t` (Tab's choices, AC3: `n` the list's number, `w` the words
/// and `s` their lines, each split by US (0x1f), and `k` one letter each, `ShellChoice.Kind`). Values are percent-encoded. `key` is the session's own
/// (`ShellKey.token`): the shell reads it from its environment and takes it out again, so no program it runs inherits
/// it. Anything a program prints can carry an OSC 133 mark or this OSC, so without the key a `cat` of a crafted file
/// could put a command into the history Coral suggests from; with it, only our scripts' reports count.
///
/// Pure, so the tests can feed it bytes in any split.
struct ShellReportScanner {
    static let number: [UInt8] = Array("6973".utf8)
    /// The longest report kept; a longer one is dropped whole.
    static let maxReport = 64 * 1024

    struct Report: Equatable {
        var key: String
        var kind: String
        var fields: [String: String]
    }

    private enum State {
        case text, escape, oscNumber, payload, payloadEscape
    }

    private var state = State.text
    private var digits: [UInt8] = []
    private var payload: [UInt8] = []
    private var tooLong = false

    /// Every complete report in `bytes`, in order. An unfinished one carries over to the next call.
    mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>) -> [Report] {
        var reports: [Report] = []
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            switch state {
            case .text:
                // Most output holds no ESC at all: jump to the next one.
                guard let base = bytes.baseAddress,
                      let found = memchr(base + i, 0x1b, n - i) else { return reports }
                i = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                state = .escape
            case .escape:
                if b == 0x5d {
                    state = .oscNumber
                    digits.removeAll(keepingCapacity: true)
                } else {
                    state = b == 0x1b ? .escape : .text
                }
            case .oscNumber:
                if b >= 0x30 && b <= 0x39 && digits.count < 8 {
                    digits.append(b)
                } else if b == 0x3b && digits == Self.number {
                    state = .payload
                    payload.removeAll(keepingCapacity: true)
                    tooLong = false
                } else {
                    // Someone else's OSC: its text can't hold anything of ours.
                    state = b == 0x1b ? .escape : .text
                }
            case .payload:
                if b == 0x07 {
                    finish(into: &reports)
                } else if b == 0x1b {
                    state = .payloadEscape
                } else if payload.count < Self.maxReport {
                    payload.append(b)
                } else {
                    tooLong = true
                }
            case .payloadEscape:
                if b == 0x5c {
                    finish(into: &reports)
                } else {
                    // An ESC that doesn't end it ends it unfinished; it may start the next sequence.
                    state = .escape
                    i -= 1
                }
            }
            i += 1
        }
        return reports
    }

    private mutating func finish(into reports: inout [Report]) {
        state = .text
        guard !tooLong, let report = Self.parse(payload) else { return }
        reports.append(report)
    }

    /// `<key>;<kind>;<field>=<value>;…`; nil when its key or kind doesn't read. A field whose value doesn't decode is
    /// left out, so a report can still be told apart from noise (a Tab list then falls back to zsh's own Tab).
    static func parse(_ payload: [UInt8]) -> Report? {
        let parts = payload.split(separator: 0x3b, omittingEmptySubsequences: false)
        guard parts.count >= 2, let key = String(bytes: parts[0], encoding: .utf8),
              let kind = String(bytes: parts[1], encoding: .utf8), !key.isEmpty, !kind.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for part in parts.dropFirst(2) where !part.isEmpty {
            guard let eq = part.firstIndex(of: 0x3d), let name = String(bytes: part[part.startIndex..<eq], encoding: .utf8),
                  let value = decode(part[(eq + 1)...]) else { continue }
            fields[name] = value
        }
        return Report(key: key, kind: kind, fields: fields)
    }

    /// Percent-decoding into UTF-8; nil for a broken escape or bytes that aren't UTF-8.
    static func decode(_ bytes: ArraySlice<UInt8>) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        while i < bytes.endIndex {
            let b = bytes[i]
            if b == 0x25 {
                guard i + 2 < bytes.endIndex, let hi = hex(bytes[i + 1]), let lo = hex(bytes[i + 2]) else { return nil }
                out.append(hi << 4 | lo)
                i += 3
            } else {
                out.append(b)
                i += 1
            }
        }
        return String(bytes: out, encoding: .utf8)
    }

    private static func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: b - 0x30
        case 0x41...0x46: b - 0x41 + 10
        case 0x61...0x66: b - 0x61 + 10
        default: nil
        }
    }
}

extension ShellReportScanner.Report {
    /// What the report says, or nil for one that doesn't read. Only the keys the app knows pass.
    var event: ShellEvent.Kind? {
        func fits(_ s: String) -> Bool { s.utf8.count <= ShellEvent.maxText }
        switch kind {
        case "c":
            guard let folder = fields["d"], let text = fields["t"], fits(folder), fits(text) else { return nil }
            return .command(folder: folder, text: text)
        case "f":
            guard let exit = fields["x"].flatMap({ Int32($0) }) else { return nil }
            return .finished(exit: exit)
        case "r":
            let known = [ShellReport.shell, ShellReport.folder, ShellReport.historyFile, ShellReport.autosuggest,
                         ShellReport.keymap]
            return .report(fields.filter { known.contains($0.key) && fits($0.value) })
        case "t":
            let separator: Character = "\u{1f}"
            guard let list = fields["n"].flatMap({ UInt32($0) }), let words = fields["w"], let lines = fields["s"],
                  let kinds = fields["k"] else { return nil }
            let w = words.split(separator: separator, omittingEmptySubsequences: false)
            let s = lines.split(separator: separator, omittingEmptySubsequences: false)
            let k = Array(kinds.utf8).map { ShellChoice.Kind(rawValue: $0) }
            guard (2...ShellChoices.most).contains(w.count), s.count == w.count, k.count == w.count,
                  w.allSatisfy({ !$0.isEmpty && fits(String($0)) }), s.allSatisfy({ fits(String($0)) }) else { return nil }
            var items: [ShellChoice] = []
            for i in w.indices {
                guard let kind = k[i] else { return nil }
                items.append(ShellChoice(word: String(w[i]), line: String(s[i]), kind: kind))
            }
            return .choices(ShellChoices(list: list, items: items))
        default:
            return nil
        }
    }
}
