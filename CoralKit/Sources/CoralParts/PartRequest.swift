import Foundation

/// The one message every way in ends as (plan P3.3, docs/36 §13.2, Figma W1 to W7): the person's words, what they
/// pointed at, and where the guide is, typed into an agent's tab. It is one line, so it reads the same typed into a
/// terminal as sent through Chat.
///
/// The words are the person's. Everything else here is Coral's or checked: a Part's name is written by whoever made
/// the Part, so it goes in cut to plain letters (`plainName`) and can't carry a sentence of its own to the agent.
public enum PartRequest {
    public enum Target: Equatable, Sendable {
        /// Something that exists: its folder's name and the name it shows.
        case part(id: String, name: String)
        /// Nothing pointed at: something new.
        case new
    }

    /// What the pane's Fix button asks for, by what went wrong.
    public enum Trouble: Equatable, Sendable {
        /// The newest edit was refused; the last good one shows.
        case edit
        /// Coral stopped it; its last view shows.
        case stopped
        /// Nothing of it ever loaded.
        case neverLoaded
    }

    /// What a message says once it is taken apart again, for the chat's own line (`shown`).
    public struct Shown: Equatable, Sendable {
        /// The name pointed at; nil for something new.
        public var name: String?
        public var words: String
        /// The guide the message names. A line shaped like Coral's can name any file: whoever shows this as
        /// Coral's own checks it is Coral's guide first.
        public var guide: String
    }

    /// The longest request, in characters. A message box, not a file.
    public static let wordsLimit = 2000
    static let nameLimit = 40

    static let lead = "In my Coral Terminal window, "
    static let guideLead = " Read the guide first: \""

    /// The message, or nil when there are no words to send.
    /// - Parameter guide: the guide's file, absolute (`<config folder>/AGENTS.md`).
    public static func message(_ words: String, about target: Target, fixing: Bool = false, guide: String) -> String? {
        let said = plainWords(words)
        guard !said.isEmpty else { return nil }
        let subject: String
        switch target {
        case .part(let id, let name):
            // The folder is named only when it is one: an id that isn't can't be told from words.
            let folder = PartManifest.isID(id) ? " (mods/\(id))" : ""
            subject = "\(fixing ? "fix" : "change") \"\(plainName(name, id: id))\"\(folder): "
        case .new:
            subject = "make this: "
        }
        let end = said.last.map { ".!?…".contains($0) } == true ? "" : "."
        return lead + subject + said + end + guideLead + plainPath(guide) + "\""
    }

    /// The words the Fix button sends for the person.
    public static func fixWords(_ trouble: Trouble) -> String {
        switch trouble {
        case .edit: "the last change didn't load. Fix it"
        case .stopped: "it stopped after the last change. Fix it"
        case .neverLoaded: "it doesn't load. Fix it"
        }
    }

    /// A Part's name as it may stand inside the message: letters, digits, spaces and `-_.,'&+#`, at most 40
    /// characters. Quotes, colons, brackets, new lines and everything else go, so a name can't close its own quotes
    /// or read as an instruction's start. A name with nothing left is the folder's name, and failing that "this".
    /// What is left is still up to 40 characters of someone else's words inside the quotes: enough for a name,
    /// and an agent reads it as one, but it is not nothing (docs/36 §13.2).
    public static func plainName(_ name: String, id: String) -> String {
        let cut = plain(name)
        if !cut.isEmpty { return cut }
        let folder = plain(id.replacingOccurrences(of: "/", with: " "))
        return folder.isEmpty ? "this" : folder
    }

    /// Takes a message of ours apart for the chat's line: the name and the words, without Coral's own sentence.
    /// Only for showing, and strict: anyone can type a line shaped like this, so it must be exactly what `message`
    /// writes, with nothing between its pieces that the short line would hide. The guide it names is handed back
    /// for the caller to check (`Shown.guide`).
    public static func shown(_ message: String) -> Shown? {
        guard message.hasPrefix(lead), message.hasSuffix("\""),
              let guideAt = message.range(of: guideLead, options: .backwards) else { return nil }
        let start = message.index(message.startIndex, offsetBy: lead.count)
        // The lead ends in a space and the guide's sentence starts with one: a line with nothing between them would
        // have the two overlap.
        guard guideAt.lowerBound >= start else { return nil }
        let body = message[start..<guideAt.lowerBound]
        let guide = String(message[guideAt.upperBound...].dropLast())
        if body.hasPrefix("make this: ") {
            let words = body.dropFirst("make this: ".count)
            return words.isEmpty ? nil : Shown(name: nil, words: String(words), guide: guide)
        }
        for verb in ["change \"", "fix \""] where body.hasPrefix(verb) {
            let rest = body.dropFirst(verb.count)
            // A plain name holds no quote, so the first one closes it.
            guard let close = rest.firstIndex(of: "\"") else { return nil }
            let name = String(rest[..<close])
            guard !name.isEmpty, name == plain(name) else { return nil }
            // After the name: its folder or nothing, then the words. Anything else there isn't ours.
            var words = rest[rest.index(after: close)...]
            // `parts/` is what a message said before M1.
            if let folder = [" (mods/", " (parts/"].first(where: { words.hasPrefix($0) }) {
                guard let end = words.range(of: "): ") else { return nil }
                let id = words[words.index(words.startIndex, offsetBy: folder.count)..<end.lowerBound]
                guard PartManifest.isID(String(id)) else { return nil }
                words = words[end.upperBound...]
            } else if words.hasPrefix(": ") {
                words = words.dropFirst(2)
            } else {
                return nil
            }
            return words.isEmpty ? nil : Shown(name: name, words: String(words), guide: guide)
        }
        return nil
    }

    // MARK: Plain text

    /// The person's words on one line: every control character and line break becomes a space, runs of spaces
    /// become one, and the ends are trimmed. The marks that turn a line's direction around go (they would let the
    /// line read differently than it is typed); joiners inside a letter or an emoji stay. Cut at `wordsLimit`.
    static func plainWords(_ words: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in words.unicodeScalars {
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { continue }
            let category = scalar.properties.generalCategory
            let isBreak = category == .control || category == .lineSeparator || category == .paragraphSeparator
                || scalar.properties.isWhitespace
            if isBreak {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(scalar)
                lastWasSpace = false
            }
        }
        return String(String(out).prefix(wordsLimit)).trimmingCharacters(in: .whitespaces)
    }

    private static func plain(_ name: String) -> String {
        var out = ""
        var lastWasSpace = true
        for character in name {
            let scalars = character.unicodeScalars
            // A letter with at most two marks on it: a stack of marks is no name, and it would let 40 characters
            // carry far more than 40 characters' worth.
            let keeps = scalars.count <= 3 && scalars.allSatisfy { scalar in
                CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                    || CharacterSet.nonBaseCharacters.contains(scalar) || "-_.,'&+#".unicodeScalars.contains(scalar)
            }
            if keeps {
                out.append(character)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return String(out.prefix(nameLimit)).trimmingCharacters(in: .whitespaces)
    }

    /// The guide's path, which is Coral's own: only what would break the quotes or the line goes.
    private static func plainPath(_ path: String) -> String {
        String(String.UnicodeScalarView(path.unicodeScalars.filter {
            $0 != "\"" && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
                && $0.properties.generalCategory != .lineSeparator && $0.properties.generalCategory != .paragraphSeparator
        }))
    }
}
