import Darwin
import Foundation

/// Where an agent keeps the skills it loads for every session, and Coral's one file there: the skill that tells
/// an agent where Coral's guide is, so "add who reviews each PR" works without naming Coral first.
///
/// This is the one place Coral writes into an agent's own folders, and only on the person's yes (the offer card or
/// the switches in Settings › Agents). So every step is careful: the file is `<skills>/coral-terminal-window/SKILL.md`
/// and nothing else; every folder on the way is opened without following a link and must be a real folder; a file
/// that isn't exactly what Coral wrote is the person's and is never replaced or deleted. What Coral wrote is known
/// by its SHA-256 (`Fingerprints`), the way Coral Island tells its own hooks from edited ones.
///
/// Pure of any real place: every call takes the home folder or the file to use.
enum AgentSkills {
    enum Agent: String, CaseIterable, Sendable {
        case claudeCode, codex, openCode, copilot, gemini

        var name: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .codex: "Codex"
            case .openCode: "OpenCode"
            case .copilot: "Copilot"
            // Gemini CLI is retired; Antigravity CLI reads the same ~/.gemini folder.
            case .gemini: "Antigravity"
            }
        }

        /// For the agent's mark.
        var kind: AgentKind? {
            switch self {
            case .claudeCode: .claudeCode
            case .codex: .codex
            case .openCode: .openCode
            case .copilot: .copilot
            case .gemini: .antigravity
            }
        }

        /// The agent's own folder, from home. It is there once the agent has run on this Mac.
        var configFolder: String {
            switch self {
            case .claudeCode: ".claude"
            case .codex: ".codex"
            case .openCode: ".config/opencode"
            case .copilot: ".copilot"
            case .gemini: ".gemini"
            }
        }

        fileprivate var configComponents: [String] { configFolder.split(separator: "/").map(String.init) }
    }

    struct Place: Equatable, Identifiable, Sendable {
        var agent: Agent
        /// `<home>/<config>/skills/coral-terminal-window/SKILL.md`.
        var file: URL
        /// "~/.claude/skills/coral-terminal-window": what the card and Settings show.
        var shownPath: String
        var id: Agent { agent }

        init(agent: Agent, home: URL) {
            self.agent = agent
            file = home.appendingPathComponent(agent.configFolder, isDirectory: true)
                .appendingPathComponent(AgentSkills.skillsFolder, isDirectory: true)
                .appendingPathComponent(AgentSkills.skillFolder, isDirectory: true)
                .appendingPathComponent(AgentSkills.fileName, isDirectory: false)
            shownPath = AgentSkills.shownPath(for: agent)
        }

        /// The home folder this place was made for.
        fileprivate var home: URL {
            var url = file
            for _ in 0..<(3 + agent.configComponents.count) { url = url.deletingLastPathComponent() }
            return url
        }
    }

    enum State: Equatable, Sendable {
        /// No file there (nor, maybe, the folders on the way).
        case missing
        /// Exactly this build's skill.
        case current
        /// What Coral wrote before, now out of date (another build's command path).
        case outdated
        /// Something else: the person's own, left alone.
        case edited
        /// A link, a second name, someone else's, or not a plain file or folder somewhere on the way.
        case unsafe
    }

    enum Outcome: Equatable, Sendable {
        case written
        case unchanged
        /// The person's own file, left alone.
        case kept
        case unsafe
        case failed(String)
    }

    /// Must equal the skill's `name:` in its front matter: agents find a skill by its folder.
    static let skillFolder = "coral-terminal-window"
    static let skillsFolder = "skills"
    static let fileName = "SKILL.md"
    /// A skill is a page of text; anything bigger is not Coral's.
    static let maxSize = 256 * 1024

    /// "~/.claude/skills/coral-terminal-window": the skill's folder as a person reads it, whatever the home.
    static func shownPath(for agent: Agent) -> String {
        "~/\(agent.configFolder)/\(skillsFolder)/\(skillFolder)"
    }

    // MARK: Finding

    /// The agents found on this Mac: those whose own config folder exists under `home` as a real folder (no link
    /// anywhere below `home`). In `Agent.allCases` order.
    static func places(home: URL) -> [Place] {
        Agent.allCases.compactMap { agent in
            guard case .open(let fd) = configFolder(home: home, agent: agent) else { return nil }
            close(fd)
            return Place(agent: agent, home: home)
        }
    }

    /// What is at the place now, read without following a link.
    static func state(of place: Place, text: String, prints: Fingerprints) -> State {
        let handles: Handles
        switch walk(place) {
        case .unsafe: return .unsafe
        case .noConfig: return .missing
        case .reached(let reached): handles = reached
        }
        guard handles.skill >= 0 else { return .missing }
        switch readFile(in: handles.skill) {
        case .missing: return .missing
        case .unsafe: return .unsafe
        case .file(let data, _): return classify(data, place: place, text: text, prints: prints)
        }
    }

    // MARK: Adding and removing

    /// Writes the skill when nothing is there, or over Coral's own older one. A file the person edited is kept;
    /// anything unusual on the way is left alone.
    /// - Parameter replaceOnly: only Coral's own older file is written again; nothing is made where nothing is
    ///   (`refresh`: a file that went missing since it was looked at stays gone).
    @discardableResult
    static func add(_ place: Place, text: String, prints: inout Fingerprints, replaceOnly: Bool = false) -> Outcome {
        let data = Data(text.utf8)
        let handles: Handles
        switch walk(place) {
        case .unsafe: return .unsafe
        case .noConfig: return .failed("\(place.agent.name)'s folder isn't there.")
        case .reached(let reached): handles = reached
        }
        var madeSkills = false
        var madeSkill = false
        if replaceOnly, handles.skills < 0 || handles.skill < 0 { return .unchanged }
        if handles.skills < 0 {
            // Only a folder made here is taken away again when the write fails; one that was there stays.
            madeSkills = mkdirat(handles.config, skillsFolder, 0o755) == 0
            guard madeSkills || errno == EEXIST else { return .failed("Couldn't make the skills folder.") }
            guard case .open(let fd) = folder(skillsFolder, in: handles.config, owned: true) else { return .unsafe }
            handles.skills = fd
        }
        if handles.skill < 0 {
            madeSkill = mkdirat(handles.skills, skillFolder, 0o755) == 0
            guard madeSkill || errno == EEXIST else {
                if madeSkills { unlinkat(handles.config, skillsFolder, AT_REMOVEDIR) }
                return .failed("Couldn't make the skill's folder.")
            }
            guard case .open(let fd) = folder(skillFolder, in: handles.skills, owned: true) else { return .unsafe }
            handles.skill = fd
        }

        switch readFile(in: handles.skill) {
        case .unsafe:
            return .unsafe
        case .missing:
            if replaceOnly { return .unchanged }
            guard create(data, in: handles.skill) else {
                // Folders made just now go again (only while empty).
                if madeSkill { unlinkat(handles.skills, skillFolder, AT_REMOVEDIR) }
                if madeSkills { unlinkat(handles.config, skillsFolder, AT_REMOVEDIR) }
                return .failed("Couldn't write the skill.")
            }
            prints.written[place.file.path] = hash(data)
            return .written
        case .file(let old, let info):
            switch classify(old, place: place, text: text, prints: prints) {
            case .current:
                // A file that happens to match is Coral's from now on.
                prints.written[place.file.path] = hash(data)
                return .unchanged
            case .outdated:
                switch replace(data, in: handles.skill, mode: info.st_mode & 0o777, expecting: hash(old)) {
                case .done:
                    prints.written[place.file.path] = hash(data)
                    return .written
                case .changed: return .kept
                case .unsafe: return .unsafe
                case .failed: return .failed("Couldn't write the skill.")
                }
            case .edited: return .kept
            case .missing, .unsafe: return .unsafe
            }
        }
    }

    /// Deletes the skill only when it is still exactly what Coral wrote, then its folder when that is empty.
    @discardableResult
    static func remove(_ place: Place, text: String, prints: inout Fingerprints) -> Outcome {
        let handles: Handles
        switch walk(place) {
        case .unsafe: return .unsafe
        case .noConfig:
            prints.written[place.file.path] = nil
            return .unchanged
        case .reached(let reached): handles = reached
        }
        guard handles.skill >= 0 else {
            prints.written[place.file.path] = nil
            return .unchanged
        }
        switch readFile(in: handles.skill) {
        case .unsafe:
            return .unsafe
        case .missing:
            prints.written[place.file.path] = nil
            return .unchanged
        case .file(let data, _):
            switch classify(data, place: place, text: text, prints: prints) {
            case .current, .outdated:
                guard unlinkat(handles.skill, fileName, 0) == 0 else { return .failed("Couldn't remove the skill.") }
                // Never recursive: a folder holding anything else stays.
                unlinkat(handles.skills, skillFolder, AT_REMOVEDIR)
                prints.written[place.file.path] = nil
                return .written
            case .edited:
                // The person's file now: Coral forgets it ever wrote there.
                prints.written[place.file.path] = nil
                return .kept
            case .missing, .unsafe:
                return .unsafe
            }
        }
    }

    /// On start: rewrites the files that are Coral's and out of date (this build's command path differs). Never adds
    /// one, and touches nothing else.
    static func refresh(_ places: [Place], text: String, prints: inout Fingerprints) -> [Agent: Outcome] {
        var outcomes: [Agent: Outcome] = [:]
        for place in places {
            switch state(of: place, text: text, prints: prints) {
            case .outdated: outcomes[place.agent] = add(place, text: text, prints: &prints, replaceOnly: true)
            case .edited: outcomes[place.agent] = .kept
            case .unsafe: outcomes[place.agent] = .unsafe
            case .missing, .current: outcomes[place.agent] = .unchanged
            }
        }
        return outcomes
    }

    // MARK: What Coral keeps

    /// `skill-fingerprints.json` in Coral's own data folder.
    static func printsURL(in dataFolder: URL) -> URL {
        dataFolder.appendingPathComponent("skill-fingerprints.json", isDirectory: false)
    }

    /// `skill-offer.json` beside the fingerprints.
    static func offerURL(in dataFolder: URL) -> URL {
        dataFolder.appendingPathComponent("skill-offer.json", isDirectory: false)
    }

    /// What Coral last wrote where, by SHA-256: a file that still hashes to it is Coral's, anything else the person's.
    struct Fingerprints: Equatable, Codable, Sendable {
        /// File path to hex hash.
        var written: [String: String] = [:]

        /// Missing or unreadable: empty, so nothing counts as Coral's.
        static func load(_ url: URL) -> Fingerprints {
            AgentSkills.loadJSON(url, as: Fingerprints.self) ?? Fingerprints()
        }

        /// Atomic, 0600, never through a link.
        func save(_ url: URL) throws {
            try AgentSkills.saveJSON(self, to: url)
        }
    }

    /// The one-time offer: due once a request went out through a way in and a change loaded after it, and never
    /// again after an answer.
    struct Offer: Equatable, Codable, Sendable {
        enum Answer: String, Codable, Sendable { case added, notNow }

        var answer: Answer?
        var requestSent = false
        var changeLoaded = false

        var isDue: Bool { answer == nil && requestSent && changeLoaded }

        mutating func noteRequestSent() { requestSent = true }

        /// Counts only after a request was sent: a change the person made by hand isn't the moment.
        mutating func noteChangeLoaded() {
            if requestSent { changeLoaded = true }
        }

        /// Missing or unreadable: not asked yet.
        static func load(_ url: URL) -> Offer {
            AgentSkills.loadJSON(url, as: Offer.self) ?? Offer()
        }

        /// Atomic, 0600, never through a link.
        func save(_ url: URL) throws {
            try AgentSkills.saveJSON(self, to: url)
        }
    }

    fileprivate static func loadJSON<Value: Decodable>(_ url: URL, as type: Value.Type) -> Value? {
        guard (try? SecureFiles.checkFile(url)) == true, let data = SecureFiles.read(url),
              data.count <= maxSize else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    fileprivate static func saveJSON<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try SecureFiles.writeAtomically(encoder.encode(value), to: url)
    }

    // MARK: Reading, never through a link

    static func hash(_ data: Data) -> String { DotfileWriter.sha256(data) }

    private static func classify(_ data: Data, place: Place, text: String, prints: Fingerprints) -> State {
        let found = hash(data)
        if found == hash(Data(text.utf8)) { return .current }
        if found == prints.written[place.file.path] { return .outdated }
        return .edited
    }

    /// The open folders on the way to the file, closed together. -1: not there.
    private final class Handles {
        var config: Int32
        var skills: Int32 = -1
        var skill: Int32 = -1

        init(config: Int32) { self.config = config }

        deinit {
            for fd in [skill, skills, config] where fd >= 0 { close(fd) }
        }
    }

    private enum Walk {
        case unsafe
        /// The agent's own folder isn't there.
        case noConfig
        case reached(Handles)
    }

    private enum Folder {
        case open(Int32)
        case missing
        case unsafe
    }

    private enum FileLook {
        case missing
        case unsafe
        case file(Data, stat)
    }

    /// The agent's folder, then `skills`, then the skill's folder, each opened without following a link.
    private static func walk(_ place: Place) -> Walk {
        let handles: Handles
        switch configFolder(home: place.home, agent: place.agent) {
        case .missing: return .noConfig
        case .unsafe: return .unsafe
        case .open(let fd): handles = Handles(config: fd)
        }
        switch folder(skillsFolder, in: handles.config, owned: true) {
        case .unsafe: return .unsafe
        case .missing: return .reached(handles)
        case .open(let fd): handles.skills = fd
        }
        switch folder(skillFolder, in: handles.skills, owned: true) {
        case .unsafe: return .unsafe
        case .missing: return .reached(handles)
        case .open(let fd): handles.skill = fd
        }
        return .reached(handles)
    }

    /// The agent's own folder: `home` as given, then each name below it as a real folder, never a link.
    private static func configFolder(home: URL, agent: Agent) -> Folder {
        var fd = Darwin.open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unsafe }
        let names = agent.configComponents
        for (index, name) in names.enumerated() {
            // The agent's own folder must be this user's; what is above it (`~/.config`) only a real folder.
            let next = folder(name, in: fd, owned: index == names.count - 1)
            close(fd)
            guard case .open(let opened) = next else { return next }
            fd = opened
        }
        return .open(fd)
    }

    /// A folder inside `base`, never through a link; when `owned`, this user's.
    private static func folder(_ name: String, in base: Int32, owned: Bool) -> Folder {
        let fd = openat(base, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unsafe }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, !owned || info.st_uid == getuid() else {
            close(fd)
            return .unsafe
        }
        return .open(fd)
    }

    /// `SKILL.md` in the skill's folder: a plain file of this user's with no other name, read whole.
    private static func readFile(in skill: Int32) -> FileLook {
        // O_NONBLOCK: a FIFO there must not hang the read.
        let fd = openat(skill, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unsafe }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_size <= off_t(maxSize) else { return .unsafe }
        guard let data = try? handle.readToEnd() ?? Data(), data.count <= maxSize else { return .unsafe }
        return .file(data, info)
    }

    // MARK: Writing

    /// A new temp file in the skill's folder holding `data`, flushed; its name, or nil (nothing left behind).
    private static func writeTemp(_ data: Data, in skill: Int32, mode: mode_t) -> String? {
        let temp = ".\(fileName).coral-\(UUID().uuidString)"
        let fd = openat(skill, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { return nil }
        // The umask can drop bits from `openat`'s mode. This file is new: nothing that existed is changed.
        var ok = fchmod(fd, mode) == 0
        if ok { ok = DotfileWriter.writeAll(fd, [UInt8](data)) }
        if ok { ok = fsync(fd) == 0 }
        if close(fd) != 0 { ok = false }
        guard ok else {
            unlinkat(skill, temp, 0)
            return nil
        }
        return temp
    }

    /// Moves a new 0644 file in only when nothing is at `SKILL.md`, not even a link.
    private static func create(_ data: Data, in skill: Int32) -> Bool {
        guard let temp = writeTemp(data, in: skill, mode: 0o644) else { return false }
        guard renameatx_np(skill, temp, skill, fileName, UInt32(RENAME_EXCL)) == 0 else {
            unlinkat(skill, temp, 0)
            return false
        }
        return true
    }

    private enum Replaced { case done, changed, unsafe, failed }

    /// Renames a new file over `SKILL.md` only if it still hashes to `expecting` at that moment.
    private static func replace(_ data: Data, in skill: Int32, mode: mode_t, expecting: String) -> Replaced {
        guard let temp = writeTemp(data, in: skill, mode: mode) else { return .failed }
        let now = readFile(in: skill)
        guard case .file(let current, _) = now, hash(current) == expecting else {
            unlinkat(skill, temp, 0)
            if case .unsafe = now { return .unsafe }
            return .changed
        }
        guard renameat(skill, temp, skill, fileName) == 0 else {
            unlinkat(skill, temp, 0)
            return .failed
        }
        return .done
    }
}
