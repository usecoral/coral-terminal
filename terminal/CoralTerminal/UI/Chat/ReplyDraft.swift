import CoralKit
import CryptoKit
import Foundation
import Observation
import TerminalKit

/// Text an agent wrote for the person to paste elsewhere (Figma CC1 to CC6): the body of an `email` or `message`
/// fence (`FaceDraft.guide`), apart from its header lines.
struct ReplyDraft: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case email, message }
    enum Field: String, CaseIterable, Sendable {
        case to, cc, subject

        /// The row's label, in Hebrew over a Hebrew email.
        func label(hebrew: Bool) -> String {
            switch self {
            case .to: hebrew ? "אל" : "To"
            case .cc: hebrew ? "עותק" : "Cc"
            case .subject: hebrew ? "נושא" : "Subject"
            }
        }

        var spoken: String {
            switch self {
            case .to: "address"
            case .cc: "copied address"
            case .subject: "subject"
            }
        }
    }

    var kind: Kind
    /// Emails only; nil for a header the agent didn't write.
    var to: String?
    var cc: String?
    var subject: String?
    var body: String

    init(kind: Kind, to: String? = nil, cc: String? = nil, subject: String? = nil, body: String) {
        self.kind = kind
        self.to = to
        self.cc = cc
        self.subject = subject
        self.body = body
    }

    /// The fence's text as a draft; nil when its words aren't a card's, or nothing is in it.
    init?(_ text: String, info: String?) {
        let word = (info ?? "").split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        guard FaceDraft.kinds.contains(word), let kind = Kind(rawValue: word) else { return nil }
        var lines = Self.clean(text)
            .split(separator: "\n", omittingEmptySubsequences: false)[...]
        self.init(kind: kind, body: "")
        if kind == .email {
            // Headers only from the top, each once: a "To: …" further down is the email's own text.
            while let line = lines.first, let colon = line.firstIndex(of: ":"),
                  let field = Field(rawValue: line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()),
                  self[field] == nil {
                self[field] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                lines.removeFirst()
            }
        }
        body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        guard !body.isEmpty || subject?.isEmpty == false else { return nil }
    }

    /// `text` with nothing in it a person can't see: what the card shows is what Copy, Mail and the agent get. Every
    /// line break is "\n"; controls, direction overrides, tag characters and other hidden ones go. The joiners and
    /// variation selectors that Persian and emoji need stay, one at a time, so a run of them can't carry a message.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var last: Unicode.Scalar?
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n")
        for scalar in unified.unicodeScalars {
            switch scalar.value {
            case 0x0D, 0x2028, 0x2029:
                out.append("\n")
                last = "\n"
                continue
            case 0x200C, 0x200D:
                guard let last, last.value != 0x200C, last.value != 0x200D, !last.properties.isWhitespace else { continue }
            case 0xFE0E, 0xFE0F:
                guard let last, !AgentSendText.isHidden(last), !last.properties.isWhitespace else { continue }
            default:
                if AgentSendText.isControl(scalar) || AgentSendText.isHidden(scalar) { continue }
            }
            out.append(scalar)
            last = scalar
        }
        return String(out)
    }

    subscript(field: Field) -> String? {
        get {
            switch field {
            case .to: to
            case .cc: cc
            case .subject: subject
            }
        }
        set {
            switch field {
            case .to: to = newValue
            case .cc: cc = newValue
            case .subject: subject = newValue
            }
        }
    }

    /// The headers the card shows: the ones the agent wrote.
    var fields: [Field] { Field.allCases.filter { self[$0] != nil } }

    var name: String { kind == .email ? "Email" : "Message" }

    /// The words that say which way the card reads: the body's, else the subject's.
    var isRightToLeft: Bool { TextDirection.isRightToLeft(body.isEmpty ? subject ?? "" : body) }
    var isHebrew: Bool {
        isRightToLeft && (body + (subject ?? "")).unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
    }

    /// As the agent would write it: its headers, an empty line, the body.
    var text: String {
        let head = fields.map { "\($0.label(hebrew: false)): \(self[$0] ?? "")" }
        return head.isEmpty ? body : (head + ["", body]).joined(separator: "\n")
    }

    /// What the next message says about the person's version, in a fence longer than any inside it.
    var forAgent: String {
        let text = Self.clean(text)
        var longest = 0, run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let ticks = String(repeating: "`", count: max(3, longest + 1))
        return "I edited the \(kind.rawValue) you wrote. My version:\n\(ticks)\(kind.rawValue)\n\(text)\n\(ticks)"
    }

    /// A `mailto:` link that opens a draft in the person's mail app; nil for a message. Every character that could
    /// add a field of its own (`?`, `&`, a line break) is encoded, so the agent's words fill only the four fields.
    var mailLink: URL? {
        guard kind == .email else { return nil }
        func encoded(_ text: String, also: String = "") -> String {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~" + also)
            return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        func addresses(_ text: String?) -> String {
            (text ?? "").split(separator: ",").map(Self.address)
                // An address with a space, a line break or a character no one sees in it isn't one.
                .filter { $0.contains("@") && !$0.contains(where: \.isWhitespace) && Self.clean($0) == $0 }
                .map { encoded($0, also: "@") }.joined(separator: ",")
        }
        var query: [String] = []
        let copies = addresses(cc)
        if !copies.isEmpty { query.append("cc=" + copies) }
        if let subject, !subject.isEmpty { query.append("subject=" + encoded(subject)) }
        if !body.isEmpty { query.append("body=" + encoded(body.replacingOccurrences(of: "\n", with: "\r\n"))) }
        return URL(string: "mailto:" + addresses(to) + (query.isEmpty ? "" : "?" + query.joined(separator: "&")))
    }

    /// "Dwight <dwight@example.com>" → "dwight@example.com".
    private static func address(_ text: Substring) -> String {
        if let open = text.lastIndex(of: "<"), let close = text[open...].firstIndex(of: ">") {
            return text[text.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

/// The person's own versions of the drafts in their chats (Figma CC5, CC6), kept across restarts in Coral
/// Terminal's own folder (`draft-edits.json`, 0600). The agent's session file is never touched, so the agent knows
/// only what it wrote until a message carries the edit (`forNextMessage`).
@MainActor
@Observable
final class DraftEdits {
    static let shared = DraftEdits()

    /// At most this many are kept, the newest.
    static let maxKept = 200

    struct Edit: Codable, Equatable {
        /// The chat's session file: a new conversation in the tab has its own.
        var session: String
        var current: ReplyDraft
        /// The version the agent knows: its own, or the last one a message carried.
        var known: ReplyDraft
        /// The person took it off the next message (the chip's ×).
        var held = false
        var at: Date
    }

    /// An edit not touched for this long is dropped when Coral Terminal starts.
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    private(set) var edits: [String: Edit] = [:]
    /// The versions in a message on its way in: they wait no more, and the agent knows them once it lands.
    private var riding: [String: ReplyDraft] = [:]
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(fileURL: URL? = DraftEdits.defaultURL, now: Date = Date()) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: Edit].self, from: data) {
            edits = saved.filter { now.timeIntervalSince($0.value.at) < Self.keptFor }
        }
    }

    nonisolated static var defaultURL: URL? {
        AgentGuard.appSupportFolder.appendingPathComponent("draft-edits.json")
    }

    /// One draft of one chat: where it is (`place`: its reply and its block there) and what the agent wrote. The same
    /// words written again later are a card of their own.
    nonisolated static func key(_ original: ReplyDraft, session: String, place: String = "") -> String {
        let digest = SHA256.hash(data: Data((session + "\n" + place + "\n" + original.kind.rawValue + "\n" + original.text).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func current(_ original: ReplyDraft, session: String, place: String = "") -> ReplyDraft {
        edits[Self.key(original, session: session, place: place)]?.current ?? original
    }

    /// The card now says `draft`. Back to what the agent wrote, and the agent never heard otherwise: nothing to keep.
    func set(_ draft: ReplyDraft, for original: ReplyDraft, session: String, place: String = "", now: Date = Date()) {
        let key = Self.key(original, session: session, place: place)
        var edit = edits[key] ?? Edit(session: session, current: original, known: original, at: now)
        guard edit.current != draft else { return }
        edit.current = draft
        edit.held = false
        edit.at = now
        edits[key] = draft == original && edit.known == original && riding[key] == nil ? nil : edit
        if edits.count > Self.maxKept {
            for (key, _) in edits.sorted(by: { $0.value.at > $1.value.at }).dropFirst(Self.maxKept) { edits[key] = nil }
        }
        saveSoon()
    }

    // MARK: The next message

    struct Waiting: Equatable, Identifiable {
        let id: String
        let draft: ReplyDraft
    }

    /// The chat's versions the agent doesn't have, oldest first.
    func forNextMessage(in session: String?) -> [Waiting] {
        // Read first, so a message box drawn before its chat's file is known still hears of the first edit.
        let edits = edits, riding = riding
        guard let session else { return [] }
        return edits.filter { $0.value.session == session && !$0.value.held && $0.value.current != (riding[$0.key] ?? $0.value.known) }
            .sorted { $0.value.at < $1.value.at }.map { Waiting(id: $0.key, draft: $0.value.current) }
    }

    /// The chip's ×: this version stays off the next message, until it is edited again.
    func hold(_ key: String) {
        edits[key]?.held = true
        save()
    }

    /// These are in a message on its way to the agent.
    func ride(_ drafts: [Waiting]) {
        for waiting in drafts { riding[waiting.id] = waiting.draft }
    }

    /// That message is over. `landed`: the agent knows them now. Otherwise they wait for the next one.
    func rideEnded(_ drafts: [Waiting], landed: Bool) {
        guard !drafts.isEmpty else { return }
        for waiting in drafts {
            if riding[waiting.id] == waiting.draft { riding[waiting.id] = nil }
            if landed { edits[waiting.id]?.known = waiting.draft }
        }
        if landed { save() }
    }

    /// `typed` with the edits in front. An edit rides along with the person's own words and never goes on its own,
    /// and a command (`/clear`, `!ls`) must stay the message's first word.
    nonisolated static func carries(_ typed: String) -> Bool {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return !words.isEmpty && !words.hasPrefix("/") && !words.hasPrefix("!")
    }

    // MARK: The file

    /// Half a second after the last key.
    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        saving?.cancel()
        saving = nil
        guard let fileURL, let data = try? JSONEncoder().encode(edits) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
