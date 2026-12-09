import Foundation

/// The Program Status Protocol (OSC 7501, superlogical.com/rex/docs/build/program-status, revision 0.4), as T3.3 reads
/// it: a program tells its terminal it is idle, working, done, blocked or failed.
///
///     ESC ] 7501 ; state=working:app=claude-code (BEL | ESC \)     a report
///     ESC ] 7501 ; ? (BEL | ESC \)                                  feature detection
///
/// Codex sends reports unasked; Claude Code sends them only once the terminal answered its `?` (probe, 2026-11-14,
/// `terminal/spikes/osc-status`). Everything here is untrusted: any program in a tab can print it. A report that breaks
/// a limit or doesn't decode is dropped whole, as the spec says, before anything reads it.
///
/// Pure, so the tests can feed it bytes in any split.
struct ProgramStatusScanner {
    static let number: [UInt8] = Array("7501".utf8)
    /// The whole sequence, OSC through ST, is at most 4096 bytes: the body at most that less `ESC ] 7501 ;` and ST.
    static let maxBody = 4096 - 7 - 2

    enum Found: Equatable {
        /// `OSC 7501 ; ?`: the program asks whether this terminal reads reports.
        case query
        case report(ProgramStatus)
    }

    private enum State {
        case text, escape, oscNumber, payload, payloadEscape
    }

    private var state = State.text
    private var digits: [UInt8] = []
    private var payload: [UInt8] = []
    private var tooLong = false

    /// Every complete query and readable report in `bytes`, in order. An unfinished one carries over to the next call.
    mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>) -> [Found] {
        var found: [Found] = []
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            switch state {
            case .text:
                // Most output holds no ESC at all: jump to the next one.
                guard let base = bytes.baseAddress,
                      let next = memchr(base + i, 0x1b, n - i) else { return found }
                i = base.distance(to: next.assumingMemoryBound(to: UInt8.self))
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
                    state = b == 0x1b ? .escape : .text
                }
            case .payload:
                if b == 0x07 {
                    finish(into: &found)
                } else if b == 0x1b {
                    state = .payloadEscape
                } else if payload.count < Self.maxBody {
                    payload.append(b)
                } else {
                    tooLong = true
                }
            case .payloadEscape:
                if b == 0x5c {
                    finish(into: &found)
                } else {
                    // An ESC that doesn't end it ends it unfinished; it may start the next sequence.
                    state = .escape
                    i -= 1
                }
            }
            i += 1
        }
        return found
    }

    private mutating func finish(into found: inout [Found]) {
        state = .text
        guard !tooLong else { return }
        if payload == [0x3f] { return found.append(.query) }
        if let report = ProgramStatus(payload) { found.append(.report(report)) }
    }
}

/// One OSC 7501 report, checked whole. Only what T3.3 uses is kept: the state, the record's id and the program.
struct ProgramStatus: Equatable {
    enum State: String {
        case idle, working, done, blocked, error, clear
    }

    var state: State
    /// The record: nil for the root record, the program's own state. Child records are a program's workers.
    var id: String?
    /// The program's stable name (`claude-code`, `codex`), nil when it gave none.
    var app: String?

    /// The answer a terminal that reads reports gives to `?`. It holds nothing from any report.
    static let answer: [UInt8] = Array("\u{1b}]7501;?\u{1b}\\".utf8)

    /// Every limit is checked before anything is kept: a report that breaks one, or whose base64 doesn't decode to
    /// one line, is nil. Malformed pairs are skipped; unknown keys are ignored; a repeated key's last value wins.
    init?(_ body: [UInt8]) {
        guard body.count <= ProgramStatusScanner.maxBody else { return nil }
        var pairs: [String: String] = [:]
        for raw in body.split(separator: 0x3a, omittingEmptySubsequences: true) {
            guard let eq = raw.firstIndex(of: 0x3d) else { continue }
            let key = Self.trimmed(raw[raw.startIndex..<eq])
            let value = Self.trimmed(raw[(eq + 1)...])
            guard !key.isEmpty, key.count <= 16, key.allSatisfy({ $0 >= 0x61 && $0 <= 0x7a }),
                  value.allSatisfy(Self.isValueByte) else { continue }
            pairs[String(decoding: key, as: UTF8.self)] = String(decoding: value, as: UTF8.self)
        }
        guard let word = pairs["state"], let state = State(rawValue: word) else { return nil }
        if let msg = pairs["msg"], !Self.isLine(msg, encoded: 2732, decoded: 2048) { return nil }
        if let title = pairs["title"], !Self.isLine(title, encoded: 256, decoded: 192) { return nil }
        if let app = pairs["app"], app.utf8.count > 32 { return nil }
        if let id = pairs["id"] {
            // A malformed id is ignored whole: falling back to the root would let it overwrite the root.
            guard Self.isID(id) else { return nil }
            self.id = id
        }
        self.state = state
        self.app = pairs["app"].flatMap { Self.isName($0) ? $0 : nil }
    }

    init(state: State, id: String? = nil, app: String? = nil) {
        self.state = state
        self.id = id
        self.app = app
    }

    private static func trimmed(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var s = bytes
        while let f = s.first, f == 0x20 || f == 0x09 { s = s.dropFirst() }
        while let l = s.last, l == 0x20 || l == 0x09 { s = s.dropLast() }
        return s
    }

    /// `[A-Za-z0-9_.,+/=-]`
    private static func isValueByte(_ b: UInt8) -> Bool {
        switch b {
        case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x5f, 0x2e, 0x2c, 0x2b, 0x2f, 0x3d, 0x2d: true
        default: false
        }
    }

    /// `[A-Za-z0-9_.+-]`, the characters of an `app` and of an id's segment.
    private static func isNameByte(_ b: UInt8) -> Bool {
        switch b {
        case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x5f, 0x2e, 0x2b, 0x2d: true
        default: false
        }
    }

    private static func isName(_ s: String) -> Bool {
        (1...32).contains(s.utf8.count) && s.utf8.allSatisfy(isNameByte)
    }

    /// `segment ("/" segment)*`, 128 bytes at most, 8 segments of 1 to 32.
    private static func isID(_ s: String) -> Bool {
        guard s.utf8.count <= 128 else { return false }
        let segments = s.split(separator: "/", omittingEmptySubsequences: false)
        return segments.count <= 8 && segments.allSatisfy { (1...32).contains($0.utf8.count) && $0.utf8.allSatisfy(isNameByte) }
    }

    /// Standard base64 (padding optional) of UTF-8 text with no control character, within both sizes.
    private static func isLine(_ value: String, encoded: Int, decoded: Int) -> Bool {
        guard value.utf8.count <= encoded else { return false }
        var padded = value
        while padded.utf8.count % 4 != 0 { padded += "=" }
        guard let data = Data(base64Encoded: padded), data.count <= decoded,
              let text = String(data: data, encoding: .utf8) else { return false }
        return !text.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7f || (0x80...0x9f).contains($0.value)
        }
    }
}
