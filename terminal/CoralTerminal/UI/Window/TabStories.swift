import CoralHistory
import Foundation
import NaturalLanguage
import Observation

/// About and Last for each agent tab (T4.4), read from the agent's own session file without a model
/// (`SessionStory`). A tab's story is read when the pointer comes to rest on its row, so the hover card has it by the
/// time it opens, and read again only when the file changed. Reads run off the main thread.
@MainActor
@Observable
final class TabStories {
    /// By tab id. A tab whose file isn't found yet has none.
    private(set) var stories: [String: SessionStory] = [:]
    /// The tab's agent, the session id it runs (reported by its hooks or started with) and its folder; nil for a shell,
    /// a sample tab, or an agent whose id isn't known yet. The window points it at its launches.
    @ObservationIgnored var locate: @MainActor (String) -> Target? = { _ in nil }

    struct Target: Equatable {
        var kind: AgentKind
        var id: String
        var folder: String?
        /// The agent is at work: a turn with no reply yet hasn't stopped.
        var working = false
    }

    private struct Seen: Equatable {
        var kind: AgentKind
        var id: String
        var path: String
        var modified: Date?
        var working: Bool
    }

    @ObservationIgnored private var seen: [String: Seen] = [:]
    /// Each tab's look for its file, kept while its session stays the same: a Claude Code file that isn't where its
    /// folder says is looked for in every project folder at most once per `LiveLookup.scanEvery`.
    @ObservationIgnored private var lookups: [String: LiveLookup] = [:]
    @ObservationIgnored private var reading: Set<String> = []
    @ObservationIgnored let files: SessionFiles
    /// The read, a seam for tests.
    @ObservationIgnored private let read: @Sendable (_ path: String, _ working: Bool) -> SessionStory?

    init(files: SessionFiles = SessionFiles(),
         read: @escaping @Sendable (String, Bool) -> SessionStory? = { SessionStory.read(transcriptAt: $0, working: $1) }) {
        self.files = files
        self.read = read
    }

    /// Reads the tab's story again if its file changed since the last read. A tab whose session or agent changed, or
    /// that has none now, loses the story it had, so the card never shows another conversation's words. Returns the
    /// read (tests wait on it; the card doesn't).
    @discardableResult
    func refresh(_ tabID: String) -> Task<Void, Never>? {
        guard let target = locate(tabID) else {
            forget(tabID)
            return nil
        }
        if let lookup = lookups[tabID], lookup.kind != target.kind || lookup.id != target.id || lookup.folder != target.folder {
            forget(tabID)
        }
        guard !reading.contains(tabID) else { return nil }
        reading.insert(tabID)
        let lookup = lookups[tabID] ?? LiveLookup(files: files, kind: target.kind, id: target.id, folder: target.folder,
                                                  allKinds: true)
        lookups[tabID] = lookup
        let read = read
        let known = seen[tabID]
        return Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { () -> (Seen, SessionStory?)? in
                guard let url = known.map({ URL(fileURLWithPath: $0.path) }) ?? lookup.find() else { return nil }
                let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                let now = Seen(kind: target.kind, id: target.id, path: url.path, modified: modified,
                               working: target.working)
                // Unchanged: nothing to read again.
                if let known, known == now { return (now, nil) }
                return (now, read(url.path, target.working))
            }.value
            guard let self else { return }
            self.reading.remove(tabID)
            // The tab moved on while the file was read: this story is the old session's.
            guard self.lookups[tabID] === lookup, let (now, story) = found else { return }
            self.seen[tabID] = now
            if let story, self.stories[tabID] != story { self.stories[tabID] = story }
        }
    }

    /// The tab's session file, looked for as its story's is, off the main thread. Nil for a tab with none (yet).
    func sessionPath(_ tabID: String) async -> String? {
        guard let target = locate(tabID) else { return nil }
        if let known = seen[tabID], known.kind == target.kind, known.id == target.id { return known.path }
        let lookup = lookups[tabID].flatMap {
            $0.kind == target.kind && $0.id == target.id && $0.folder == target.folder ? $0 : nil
        } ?? LiveLookup(files: files, kind: target.kind, id: target.id, folder: target.folder, allKinds: true)
        // Kept, so its scan of every folder stays at most once per `LiveLookup.scanEvery`.
        if lookups[tabID] !== lookup {
            forget(tabID)
            lookups[tabID] = lookup
        }
        return await Task.detached(priority: .utility) { lookup.find()?.path }.value
    }

    /// The tab closed, or its session changed: its story goes.
    func forget(_ tabID: String) {
        stories[tabID] = nil
        seen[tabID] = nil
        lookups[tabID] = nil
    }
}

/// The words About and Last show in (T4.4): the hover card (screen 2) and Restore agents (screen 7).
enum StoryWords {
    /// The hover card's title: the tab's own name, or what the session is about while the tab still has the name it
    /// was opened with.
    static func title(_ tab: TabItem, story: SessionStory?) -> String {
        guard let about = story?.about, tab.title == TabNames.newSession || tab.title.isEmpty else { return tab.title }
        return about
    }

    /// The hover card's story line. "Where it stopped, yesterday 18:40: the badge renders on web. Waiting for you."
    /// With nothing read for the tab, the sample's words (a sample row, a shell).
    static func hover(_ tab: TabItem, story: SessionStory?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard tab.isAgent, let story, story.last != nil || story.about != nil else {
            var text = "Where it stopped, \(tab.lastSeen): \(tab.last)"
            if let next = tab.next { text += " Next: \(next)." }
            return text
        }
        let state = stateLine(tab.status)
        guard let last = story.last else { return state ?? "Nothing said yet." }
        let when = story.lastAt.map { " " + self.when($0, now: now, calendar: calendar) } ?? ""
        return ["Where it stopped,\(when): \(lowercasedLead(last))", state].compactMap { $0 }.joined(separator: " ")
    }

    /// Restore's Last: the sentence plus the state. "asked to run rm -rf src/, still waiting for you",
    /// "badge done, 9 min before the restart". `endedAt`: when a done agent finished; `restartAt`: when the Mac
    /// went down.
    static func restoreLast(_ story: SessionStory?, status: AgentStatus, endedAt: Date?, restartAt: Date?) -> String? {
        let sentence = story?.last.map { trimmedEnd(lowercasedLead($0)) }
        let state: String? = switch status {
        case .needsYou: "still waiting for you"
        case .working: restartAt == nil ? "still working" : "cut off by the restart"
        case .done:
            if let endedAt, let restartAt, restartAt > endedAt {
                "done \(gap(restartAt.timeIntervalSince(endedAt))) before the restart"
            } else {
                "done"
            }
        case .idle: nil
        }
        let parts = [sentence, state].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ") + "."
    }

    /// "Waiting for you." for an agent that needs you, "Working now." for one at work.
    static func stateLine(_ status: AgentStatus) -> String? {
        switch status {
        case .needsYou: "Waiting for you."
        case .working: "Working now."
        case .done, .idle: nil
        }
    }

    /// "just now", "today 9:38", "yesterday 18:40", "Monday 16:05" within the week, else "12 Nov".
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "just now" }
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar,
                                                   timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday \(time)"
        }
        if now.timeIntervalSince(date) < 6 * 86_400, date < now {
            let day = date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
            return "\(day) \(time)"
        }
        return date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated))
    }

    /// "9 min", "2 h", "3 days" between a done agent's end and the restart.
    static func gap(_ seconds: TimeInterval) -> String {
        let minutes = max(Int(seconds / 60), 1)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h" }
        let days = hours / 24
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// The sentence as the middle of a line: its first letter lowercased unless the first word is "I" or one of its
    /// contractions ("I'll"), has a capital inside or a dot ("README", "iOS", "Package.swift"), or is a name ("Claude
    /// fixed it").
    static func lowercasedLead(_ text: String) -> String {
        guard let first = text.first, first.isUppercase else { return text }
        let word = text.prefix { !$0.isWhitespace && $0 != "," && $0 != ":" }
        if word == "I" || word.hasPrefix("I'") || word.hasPrefix("I\u{2019}") || word.dropFirst().contains(where: \.isUppercase)
            || word.contains(where: { "./_".contains($0) }) || isName(String(word), in: text) {
            return text
        }
        return first.lowercased() + text.dropFirst()
    }

    /// Whether `word`, starting `text`, is a person's, place's or organization's name.
    private static func isName(_ word: String, in text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let (tag, range) = tagger.tag(at: text.startIndex, unit: .word, scheme: .nameType)
        return range.upperBound <= text.endIndex && text[range] == word
            && [.personalName, .placeName, .organizationName].contains(tag)
    }

    /// Without its closing ".", so a state can follow it after a comma.
    static func trimmedEnd(_ text: String) -> String {
        text.hasSuffix(".") && !text.hasSuffix("...") ? String(text.dropLast()) : text
    }
}
