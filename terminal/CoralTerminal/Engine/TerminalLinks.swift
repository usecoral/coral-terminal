import AppKit
import Observation

/// A link in a terminal's text (screen 11, MD5 and MD6): a file that exists, or a web address. A pasted image's
/// "[Image #N]" (T5.7) is one too, so it gets the same underline, card and right-click menu, and so is a "! command"
/// line the agent asked the person to run (AC1).
enum TerminalLink: Equatable, Sendable {
    case file(String)
    case web(URL)
    case image(PastedImage)
    case command(AskedCommand)
    /// A permission rule the agent asked the person to allow (AL2), in the reply `ask`.
    case rule(AllowRule, ask: String)
    /// A line the agent asked the person to put in a file (FE1).
    case fileAdd(FileAdd)
    /// A line of SQL in a reply (SQ1).
    case sql(String)

    /// What the hover card's head says: the path as written, the address's host, or "Image #1".
    var title: String {
        switch self {
        case .file(let path): path
        case .web(let url): url.host() ?? url.absoluteString
        case .image(let image): ImageWords.name(image)
        case .command(let command): command.typed
        case .rule(let rule, _): rule.text
        case .fileAdd(let add): add.file
        case .sql: "SQL"
        }
    }
}

/// Finding links in a row of terminal text, by column: the word under the pointer, cut at spaces, quotes and
/// brackets, then a web address (http or https only) or a file name that exists (`CodeFiles.fileNames` rules),
/// relative names in the shell's folder.
enum TerminalLinks {
    /// The word around `column` (a cell, counted from 0) and the columns it covers. One character per cell, which
    /// holds for paths and addresses; a wide character earlier in the row shifts what follows, and then nothing
    /// is found rather than the wrong thing.
    nonisolated static func word(in row: String, column: Int) -> (text: String, columns: Range<Int>)? {
        let chars = Array(row)
        guard column >= 0, column < chars.count, !isBreak(chars[column]) else { return nil }
        var start = column
        while start > 0, !isBreak(chars[start - 1]) { start -= 1 }
        var end = column + 1
        while end < chars.count, !isBreak(chars[end]) { end += 1 }
        // Punctuation that ends a sentence or wraps the word belongs to the prose, not the link.
        while end > start, ".,;:!?*_)]}>`'\"".contains(chars[end - 1]) { end -= 1 }
        while start < end, "*_([{<`'\"".contains(chars[start]) { start += 1 }
        guard start < end, (start..<end).contains(column) else { return nil }
        return (String(chars[start..<end]), start..<end)
    }

    /// Whether a character ends a word: spaces, quotes, brackets and the box lines agents draw around output.
    nonisolated static func isBreak(_ c: Character) -> Bool {
        c.isWhitespace || "\"'`()[]{}<>│┃|".contains(c)
    }

    /// The link a word names: a web address, or a file that exists (checked on disk), else nil. With `search`, a bare
    /// name that isn't in `folder` itself is looked for in the project (`FileFinder`, a single match only): agents
    /// print short names linked to the full path. Searching reads the disk: never on the main thread.
    nonisolated static func link(_ word: String, folder: String?, search: Bool = false) -> TerminalLink? {
        if word.hasPrefix("http://") || word.hasPrefix("https://") {
            guard let url = URL(string: word), url.host() != nil else { return nil }
            return .web(url)
        }
        if word.hasPrefix("file://"), let url = URL(string: word), url.isFileURL {
            return exists(url.path) ? .file(url.path) : nil
        }
        guard CodeFiles.fileNames(in: word).first == word else { return nil }
        guard folder != nil || word.hasPrefix("/") || word.hasPrefix("~/") else { return nil }
        let path = TextOpener.resolve(word, folder: folder)
        if path.hasPrefix("/"), exists(path) { return .file(path) }
        if search, let folder, let found = FileFinder.find(word, in: folder) { return .file(found) }
        return nil
    }

    private nonisolated static func exists(_ path: String) -> Bool {
        (try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Every link in a row, with the columns each covers (for the ⌘ underlines).
    nonisolated static func links(in row: String, folder: String?) -> [(link: TerminalLink, columns: Range<Int>)] {
        var out: [(TerminalLink, Range<Int>)] = []
        var column = 0
        let count = row.count
        while column < count {
            if let found = word(in: row, column: column) {
                if let link = link(found.text, folder: folder) { out.append((link, found.columns)) }
                column = max(found.columns.upperBound, column + 1)
            } else {
                column += 1
            }
        }
        return out
    }
}

/// A terminal's link under the pointer, and while ⌘ is down every link on screen (screen 11, MD5 and MD6). The
/// surface fills it; the pane draws the underlines and the hover card from it. Rects are in the surface's points,
/// top-left origin.
@MainActor
@Observable
final class LinkHover {
    struct Spot: Equatable {
        var link: TerminalLink
        var rect: CGRect
    }

    /// The link under the pointer: it underlines and the pointer becomes a hand at once.
    private(set) var hovered: Spot?
    /// The card shows a moment later, once the pointer rests on the link.
    private(set) var showsCard = false
    /// Every link on screen, while ⌘ is held.
    private(set) var all: [Spot] = []
    /// Every "[Image #N]" on screen that names a pasted image (T5.7): underlined in dots all the time, so it reads
    /// as something to point at (`ImageMarkWatch` keeps it).
    private(set) var marks: [Spot] = []
    /// Every "! command" line on screen that the agent's reply asked for (AC1): underlined in dots too
    /// (`AskedCommandWatch` keeps it).
    private(set) var commands: [Spot] = []
    /// Every rule line on screen that a reply asked to allow (AL2): underlined in dots too (`AskedCommandWatch`
    /// keeps it).
    private(set) var rules: [Spot] = []
    /// Every line on screen that a reply asked to add to a file (FE1): underlined in dots too.
    private(set) var adds: [Spot] = []
    /// Every line on screen of SQL a reply holds (SQ1): underlined in dots too.
    private(set) var sql: [Spot] = []
    /// The same SQL by block, for its border and buttons (SB1).
    private(set) var sqlBlocks: [SQLBlockSpot] = []
    /// Run on…'s menu, open: its SQL and place are the ones it opened with, whatever the screen does since.
    var sqlMenu: SQLBlockMenu?
    /// The commands Run typed into the agent, by text, and when (AC4): their lines say "✓ ran" and Run says "Run
    /// again".
    private(set) var ran: [String: Date] = [:]
    /// The pointer is over the card: the card stays even though it left the link.
    var overCard = false
    /// Where the card is, in the surface's points (top-left origin), so a pointer on its way to it, or on it,
    /// keeps it open. The terminal under the card still sees every move.
    @ObservationIgnored var cardRect: CGRect = .null

    /// Whether a point (top-left origin) is on the hovered link, on its card, or in the gap between them.
    func keeps(_ point: CGPoint) -> Bool {
        guard let hovered else { return false }
        let link = hovered.rect.insetBy(dx: 0, dy: -2)
        guard !cardRect.isNull else { return link.contains(point) }
        // One box around the link and its card: the way from one to the other stays inside it.
        return link.union(cardRect).insetBy(dx: -4, dy: -4).contains(point)
    }

    func set(_ spot: Spot?) {
        guard spot != hovered else { return }
        if spot == nil { cardRect = .null }
        showsCard = false
        hovered = spot
    }

    func revealCard(for spot: Spot) {
        guard hovered == spot, !showsCard else { return }
        showsCard = true
    }

    func setAll(_ spots: [Spot]) {
        guard spots != all else { return }
        all = spots
    }

    func setMarks(_ spots: [Spot]) {
        guard spots != marks else { return }
        marks = spots
    }

    func setCommands(_ spots: [Spot]) {
        guard spots != commands else { return }
        commands = spots
    }

    func setAdds(_ spots: [Spot]) {
        guard spots != adds else { return }
        adds = spots
    }

    func setSQL(_ blocks: [SQLBlockSpot]) {
        guard blocks != sqlBlocks else { return }
        sqlBlocks = blocks
        sql = blocks.flatMap { block in block.rows.map { Spot(link: .sql(block.sql), rect: $0) } }
    }

    func setRules(_ spots: [Spot]) {
        guard spots != rules else { return }
        rules = spots
    }

    func markRan(_ command: AskedCommand, at date: Date = Date()) {
        ran[command.text] = date
    }

    /// When Run typed this ask of the command, or nil: a Run of the same text before the reply asked again doesn't
    /// count.
    func ranAt(_ command: AskedCommand) -> Date? {
        guard let at = ran[command.text] else { return nil }
        if let asked = command.askedAt, at < asked { return nil }
        return at
    }
}
