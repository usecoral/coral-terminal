import Foundation

// What Coral Terminal and its `coral-parts` service say to each other (docs/36 §8). One request, one reply, both JSON.
// Compiled into both sides. The service is sandboxed and its replies are not trusted: the app reads a tree only
// through `PartTree.read` (CoralParts), with its limits.

/// The one XPC method.
@objc protocol PartsRunnerXPC {
    func send(_ request: Data, reply: @escaping (Data) -> Void)
}

enum RunnerLimits {
    /// The hard stop of one `view()` or `onEvent()` call, in milliseconds (§8.3).
    static let callBudgetMs = 50.0
    /// Loading a Part: compiling its modules and running their top-level code.
    static let loadBudgetMs = 500.0
    /// Turning a Part's `.ts`, `.tsx` and `.jsx` files into JavaScript, on a clock of its own before the load's: no code
    /// of the Part's runs then, so this is Coral's time, not the Part's (G2, 2026-11-15). Sucrase reads about 1.5 ms a
    /// KB on Apple silicon, so the 512 KB a Part may hold take under 800 ms; this is the stop for a slower Mac.
    static let transformBudgetMs = 2000.0
    /// A Part's own heap (§8.3).
    static let memoryBytes = 32 * 1024 * 1024
    /// Reading a herdr mod's code for its powers (`RunnerRequest.read`): Coral's reader on the mod's text, on a queue
    /// of its own. No code of the mod's runs then.
    static let readBudgetMs = 6000.0
    static let readMemoryBytes = 192 * 1024 * 1024
    static let readStackBytes = 4 * 1024 * 1024
    static let readBytes = 1024 * 1024
    /// The largest tree, as JSON, the service hands back; and the largest state it keeps for a Part.
    static let treeBytes = 6 * 1024 * 1024
    static let stateBytes = 256 * 1024
    /// All the files of one Part, and how many Parts one runner holds.
    static let sourceBytes = 512 * 1024
    /// The engine's own stop is not a hard one (a few native calls don't look at the clock, and some swallow the
    /// stop): a request that runs this far past its budget ends the runner's process, which is restarted.
    static let watchdogGraceMs = 250.0
    /// The app gives up on a reply after this long and ends the runner's process itself. Well past the 10 s launchd
    /// may take to start the service again; the service's own watchdog is the limit that matters.
    static let replySeconds = 20.0
    /// The largest reply the app reads at all.
    static let replyBytes = 16 * 1024 * 1024
    /// A Part under whose request the runner's process ended this many times in a minute is turned off.
    static let endings = 2
    /// Files in one Part, its blocks included. Also the longest chain of imports, which the engine follows by
    /// recursion: 20,000 tiny files importing one another would overrun its thread's stack.
    static let files = 64
    /// The person's mods and their blocks, and the place an edit is tried in.
    static let parts = 64
    /// Coral's own pieces drawn from files (P4.6, `BundledMods.coralsOwn`), by id: they have places of their own past
    /// `parts` (`ownPlaces`), so they never take one of the person's nor the edit's spare one.
    static let coralsOwn: Set<String> = ["coral-servers", "coral-tab-strip"]
    /// The places of each of them, apart: the piece's own copy, an edit of it being tried, and its copies for the
    /// windows. One piece never waits on another's (many windows' tab strips leave Running servers its places). The
    /// tab strip holds a copy in every window with tabs on top for as long as it shows: room for 22 such windows.
    static let ownPlaces = 24

    /// The one of Coral's own pieces a runner name (`<id>`, `<id>.next`, `<id>.b.<key>`) is a copy of; nil for the
    /// person's.
    static func ownPiece(_ name: String) -> String? {
        let id = String(name.prefix { $0 != "." })
        return coralsOwn.contains(id) ? id : nil
    }

    /// Whether a runner name is one of Coral's own pieces'.
    static func isOwn(_ name: String) -> Bool { ownPiece(name) != nil }
    /// This many failures inside `failureWindow` seconds turn a Part off until it is loaded again (§8.1).
    static let failures = 3
    static let failureWindow = 60.0
}

enum RunnerRequest: Codable, Equatable, Sendable {
    /// Loads (or replaces) a Part. `files` are its modules by full name: its own as `<id>/view.js`, and the blocks it
    /// uses that aren't Coral's as `you/pr-card`. `entry` is one of them.
    case load(part: String, entry: String, files: [String: String])
    /// Turns a Part's TypeScript and JSX into JavaScript ahead of its `load`, on a queue of its own, so the Parts that
    /// draw meanwhile don't wait; the load then finds every file in the runner's cache. Loads nothing.
    case transform(part: String, entry: String, files: [String: String])
    /// Reads a herdr mod's code for what it would run (P8.9 S5), by its files' own names (`main.js`). Loads nothing
    /// and runs none of it; the reply's `read` is what the reader found, which the app reads as untrusted.
    case read(part: String, entry: String, files: [String: String])
    case unload(part: String)
    /// Calls `view({ …data, state })`. `data` is a JSON object.
    case render(part: String, data: String)
    /// Calls `onEvent(name, payload, state, data)` and keeps what it returns as the Part's state. `payload` is JSON;
    /// `data` is the copy's last composed data, a JSON object (docs/39 section 1.1), `{}` when nil.
    case event(part: String, event: PartEvent, payload: String, data: String? = nil)
    /// Calls the Part's `marks(data)` and `sends(data)` exports (I3), each that it has, with the data of one of its
    /// projects (a JSON object). Neither may act: like `view()`, they only say what to draw or ask.
    case derive(part: String, data: String)
    /// Which Part's slot has the keyboard, or none. Only that Part gets key events (§9.6).
    case focus(part: String?)
    case stats
    /// Ends the service's process; launchd starts a fresh one on the next request. How the runner sheds memory (§8.1).
    case quit
    /// Debug builds only: tries what the sandbox must refuse and says how each attempt ended.
    case probe
    /// Debug builds only, for tests: each transform not in the cache also waits this long, as on a slow Mac.
    case transformDelay(ms: Double)
    /// Debug builds only, for tests: the next `count` threads the engine reads or compiles a file on aren't made.
    case threadFailures(count: Int)
}

/// What happened in a Part's slot.
enum PartEvent: Codable, Equatable, Sendable {
    /// A handler the Part named on a node (`onPress: "merge"`), or a host event such as "appear".
    case named(String)
    /// A key, while the Part's slot has focus.
    case key
    /// The pointer over the node with this key, which must carry `pointer: true` in the Part's last tree (§9.1).
    case pointer(node: String)
}

struct RunnerReply: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case ok
        /// The Part's code threw.
        case exception
        /// Stopped at the time limit.
        case timeout
        /// Stopped at its memory cap.
        case memory
        /// The tree or the state is larger than allowed.
        case tooLarge
        /// Failed three times in a minute: off until loaded again.
        case disabled
        case unknownPart
        /// Not allowed: a key event for a Part without focus, a pointer event for a node that didn't ask, a bad name.
        case refused
        /// Never sent by the service: the app's own word for "the service did not answer" (it crashed, or is not
        /// in this build).
        case unavailable
    }

    var status: Status
    /// `render`: the tree as JSON.
    var tree: String?
    var error: String?
    /// Where the Part's code threw, when the engine could tell: the file as its author names it (`view.js`,
    /// `lib/rows.js`, `you/pr-card`) and the line.
    var file: String?
    var line: Int?
    /// The column there, from 1, when the engine or the transform said one.
    var column: Int?
    /// How long the Part's code ran, in milliseconds.
    var ms: Double?
    /// What the Part wrote with console.log during the call.
    var log: String?
    /// The Part was thrown away and loaded fresh after this failure (its state is back to its start).
    var restarted: Bool?
    /// `load`: the Part's `data` export as JSON (what it asks to read), and whether it handles events.
    var data: String?
    var handlesEvents: Bool?
    /// `load`: the Part's `every` export as JSON (a view tick, P2.8).
    var every: String?
    /// `load`: which of `marks` and `sends` the Part exports as functions (I3). `derive`: what each returned, as JSON
    /// (nil for one it doesn't export). The app reads both strictly (`ModMarks`).
    var derives: [String]?
    var marks: String?
    var sends: String?
    /// `event`, when it ended well: the acts `coral/host` and `localStorage` queued during `onEvent`, a JSON array of
    /// `{ kind, args }` in order (docs/39 section 1.1). Never on any other reply. The app reads it as untrusted.
    var effects: String?
    /// `read`: what the reader found, as JSON (`HerdrPowers`).
    var read: String?
    /// `render`, `event`: when a herdr mod's next timer is due, in milliseconds from now (P8.9 S4); nil for none, and
    /// for any mod whose entry has no `__wake`. The app reads it as untrusted and wakes only a herdr mod it shows.
    var wake: Double?
    /// `stats`.
    var stats: RunnerStats?
    /// `probe`: each attempt and how it ended ("EPERM", "ok", …).
    var probe: [String: String]?
    /// The runner's process is ending because this request ran far past its limit; everything in it is gone.
    var runnerEnded: Bool?

    init(_ status: Status, error: String? = nil) {
        self.status = status
        self.error = error
    }
}

struct RunnerStats: Codable, Equatable, Sendable {
    var pid: Int32
    /// The process's memory footprint now, and right after it started with no Part loaded.
    var footprint: UInt64
    var baseFootprint: UInt64
    /// Each loaded Part's own heap, in bytes.
    var parts: [String: Int]
}

/// The acts `coral/host` and `localStorage` queue (docs/39 section 1.1), by kind, and whether each needs a person's
/// activation (section 1.2). One list for the runner's module and the app's dispatcher; a test holds them together.
enum HostActs {
    static let kinds: [String: Bool] = [
        "run": true, "copy": true, "folder.pick": true,
        "store.set": false, "store.remove": false, "shared.set": false, "channel.publish": false,
        "file.read": false, "file.write": false, "file.watch": false, "file.unwatch": false,
        // K9 · notices (docs/39 section 11): Coral draws, names and rate-limits each one, so none needs a press.
        "notify": false, "sound": false, "badge": false, "title": false,
        // K11 · a declared domain (docs/39 section 13): a read like a file's, on any event; the broker holds the rate.
        "net.fetch": false,
        // K8 · the project's agents' conversations (docs/39 section 14): reads on any event, answered to onResult.
        "sessions.list": false, "sessions.messages": false, "sessions.search": false,
        // K14 · the person's own agent answers (docs/39 section 18): any event, like a read; capped by count, size and time.
        "ai.ask": false,
        // P8.9 S5b · a herdr mod's exec (docs/36 §17.8): its handler holds it to the person's yes and to a press.
        "herdr.exec": false,
    ]
    /// At most this many acts in one event; the runner throws past it.
    static let perEvent = 64
}

enum RunnerCoding {
    static func encode<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data("{}".utf8) }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
