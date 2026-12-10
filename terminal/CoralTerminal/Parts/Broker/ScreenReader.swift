import AppKit
import CoralKit
import CoralParts
import Foundation

/// One tab as a screen read sees it: its id, its project, and whether an agent runs in it.
struct ScreenTab: Equatable, Sendable {
    let id: String
    let project: String
    let isAgent: Bool
}

/// What a tab's terminal gave a read.
enum ScreenText: Equatable, Sendable {
    /// The text the terminal's program shows now, as the engine read it.
    case text(String)
    /// A password or secret is being typed there: the session waits for a password, Ghostty's secure input is on
    /// for it, or its agent asks a secret question (and for `SecretAsks.after` once it is answered).
    case password
    /// No terminal of this launch draws it yet: nothing is read from anywhere else.
    case notDrawn
}

/// One window's view of one project: its tabs in the sidebar's order, the window's open tab, and the text of a tab
/// read from that same window's terminals.
struct ScreenListing {
    var tabs: [ScreenTab]
    var open: (id: String, project: String)?
    /// What a tab's terminal shows. Never makes a terminal, never starts a shell.
    var screen: @MainActor (_ tab: String) -> ScreenText
}

/// Where a read gets its tabs and their text. The app's reads the windows (`live`); tests hand in their own.
struct ScreenSource {
    /// The window that holds the copy (`PartsManager.window(ofCopy:)`), listing only the asked project's tabs; nil
    /// for a copy no window holds, which reads nothing. No other project's tab is ever named here.
    var listing: @MainActor (_ window: AnyHashable?, _ project: String) -> ScreenListing?
}

/// Tabs whose agent asks a secret question (Coral's `.secret` ask), and for `after` seconds once it is gone: what the
/// person types into an agent's own screen may show there. Told by the windows' models as their asks change.
@MainActor
final class SecretAsks {
    static let shared = SecretAsks()
    /// How long a tab stays hidden after its secret ask went.
    var after: Double = 10
    var now: () -> Date = { Date() }
    private var asking: Set<String> = []
    private var until: [String: Date] = [:]
    private final class Watched {
        weak var model: (any WorkspaceReading)?
        init(_ model: any WorkspaceReading) { self.model = model }
    }
    private var watched: [ObjectIdentifier: Watched] = [:]

    /// The tabs asking a secret question now; any that stopped stays hidden for `after`.
    func update(asking now: Set<String>) {
        for tab in asking.subtracting(now) { until[tab] = self.now().addingTimeInterval(after) }
        for tab in now { until[tab] = nil }
        asking = now
        until = until.filter { $0.value > self.now() }
    }

    func hides(_ tab: String) -> Bool {
        asking.contains(tab) || (until[tab].map { $0 > now() } ?? false)
    }

    /// Follows a window's asks from now on, so an ask answered between two reads still hides its tab.
    func watch(_ model: any WorkspaceReading) {
        let id = ObjectIdentifier(model)
        guard watched[id]?.model == nil else { return }
        watched[id] = Watched(model)
        follow(id)
    }

    private func follow(_ id: ObjectIdentifier) {
        guard let model = watched[id]?.model else {
            watched[id] = nil
            return
        }
        let secret = withObservationTracking {
            Set(model.asks.filter { $0.value.content.isSecret }.keys)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow(id) }
        }
        // One window's asks: the others' stay as they were.
        let mine = Set(model.tabs.map(\.id))
        update(asking: asking.subtracting(mine).union(secret))
    }
}

/// Screen reading (docs/39 section 7, Lane F): the text of the granted project's own tabs, read through each tab's
/// surface in the window that holds the copy, never while a password or secret is typed there, logged to `power_use`
/// with counts and bytes only.
///
/// `admit` checks, in the app, before any clock starts: the mod declares `reads: ["screens"]`, it has the person's yes
/// in the project (`hasYes`, which also says no while it is paused, off or Don't allow), the project's folder is no
/// root Lane E refuses, and there is a power log. The feed admits again on every sync (a yes, a pause, a new version).
/// `read` then holds each tab to the project: another project's tab is an error, not data, even when the window shows
/// All. What comes back is plain text, at most `Limits.tabBytes` a tab and `Limits.tabs` tabs a read; one tab is read
/// at most once in `Limits.shared` seconds whatever asks, and every mod and all mods have a budget of reads. Nothing is
/// scrubbed: the card's amber line says that what shows there can be read, secrets included.
///
/// Reading never types into a terminal and never answers an ask.
@MainActor
final class ScreenReader {
    /// What one entry reads: the project's agents' tabs, all its tabs, the window's open tab, or one tab by its id.
    enum Which: Equatable, Sendable {
        case agents, tabs, open
        case tab(String)

        /// The entry's `screen` field: `"agents"`, `"tabs"`, `"open"` or a tab's id, which Coral makes as a UUID.
        init?(_ field: String) {
            switch field {
            case "agents": self = .agents
            case "tabs": self = .tabs
            case "open": self = .open
            default:
                guard field.count == 36, UUID(uuidString: field) != nil else { return nil }
                self = .tab(field)
            }
        }

        var name: String {
            switch self {
            case .agents: "agents"
            case .tabs: "tabs"
            case .open: "open"
            case .tab: "a tab"
            }
        }
    }

    struct Limits {
        /// The most of one tab's text a read hands a view, in UTF-8 bytes: the end is kept.
        var tabBytes = 32 * 1024
        /// The most tabs one read looks at.
        var tabs = 16
        /// How many lines an entry may ask for.
        var lines = 1...200
        /// One tab's text is read at most once in this many seconds: copies and entries share it.
        var shared: Double = 1
        /// Reads of a terminal (not shared ones) each mod, and all mods together, may make in `budgetWindow` seconds.
        var modReads = 32
        var allReads = 96
        var budgetWindow: Double = 2
        /// A read's line in the power log comes at once; the reads after it are counted and written as one line at
        /// most this many seconds later, when the reads stop, when the mod goes and when Coral quits.
        var quiet: Double = 60
    }

    enum Words {
        static let password = "hidden while a password is typed"
        static let notDrawn = "not drawn yet"
        static let otherProject = "another project's tab"
        static let notInProject = "not a tab of this project"
        static let busy = "too many reads just now; it reads again soon"
        static let noPower = "the mod has no \"screens\" under powers.reads"
        static let noYes = "the mod has no yes for this project"
        static let noFolder = "the project's folder is gone"
        static let noLog = "nothing keeps the power log here"
    }

    var source: ScreenSource
    var limits = Limits()
    /// Whether the mod has the person's yes in the project (by its id): `PartsManager.hasYes`.
    var hasYes: @MainActor (_ mod: String, _ project: String) -> Bool = { _, _ in false }
    /// A project's real folder, by its id, and the home folder: a project that is the whole disk, the home folder, under
    /// `~/Library` or a system folder is never read, as no file or command of a mod's runs there (`ModFileRules.rootRefusal`).
    var projectRoot: @MainActor (_ project: String) -> String? = { _ in nil }
    var home: @MainActor () -> String = { RealPath.of(NSHomeDirectory()) ?? NSHomeDirectory() }
    /// Where the power log goes: the broker's store. Nil reads nothing: every read is in the power log.
    var store: @MainActor () -> ModPowerStore? = { nil }
    var now: () -> Date = { Date() }
    /// Waits between the power log's timed lines; tests put their own here.
    var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// What the reads since the last line in the power log came to, by mod, project and entry.
    private struct Pending {
        var since: Date
        var reads = 0
        var tabs = 0
        var hidden = 0
        var bytes = 0
        let mod: String
        let summary: String
    }
    private var pending: [String: Pending] = [:]
    private var timer: Task<Void, Never>?
    /// When each refusal was last written, so a clock that keeps asking writes it once a minute.
    private var refusedAt: [String: Date] = [:]
    /// Each tab's last read of its terminal, shared by every copy and entry for `Limits.shared`.
    private var lastRead: [String: (text: ScreenText, at: Date)] = [:]
    /// When each terminal read was made, by mod and in all.
    private var spent: [String: [Date]] = [:]
    private var spentAll: [Date] = []
    private var quitObserver: NSObjectProtocol?
    /// Terminal reads made (tests read it).
    private(set) var terminalReads = 0

    init(source: ScreenSource = .live) {
        self.source = source
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    isolated deinit {
        timer?.cancel()
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    // MARK: Each manager's reader

    private static var readers: [ObjectIdentifier: ScreenReader] = [:]

    /// The reader a manager's screen feed uses (`ModScreenFeed`), made here once for it.
    static func register(_ manager: PartsManager) {
        let reader = ScreenReader()
        reader.hasYes = { [weak manager] mod, project in manager?.hasYes(mod, project: project) ?? false }
        reader.store = { [weak manager] in manager?.broker?.store }
        reader.projectRoot = { [weak manager] project in manager?.projectFolder?(project).flatMap(RealPath.of) }
        reader.home = { [weak manager] in
            let home = manager?.broker?.home ?? NSHomeDirectory()
            return RealPath.of(home) ?? home
        }
        readers[ObjectIdentifier(manager)] = reader
    }

    static func of(_ manager: PartsManager) -> ScreenReader? { readers[ObjectIdentifier(manager)] }

    // MARK: Admitting and reading

    /// Why the mod may not read this project's terminals now, if it may not: written to the power log once a minute.
    /// `place`: the project's folder name, for the log's words only.
    func admit(_ manifest: PartManifest, project: String, place: String) -> String? {
        let reason: String?
        if !manifest.powers.reads.contains("screens") {
            reason = Words.noPower
        } else if store() == nil {
            reason = Words.noLog
        } else if !hasYes(manifest.id, project) {
            reason = Words.noYes
        } else if let root = projectRoot(project) {
            reason = ModFileRules.rootRefusal(root, home: home())
        } else {
            reason = Words.noFolder
        }
        if let reason { refused(manifest.id, project: project, place: place, reason) }
        return reason
    }

    /// Reads one entry for a copy of an admitted mod whose project is `project` (its id), in the window that holds it.
    /// Holds the power and the project again; nil for a copy no window holds.
    func read(mod manifest: PartManifest, project: String, place: String, window: AnyHashable?, which: Which,
              lines asked: Int) -> [String: JSONValue]? {
        let mod = manifest.id
        guard manifest.powers.reads.contains("screens"), let store = store(), let listing = source.listing(window, project) else { return nil }
        let lines = min(max(asked, limits.lines.lowerBound), limits.lines.upperBound)
        // The source lists only this project's, and each is held to it again here.
        let own = listing.tabs.filter { $0.project == project }
        var wanted: [String] = [], out: [String: JSONValue] = [:]
        switch which {
        case .agents: wanted = own.filter(\.isAgent).map(\.id)
        case .tabs: wanted = own.map(\.id)
        case .open:
            if let open = listing.open {
                // Another project's open tab is named by nothing of its own: not even its id.
                if open.project == project, own.contains(where: { $0.id == open.id }) { wanted = [open.id] } else {
                    out["open"] = Self.error(Words.otherProject)
                }
            }
        case .tab(let id):
            if own.contains(where: { $0.id == id }) { wanted = [id] } else { out[id] = Self.error(Words.notInProject) }
        }
        var read = 0, hidden = 0, bytes = 0
        for id in wanted.prefix(limits.tabs) {
            guard let (screen, at) = terminal(id, of: mod, listing) else {
                out[id] = Self.error(Words.busy)
                continue
            }
            switch screen {
            case .password:
                hidden += 1
                out[id] = Self.error(Words.password)
            case .notDrawn:
                out[id] = Self.error(Words.notDrawn)
            case .text(let raw):
                let shown = Self.shown(raw, lines: lines, bytes: limits.tabBytes)
                read += 1
                bytes += shown.text.utf8.count
                out[id] = .object(["text": .string(shown.text), "lines": .number(Double(shown.lines)), "at": .string(ModData.iso(at)),
                                   "cut": .bool(shown.cut)])
            }
        }
        note(store, mod: mod, project: project, place: place, which: which, tabs: read, hidden: hidden, bytes: bytes)
        return out
    }

    /// One tab's terminal, read now or shared from a read within `Limits.shared`; nil past the mod's or everyone's
    /// budget.
    private func terminal(_ tab: String, of mod: String, _ listing: ScreenListing) -> (ScreenText, Date)? {
        let time = now()
        if let last = lastRead[tab], time.timeIntervalSince(last.at) < limits.shared, time >= last.at { return (last.text, last.at) }
        let window = limits.budgetWindow
        spentAll = spentAll.filter { time.timeIntervalSince($0) < window }
        let mine = (spent[mod] ?? []).filter { time.timeIntervalSince($0) < window }
        guard mine.count < limits.modReads, spentAll.count < limits.allReads else {
            spent[mod] = mine
            return nil
        }
        spent[mod] = mine + [time]
        spentAll.append(time)
        terminalReads += 1
        let text = listing.screen(tab)
        lastRead = lastRead.filter { time.timeIntervalSince($0.value.at) < limits.shared }
        lastRead[tab] = (text, time)
        return (text, time)
    }

    static func error(_ words: String) -> JSONValue { .object(["error": .string(words)]) }

    // MARK: The text

    /// What a view gets of a terminal's text: plain (`plain`), without the empty lines under the last one written,
    /// its last `lines` lines, and at most `bytes` of it, the end kept from a line's start. `lines` counts what came.
    nonisolated static func shown(_ raw: String, lines: Int, bytes: Int) -> (text: String, lines: Int, cut: Bool) {
        var all = plain(raw).split(separator: "\n", omittingEmptySubsequences: false)
        while let last = all.last, last.allSatisfy({ $0 == " " || $0 == "\t" }) { all.removeLast() }
        var kept = Array(all.suffix(max(0, lines)))
        var cut = false
        var size = kept.reduce(0) { $0 + $1.utf8.count } + max(0, kept.count - 1)
        while size > bytes, !kept.isEmpty {
            cut = true
            if kept.count == 1 {
                // One line longer than all the room: its end, from a whole character.
                let line = kept[0], scalars = line.unicodeScalars
                var over = line.utf8.count - bytes, start = scalars.startIndex
                while over > 0, start < scalars.endIndex {
                    over -= UTF8.width(scalars[start])
                    start = scalars.index(after: start)
                }
                kept[0] = line[start...]
                size = kept[0].utf8.count
            } else {
                size -= kept.removeFirst().utf8.count + 1
            }
        }
        return (kept.joined(separator: "\n"), kept.count, cut)
    }

    /// Text only: escape sequences (CSI, OSC, DCS and the rest, in 7- or 8-bit form) taken out whole, then every
    /// control and format character, line and paragraph separator and surrogate, but `\n` and `\t`. A `\r\n` is a line
    /// break; a lone `\r` is taken out.
    nonisolated static func plain(_ raw: String) -> String {
        enum State { case text, escape, csi, string, stringEscape }
        var state = State.text
        var out = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            switch state {
            case .text:
                switch value {
                case 0x1B: state = .escape
                case 0x9B: state = .csi
                // DCS, SOS, OSC, PM, APC: a string up to ST (or BEL for OSC).
                case 0x90, 0x98, 0x9D, 0x9E, 0x9F: state = .string
                case 0x0A, 0x09: out.append(scalar)
                default:
                    if keeps(scalar) { out.append(scalar) }
                }
            case .escape:
                switch value {
                case 0x5B: state = .csi  // [
                case 0x50, 0x58, 0x5D, 0x5E, 0x5F: state = .string  // P X ] ^ _
                // An intermediate byte: the final one follows.
                case 0x20...0x2F: state = .escape
                default: state = .text
                }
            case .csi:
                // Parameters and intermediates, up to a final byte; anything else ends it too.
                if !(0x20...0x3F).contains(value) { state = .text }
            case .string:
                switch value {
                case 0x07, 0x9C: state = .text
                case 0x1B: state = .stringEscape
                default: break
                }
            case .stringEscape:
                state = value == 0x5C ? .text : .string
            }
        }
        return String(out)
    }

    nonisolated private static func keeps(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate: false
        default: true
        }
    }

    // MARK: The power log

    /// One line for a read when none was written for this entry within `quiet`; else it is counted for the next.
    private func note(_ store: ModPowerStore, mod: String, project: String, place: String, which: Which, tabs: Int, hidden: Int, bytes: Int) {
        let key = [mod, project, which.name].joined(separator: "\u{0}")
        let time = now()
        if var waiting = pending[key], time.timeIntervalSince(waiting.since) < limits.quiet {
            waiting.reads += 1
            waiting.tabs += tabs
            waiting.hidden += hidden
            waiting.bytes += bytes
            pending[key] = waiting
            startTimer()
            return
        }
        write(key, store)
        let summary = PartFinding.plain("screens \(which.name) in \(place)", limit: 200)
        store.log(PowerUse(mod: mod, power: "reads.screens", summary: summary + Self.counts(tabs: tabs, hidden: hidden),
                           outcome: .ran, reason: nil, bytes: bytes, exitCode: nil, time: time))
        pending[key] = Pending(since: time, mod: mod, summary: summary)
    }

    /// "· 3 tabs", or for reads held back "· 12 more reads · 36 tabs"; "· 2 hidden for a password" when some were.
    nonisolated static func counts(more reads: Int? = nil, tabs: Int, hidden: Int) -> String {
        let more = reads.map { " · \($0) more \($0 == 1 ? "read" : "reads")" } ?? ""
        return more + " · \(tabs) \(tabs == 1 ? "tab" : "tabs")" + (hidden > 0 ? " · \(hidden) hidden for a password" : "")
    }

    /// Writes what was counted for one entry since its last line, and starts its count again from now.
    private func write(_ key: String, _ store: ModPowerStore) {
        guard var waiting = pending[key] else { return }
        if waiting.reads > 0 {
            store.log(PowerUse(mod: waiting.mod, power: "reads.screens",
                               summary: waiting.summary + Self.counts(more: waiting.reads, tabs: waiting.tabs, hidden: waiting.hidden),
                               outcome: .ran, reason: nil, bytes: waiting.bytes, exitCode: nil, time: now()))
        }
        waiting.reads = 0
        waiting.tabs = 0
        waiting.hidden = 0
        waiting.bytes = 0
        waiting.since = now()
        pending[key] = waiting
    }

    /// Every `quiet` seconds while reads are counted, what was counted is written: a crash loses at most that much.
    private func startTimer() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.limits.quiet else { return }
                do { try await self?.sleep(wait) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.flushDue()
                if !self.pending.values.contains(where: { $0.reads > 0 }) {
                    self.timer = nil
                    return
                }
            }
        }
    }

    /// Writes the counts that waited `quiet` or more.
    func flushDue() {
        guard let store = store() else { return }
        let time = now()
        for (key, waiting) in pending where waiting.reads > 0 && time.timeIntervalSince(waiting.since) >= limits.quiet { write(key, store) }
    }

    /// Writes every count held back (of one mod, or all), and forgets them: when its reads stop, when it goes, when
    /// Coral quits.
    func flush(mod: String? = nil) {
        let store = store()
        for key in pending.keys.sorted() where mod == nil || pending[key]?.mod == mod {
            if let store { write(key, store) }
            pending[key] = nil
        }
        if pending.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    private func refused(_ mod: String, project: String, place: String, _ reason: String) {
        let key = [mod, project, reason].joined(separator: "\u{0}"), time = now()
        guard refusedAt[key].map({ time.timeIntervalSince($0) >= 60 }) ?? true, let store = store() else { return }
        refusedAt[key] = time
        store.log(PowerUse(mod: mod, power: "reads.screens", summary: PartFinding.plain("screens in \(place)", limit: 300), outcome: .refused,
                           reason: PartFinding.plain(reason, limit: 300), bytes: 0, exitCode: nil, time: time))
    }
}

// MARK: The app's windows

extension ScreenSource {
    /// The windows' own: the tabs from the workspace of the window that holds the copy, and each tab's text from the
    /// terminal that window already made for it, never a new one. A copy no window holds reads nothing.
    @MainActor static var live: ScreenSource {
        ScreenSource(listing: { window, project in
            guard let window, let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == window })
            else { return nil }
            let model = controller.actions.workspace
            SecretAsks.shared.watch(model)
            let tabs = model.sidebarOrder(project).filter { $0.projectID == project }
                .map { ScreenTab(id: $0.id, project: $0.projectID, isAgent: $0.isAgent) }
            let open = model.selectedTab.map { (id: $0.id, project: $0.projectID) }
            return ScreenListing(tabs: tabs, open: open, screen: { [weak controller] tab in
                guard let controller, let surface = controller.store.existing(tab) else { return .notDrawn }
                // Checked before anything is read: a password prompt's or a secret ask's screen is never read at all.
                let hidden = { surface.waitsForPassword || SecretAsks.shared.hides(tab) || controller.actions.workspace.ask(for: tab)?.content.isSecret == true }
                if hidden() { return .password }
                guard let text = surface.activeText() else { return .notDrawn }
                return hidden() ? .password : .text(text)
            })
        })
    }
}
