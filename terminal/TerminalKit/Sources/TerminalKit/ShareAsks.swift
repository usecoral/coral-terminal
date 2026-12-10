import Foundation

/// P8.2, version 14: an agent Coral didn't start asks to share one of the person's mods, layouts or themes
/// (`coral-terminal mods share NAME`). The face sends it to the host, which fills in `id` and `asker` itself (never
/// trusting the face's) and passes it to the window. The window puts the share together and checks it on its own and
/// shows its sheet; only the person's Share pushes. The answer comes back as `ShareReply`.
public struct ShareRequest: Codable, Sendable, Equatable {
    public var id: UUID
    /// What `mods share` takes: a mod as `pr-board`, a layout as `layouts/quiet`, a theme as `themes/dusk`.
    public var thing: String
    /// Who asks, in words the sheet shows ("Claude Code in Ghostty"). Set by the host from the asking process; nil
    /// when it can't tell.
    public var asker: String?

    public init(id: UUID = UUID(), thing: String, asker: String? = nil) {
        self.id = id
        self.thing = thing
        self.asker = asker
    }

    /// The longest `thing` sent: a kind folder and a mod id are far shorter.
    public static let maxThing = 128

    /// A name that can only be a mod id, `layouts/<id>` or `themes/<id>`: letters, digits, `.`, `_`, `-`, one kind
    /// folder at most, never `.` or `..`. The window checks it again against what the person has.
    public var isWellFormed: Bool {
        guard !thing.isEmpty, thing.utf8.count <= Self.maxThing else { return false }
        var name = Substring(thing)
        for kind in ["layouts/", "themes/"] where name.hasPrefix(kind) {
            name = name.dropFirst(kind.count)
            break
        }
        guard let first = name.first, first != ".", first != "-" else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }
}

/// The answer to a `ShareRequest`: window to host, then host to face. The host also sends the window `withdrawn` when
/// the face left or waited too long, so its sheet closes.
public struct ShareReply: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// Pushed; `detail` is the repo's URL.
        case shared
        /// The person closed the sheet.
        case declined
        /// The check or the key scan found something; `detail` says what, a line each.
        case cantShare
        /// It went wrong on the way (gh, the push); `detail` says how.
        case failed
        /// No one answered in `ShareRequest` wait time.
        case noAnswer
        /// Another share is being asked already.
        case busy
        /// No Coral window is open to ask in.
        case noWindow
        /// Host to window: the asker is gone, close the sheet.
        case withdrawn
    }

    public var id: UUID
    public var outcome: Outcome
    public var detail: String?

    /// The longest `detail` kept: a summary of what to fix, never a whole file.
    public static let maxDetail = 4096

    public init(id: UUID, outcome: Outcome, detail: String? = nil) {
        self.id = id
        self.outcome = outcome
        self.detail = detail.map { String($0.prefix(Self.maxDetail)) }
    }
}

public extension ShareRequest {
    /// How long a face waits for the person, after which it hears `noAnswer` (decided 2026-11-19: 10 minutes).
    static let wait: TimeInterval = 600
}
