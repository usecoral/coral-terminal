import Foundation

/// A version of Coral Terminal as it runs: "0.2.16" and its build, 40. Newer is a higher version, then a higher build.
struct AppVersion: Comparable, Codable, Sendable {
    let version: String
    let build: Int

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        switch lhs.version.compare(rhs.version, options: .numeric) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs.build < rhs.build
        }
    }

    /// This process's, from its Info.plist; nil when it has none (the tests' host has one).
    static var running: AppVersion? {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        return AppVersion(version: version, build: Int(info?["CFBundleVersion"] as? String ?? "") ?? 0)
    }
}

/// When the "Rate Coral Terminal" card shows (Figma RV1, RV2). Pure: the state goes in, the decisions come out, and
/// `RatingStore` keeps the state in the app's own defaults.
///
/// - The first launch ever only notes the install and the version: no card.
/// - A launch of a newer version than the last one that ran is an update: What's new (RV1) once, when Settings says so.
/// - The stars (RV2) follow it only when Coral Terminal was installed 7 days ago or more, nothing asked in the last
///   60 days, "Don't ask again" was never pressed, and no crash was seen since the version before this one started.
///   Showing them counts as asking.
/// - Help › Rate Coral Terminal… and ⌘K open the stars whatever this says.
struct RatingSchedule: Equatable, Sendable {
    /// The version that ran last.
    var lastVersion: AppVersion?
    /// When Coral Terminal first ran with this schedule.
    var installedAt: Date?
    /// When `lastVersion` started running.
    var versionSince: Date?
    /// When the stars last showed.
    var lastAsked: Date?
    /// "Don't ask again" was pressed: the stars never show on their own again.
    var neverAsk = false
    /// When a crash was last seen: asked about (`CrashAsk`), or found at launch as a run that never quit.
    var lastCrash: Date?
    /// A run is under way: set at launch, cleared when the app quits. Still set at the next launch, the last run
    /// ended without quitting (a crash, a force quit, power lost), which counts as a crash for the stars, whatever
    /// Settings › Privacy › Crash reports says. Kept on the Mac only, never sent.
    var running = false

    static let installWait: TimeInterval = 7 * 24 * 3600
    static let askGap: TimeInterval = 60 * 24 * 3600

    /// What this launch is.
    enum Launch: Equatable, Sendable {
        /// The first launch ever: nothing shows.
        case first
        /// The same version as last time, or an older one: nothing shows.
        case same
        /// A newer version than last time. `previousSince` is when the version before it started running.
        case updated(from: AppVersion, previousSince: Date?)
    }

    /// How the card opens.
    enum Way: Equatable, Sendable {
        /// On its own after an update.
        case update(previousSince: Date?)
        /// Help › Rate Coral Terminal… or ⌘K.
        case asked
    }

    /// Where the card starts.
    enum Opening: Equatable, Sendable {
        /// RV1: "Updated to …".
        case whatsNew
        /// RV2: the stars.
        case stars
    }

    /// Notes this launch's version and says what it is.
    /// `existingSince`: when the app's data folder was made, if that was before this run. With no version noted yet,
    /// it tells a person who used a build from before the card (0.2.17 and older) from a fresh install: theirs is an
    /// update, and their install date is the folder's.
    mutating func launch(_ version: AppVersion, now: Date, existingSince: Date? = nil) -> Launch {
        if running { lastCrash = now }
        running = true
        if lastVersion == nil, let existingSince {
            lastVersion = version
            installedAt = installedAt ?? existingSince
            versionSince = now
            return .updated(from: version, previousSince: existingSince)
        }
        guard let last = lastVersion else {
            lastVersion = version
            installedAt = installedAt ?? now
            versionSince = now
            return .first
        }
        // The same version, or an older one: what ran last stays the mark, so going back and forward again isn't
        // an update twice.
        guard last < version else { return .same }
        let previousSince = versionSince
        lastVersion = version
        versionSince = now
        if installedAt == nil { installedAt = previousSince ?? now }
        return .updated(from: last, previousSince: previousSince)
    }

    /// The app quits on its own terms.
    mutating func quit() { running = false }

    /// Where the card opens, or nil when it doesn't. `whatsNewOn` is Settings › General › Show what's new after updates;
    /// `crashed` is a crash this launch already knows of (one waiting to be asked about, or asked about).
    func opening(_ way: Way, now: Date, whatsNewOn: Bool, crashed: Bool) -> Opening? {
        switch way {
        case .asked:
            return .stars
        case .update(let previousSince):
            if whatsNewOn { return .whatsNew }
            return asksAfterUpdate(now: now, previousSince: previousSince, crashed: crashed) ? .stars : nil
        }
    }

    /// Whether the stars follow an update (RV1 closing, or on their own with What's new off).
    func asksAfterUpdate(now: Date, previousSince: Date?, crashed: Bool) -> Bool {
        guard !neverAsk, !crashed, let installedAt, now.timeIntervalSince(installedAt) >= Self.installWait else { return false }
        if let lastAsked, now.timeIntervalSince(lastAsked) < Self.askGap { return false }
        // A crash seen while the version before this one ran (or since): never right after it.
        if let lastCrash, lastCrash >= (previousSince ?? .distantPast) { return false }
        return true
    }

    /// The stars showed.
    mutating func asked(now: Date) { lastAsked = now }

    /// "Don't ask again".
    mutating func stopAsking() { neverAsk = true }

    /// A crash was asked about.
    mutating func crashed(now: Date) { lastCrash = now }
}

/// The schedule in the app's own defaults (a tagged dev build's are its own, never the installed app's). Sample runs
/// keep it in memory.
@MainActor
final class RatingStore {
    static let shared = RatingStore()

    private let defaults: UserDefaults?
    private var memory = RatingSchedule()

    /// `defaults` nil keeps everything in memory.
    init(defaults: UserDefaults? = RatingStore.ownDefaults) {
        self.defaults = defaults
    }

    private enum Key {
        static let version = "rating.lastVersion"
        static let build = "rating.lastBuild"
        static let installed = "rating.installedAt"
        static let since = "rating.versionSince"
        static let asked = "rating.lastAsked"
        static let never = "rating.neverAsk"
        static let crash = "rating.lastCrash"
        static let running = "rating.running"
    }

    /// The app's own defaults, except in the unit tests, in sample runs (any `-Sample…` or `-CoralTerminalSample…`
    /// switch) and in an untagged Debug build (whose bundle id, and so defaults, are the installed app's), which never
    /// write the person's.
    static var ownDefaults: UserDefaults? {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return nil }
        #if DEBUG
        if AgentGuard.devTag == nil { return nil }
        #endif
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).keys
        if arguments.contains(where: { $0.hasPrefix("Sample") || $0.hasPrefix("CoralTerminalSample") }) { return nil }
        return .standard
    }

    var schedule: RatingSchedule {
        get {
            guard let defaults else { return memory }
            var s = RatingSchedule()
            if let version = defaults.string(forKey: Key.version) {
                s.lastVersion = AppVersion(version: version, build: defaults.integer(forKey: Key.build))
            }
            s.installedAt = defaults.object(forKey: Key.installed) as? Date
            s.versionSince = defaults.object(forKey: Key.since) as? Date
            s.lastAsked = defaults.object(forKey: Key.asked) as? Date
            s.neverAsk = defaults.bool(forKey: Key.never)
            s.lastCrash = defaults.object(forKey: Key.crash) as? Date
            s.running = defaults.bool(forKey: Key.running)
            return s
        }
        set {
            guard let defaults else {
                memory = newValue
                return
            }
            defaults.set(newValue.lastVersion?.version, forKey: Key.version)
            defaults.set(newValue.lastVersion?.build, forKey: Key.build)
            defaults.set(newValue.installedAt, forKey: Key.installed)
            defaults.set(newValue.versionSince, forKey: Key.since)
            defaults.set(newValue.lastAsked, forKey: Key.asked)
            defaults.set(newValue.neverAsk, forKey: Key.never)
            defaults.set(newValue.lastCrash, forKey: Key.crash)
            defaults.set(newValue.running, forKey: Key.running)
        }
    }

    func update(_ change: (inout RatingSchedule) -> Void) {
        var s = schedule
        change(&s)
        schedule = s
    }
}
