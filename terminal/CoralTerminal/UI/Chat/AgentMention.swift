import AppKit
import SwiftUI

/// T5.24 (Figma AM1 to AM5): another agent named in a message, `@c7 (Fix flaky auth test)`. The words are plain text,
/// so drafts, the queue and undo keep them; the message box draws them as a chip (`ComposerAgentChips`).
///
/// A mention is also a permission (`MentionGrants`), so the text alone is never enough: only one the person picked in
/// the `@` menu, or pasted from Coral's own Copy mention, is kept here as an `AgentMention`.
struct AgentMention: Equatable, Sendable, Identifiable {
    /// The tab it names.
    let tab: String
    /// The host's short id for that tab's session ("c7"), what the agent's tools take.
    let alias: String
    let title: String
    /// The agent there when the person picked or copied it (`MentionGrants.current`): another one since, and it allows
    /// nothing.
    let run: String?

    var id: String { token }

    init(tab: String, alias: String, title: String, run: String?) {
        self.tab = tab
        self.alias = alias
        self.title = Self.cleanTitle(title)
        self.run = run
    }

    /// What is in the message.
    var token: String { "@\(alias) (\(title))" }
    /// The part before the title, which the chip draws the agent's mark over.
    var prefixLength: Int { ("@\(alias) (" as NSString).length }

    /// One clean line with no bracket of its own: a title can come from a program.
    /// Twice, as a bracket taken out leaves two spaces: a title already clean stays as it is.
    static func cleanTitle(_ title: String) -> String { AgentSendText.quotedName(AgentSendText.quotedName(title)) }

    /// `mentions` as they stand in `text`, in order: the whole token, after a space or at the start.
    static func found(in text: String, _ mentions: [AgentMention]) -> [(range: NSRange, mention: AgentMention)] {
        let ns = text as NSString
        var out: [(range: NSRange, mention: AgentMention)] = []
        for mention in mentions {
            var from = 0
            while from < ns.length {
                let range = ns.range(of: mention.token, options: .literal, range: NSRange(location: from, length: ns.length - from))
                guard range.location != NSNotFound else { break }
                from = NSMaxRange(range)
                let clear = range.location == 0 || CharacterSet.whitespacesAndNewlines
                    .contains(UnicodeScalar(ns.character(at: range.location - 1)) ?? "x")
                if clear, !out.contains(where: { $0.range == range }) { out.append((range, mention)) }
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// The mentions `text` still holds, one per tab, in order.
    static func used(in text: String, _ mentions: [AgentMention]) -> [AgentMention] {
        var tabs = Set<String>()
        return found(in: text, mentions).map(\.mention).filter { tabs.insert($0.tab).inserted }
    }

    // MARK: Coral's note

    private static let noteOpen = "\n\n[Coral: "
    private static let noteClose = " The message goes in when that agent next stops.]"

    /// What Coral adds after the person's words, so any agent knows what the mention lets it do and how.
    static func note(_ mentions: [AgentMention]) -> String { note(aliases: mentions.map(\.alias)) }

    private static func note(aliases: [String]) -> String {
        guard let first = aliases.first else { return "" }
        let names = aliases.map { "@\($0)" }.joined(separator: ", ")
        return noteOpen
            + (aliases.count == 1 ? "\(names) is another agent's tab. You may send it one message"
                : "\(names) are other agents' tabs. You may send each one message")
            + ", when the person's words above call for it: send_to_agent with agent_id \(first), or in your shell "
            + "`coral-terminal send \(first) \"TEXT\"`." + noteClose
    }

    /// `text` without Coral's note at its end: what the person wrote, as Chat shows it and the box gets it back. Only a
    /// note that is Coral's word for word goes, so nothing else can hide behind one.
    static func withoutNote(_ text: String) -> String {
        guard text.hasSuffix(noteClose), let open = text.range(of: noteOpen + "@", options: .backwards) else { return text }
        // "@c7, @c9 are …": the names before the first verb.
        let names = text[text.index(before: open.upperBound)...]
        let end = names.range(of: " is another")?.lowerBound ?? names.range(of: " are other")?.lowerBound ?? names.startIndex
        let aliases = names[..<end].matches(of: /@(c[1-9][0-9]{0,10})/).map { String($0.output.1) }
        guard text[open.lowerBound...] == note(aliases: aliases) else { return text }
        return String(text[..<open.lowerBound])
    }

    /// A sent message for its bubble: each mention as "@Fix flaky auth test", the title a little bolder.
    @MainActor static func shown(_ text: String) -> AttributedString {
        let ns = text as NSString
        var out = AttributedString()
        var from = 0
        let layout = TextDirection.layout(text)
        for (range, title) in shownRanges(text) {
            out += AttributedString(TextDirection.shown(ns.substring(with: NSRange(location: from, length: range.location - from)), in: layout))
            var name = AttributedString("@" + title)
            name.font = TypeScale.prompt.weight(.semibold)
            out += name
            from = NSMaxRange(range)
        }
        return out + AttributedString(TextDirection.shown(ns.substring(from: from), in: layout))
    }

    private static let tokenShape = try! NSRegularExpression(pattern: #"(?<![^\s])@c[1-9][0-9]{0,10} \(([^()\n]{1,60})\)"#)

    /// The ranges of the mentions in a sent message and the title in each, for its bubble.
    static func shownRanges(_ text: String) -> [(range: NSRange, title: String)] {
        let ns = text as NSString
        return tokenShape.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ($0.range, ns.substring(with: $0.range(at: 1))) }
    }
}

/// Copy mention (Figma AM's last note): the readable text for anywhere, and in Coral's memory which tab it is. Only Coral's
/// own copy makes a mention on paste; the same words from a web page, a file or another program stay words.
enum MentionPasteboard {
    /// What Coral copied and the board's count right after. The board holds only the words: any program can write any
    /// type there, so only Coral's own memory says a paste is the person's copy.
    @MainActor private static var copied: (board: NSPasteboard.Name, count: Int, mention: AgentMention)?

    @MainActor static func write(_ mention: AgentMention, to board: NSPasteboard = .general) {
        board.clearContents()
        board.setString(mention.token, forType: .string)
        copied = (board.name, board.changeCount, mention)
    }

    /// The mention Coral copied, while nothing else has been copied since.
    @MainActor static func read(_ board: NSPasteboard = .general) -> AgentMention? {
        guard let copied, copied.board == board.name, copied.count == board.changeCount,
              board.string(forType: .string) == copied.mention.token else { return nil }
        return copied.mention
    }
}

/// The host's short ids by session, read from it through the bundled `coral-terminal state --ids`. The host hands them
/// out and keeps them, and answers only while Agents can start agents is on.
@MainActor
final class MentionAliases {
    static let shared = MentionAliases()

    private(set) var bySession: [UUID: String] = [:]
    /// Reads the host's list (tests give their own).
    var read: @Sendable () async -> String? = { await MentionAliases.ask() }
    private var reading: Task<Void, Never>?

    func alias(_ session: UUID?) -> String? { session.flatMap { bySession[$0] } }

    /// Reads the list again; one read at a time.
    func refresh() async {
        if let reading { return await reading.value }
        let task = Task { @MainActor in
            if let text = await read() { bySession = Self.parse(text) }
        }
        reading = task
        await task.value
        reading = nil
    }

    /// "c7 7E1F…" lines.
    nonisolated static func parse(_ text: String) -> [UUID: String] {
        var out: [UUID: String] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ")
            guard words.count == 2, words[0].wholeMatch(of: /c[1-9][0-9]{0,10}/) != nil,
                  let id = UUID(uuidString: String(words[1])) else { continue }
            out[id] = String(words[0])
        }
        return out
    }

    nonisolated private static func ask() async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            let process = Process(), out = Pipe()
            process.executableURL = AgentHooks.default.faceBinary
            process.arguments = ["state", "--ids"]
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + 5)
            timer.setEventHandler { if process.isRunning { process.terminate() } }
            timer.resume()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }.value
    }
}
