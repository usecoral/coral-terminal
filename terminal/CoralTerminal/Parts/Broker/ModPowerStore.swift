import CryptoKit
import CoralParts
import Foundation
import GRDB

/// A person's yes to one mod's powers in one project (docs/36 §12.3). Made only by the consent card (P2.5) or a test;
/// the broker reads it and never writes one.
struct ModGrant: Codable, Equatable, Sendable {
    /// The mod's id (its folder's name).
    var mod: String
    /// The project's folder, links resolved: the scope of the yes (§12.3: per project).
    var project: String
    /// The version the person said yes to. A newer version with the same `powersHash` keeps the grant.
    var version: String
    /// `ModGrant.hash(of:programs:)` of the powers the person saw, with the programs as pinned.
    var powersHash: String
    /// Each program a `runs` entry names, by name, and the full path it was pinned to when the person said yes
    /// (§7.3). The broker runs this path, never the name.
    var programs: [String: String]
    var grantedAt: Date

    /// What the card shows is what is hashed: the powers exactly as `mod.json` has them (keys sorted), and the full
    /// path of every program. Any change to either asks again.
    static func hash(of powers: PartPowers, programs: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var bytes = (try? encoder.encode(powers)) ?? Data()
        for (name, path) in programs.sorted(by: { $0.key < $1.key }) {
            bytes.append(contentsOf: Array("\n\(name)\0\(path)".utf8))
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// One command's consent key: its pinned path with its whole entry (argv template, mode, place, stdin, every).
    static func powerKey(of run: PartPowers.Run, programs: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let entry = (try? encoder.encode(run)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "runs\u{0}\(programs[run.argv.program] ?? "?")\u{0}\(entry)"
    }

    /// Each power on its own, as the person consents to it (the user, 2026-11-14): the card shows the first time a
    /// mod gets a power, and again only for a power it hasn't had. A command is its pinned path with its whole
    /// entry (argv template, mode, place, stdin, every), so a changed template or another program is a new power.
    static func powerKeys(of powers: PartPowers, programs: [String: String]) -> Set<String> {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var keys = Set<String>()
        for run in powers.runs { keys.insert(powerKey(of: run, programs: programs)) }
        for domain in powers.net { keys.insert("net\u{0}\(domain)") }
        for what in powers.reads { keys.insert("reads\u{0}\(what)") }
        for what in powers.writes { keys.insert("writes\u{0}\(what)") }
        for what in powers.opens { keys.insert("opens\u{0}\(what)") }
        for what in powers.agents { keys.insert("agents\u{0}\(what)") }
        if powers.notify { keys.insert("notify") }
        return keys
    }
}

extension ModGrant {
    /// The channels the card names, as consent keys (docs/39 section 4.3). Every channel it subscribes to: what another
    /// mod read can leave through this one, since any mod can at least copy to the clipboard on a press (section 1.4).
    /// Every channel it publishes on when it reads anything: what it read reaches other mods.
    static func channelKeys(of manifest: PartManifest) -> Set<String> {
        var keys = Set(manifest.channels.subscribe.map { "subscribes\u{0}\($0)" })
        if !manifest.powers.reads.isEmpty { keys.formUnion(manifest.channels.publish.map { "publishes\u{0}\($0)" }) }
        return keys
    }

    /// Every power of the mod as consent keeps it: its powers (`powerKeys(of:programs:)`) and the channels the card
    /// names (`channelKeys`).
    static func powerKeys(of manifest: PartManifest, programs: [String: String]) -> Set<String> {
        var keys = powerKeys(of: manifest.powers, programs: programs).union(channelKeys(of: manifest))
        // SW (review round 1, F4): new words, a new ask or a new mode is a new yes, never carried over.
        if let spinner = spinnerHash(of: manifest) { keys.insert("spinner\u{0}\(spinner)") }
        return keys
    }

    /// SW: a hash of the whole `spinner` object (mode, words, ask), or nil without one.
    static func spinnerHash(of manifest: PartManifest) -> String? {
        guard let spinner = manifest.spinner else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = (try? encoder.encode(spinner)) ?? Data(String(describing: spinner).utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// What a grant holds for: the powers' hash (`hash(of:programs:)`), and with any channel the card names, those
    /// channels too, so a new version that subscribes to one more asks again. A mod with none hashes as before.
    static func hash(of manifest: PartManifest, programs: [String: String]) -> String {
        let powers = hash(of: manifest.powers, programs: programs)
        let channels = channelKeys(of: manifest).sorted()
        // SW (F4): the words a yes was given for are part of it: any change to `spinner` asks again.
        let spinner = spinnerHash(of: manifest)
        guard !channels.isEmpty || spinner != nil else { return powers }
        var text = powers + "\n" + channels.joined(separator: "\n")
        if let spinner { text += "\nspinner\u{0}" + spinner }
        let bytes = Data(text.utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

extension PartManifest {
    /// Whether the card asks before it runs: a power that asks, or a channel the card names (`ModGrant.channelKeys`).
    var asksConsent: Bool { powers.asksConsent || !ModGrant.channelKeys(of: self).isEmpty }
}

/// One line of the power log (`power_use`, §12.4): every run, open and refusal, with what it was and how it ended.
/// Never the output itself, and never a text slot's words: only their length.
struct PowerUse: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case ran, failed, timedOut = "timed-out", tooLarge = "too-large", refused, started, stopped, opened
        /// `agents.send` (I3): a mod offered a send, Coral asked the person, they said no, it went in.
        case offered, asked, declined, sent
    }

    var mod: String
    /// `runs`, `opens.files`, `runs.job`, `runs.tab`, `agents.send`.
    var power: String
    /// What was asked, cut to plain words: the command as the manifest has it with each slot's value or, for text,
    /// its length (`gh pr list --limit 20`, `git commit -m <text 14>`).
    var summary: String
    var outcome: Outcome
    /// Why it was refused or failed, in plain words.
    var reason: String?
    /// Bytes of output handed back.
    var bytes: Int
    var exitCode: Int?
    var time: Date
}

/// Where grants and the power log live. The app's is `terminal.sqlite` (`TerminalDatabase`); tests use `memory`.
protocol ModPowerStore: AnyObject, Sendable {
    func grant(mod: String, project: String) -> ModGrant?
    /// Every project the mod holds a grant in, real paths (I3: Turn off everywhere takes each back).
    func grantedProjects(mod: String) -> [String]
    func save(_ grant: ModGrant)
    func revoke(mod: String, project: String?)
    /// Forgets what the mod kept and the folders picked for it: only when the mod itself is gone.
    func forgetKept(mod: String)
    /// Every mod anything is kept for (grants, consent, kept values, picked folders); nil when it can't be read.
    func modsWithData() -> Set<String>?
    /// Every power the person has said yes to for this mod, in any project (`ModGrant.powerKeys`).
    func consented(mod: String) -> Set<String>
    func addConsent(mod: String, keys: Set<String>)
    /// A project the person took this mod's yes back from: it needs the card again there, even with powers they
    /// said yes to elsewhere. A new yes there clears it.
    func isRevoked(mod: String, project: String) -> Bool
    func setRevoked(_ revoked: Bool, mod: String, project: String)
    /// Every project marked taken back for `mod` (SW2: Coral's own marks under a name no mod can have).
    func revokedProjects(mod: String) -> [String]
    /// A project where the person said Don't allow (P2.5): no yes from elsewhere carries over there, and the card
    /// doesn't ask on its own. Their Ask again, or a yes there, clears it.
    func isDenied(mod: String, project: String) -> Bool
    /// Whether the person said Don't allow for this mod in any project (SW: a typed `claude` gets no words of it).
    func isDeniedAnywhere(mod: String) -> Bool
    func setDenied(_ denied: Bool, mod: String, project: String)
    func log(_ use: PowerUse)
    /// The newest first.
    func uses(mod: String, limit: Int) -> [PowerUse]
}

/// Grants and the log in memory, for tests and builds without a database.
final class MemoryPowerStore: ModPowerStore, @unchecked Sendable {
    private let lock = NSLock()
    private var grants: [String: ModGrant] = [:]
    private var consent: [String: Set<String>] = [:]
    private var revoked: Set<String> = []
    private var denied: Set<String> = []
    private var log: [PowerUse] = []

    func grant(mod: String, project: String) -> ModGrant? { lock.withLock { grants[mod + "\n" + project] } }
    func grantedProjects(mod: String) -> [String] { lock.withLock { grants.values.filter { $0.mod == mod }.map(\.project).sorted() } }
    func save(_ grant: ModGrant) { lock.withLock { grants[grant.mod + "\n" + grant.project] = grant } }
    /// It keeps no `localStorage` or picked folders: those live in the database.
    func forgetKept(mod: String) {}
    func modsWithData() -> Set<String>? {
        lock.withLock { Set(grants.values.map(\.mod)).union(consent.keys).union((revoked.union(denied)).compactMap { $0.split(separator: "\n").first.map(String.init) }) }
    }
    func revoke(mod: String, project: String?) {
        lock.withLock {
            grants = grants.filter { $0.value.mod != mod || (project != nil && $0.value.project != project) }
            if project == nil {
                consent[mod] = nil
                revoked = revoked.filter { !$0.hasPrefix(mod + "\n") }
                denied = denied.filter { !$0.hasPrefix(mod + "\n") }
            }
        }
    }
    func consented(mod: String) -> Set<String> { lock.withLock { consent[mod] ?? [] } }
    func addConsent(mod: String, keys: Set<String>) { lock.withLock { consent[mod, default: []].formUnion(keys) } }
    func isRevoked(mod: String, project: String) -> Bool { lock.withLock { revoked.contains(mod + "\n" + project) } }
    func setRevoked(_ value: Bool, mod: String, project: String) {
        lock.withLock { if value { revoked.insert(mod + "\n" + project) } else { revoked.remove(mod + "\n" + project) } }
    }
    func revokedProjects(mod: String) -> [String] {
        lock.withLock { revoked.filter { $0.hasPrefix(mod + "\n") }.map { String($0.dropFirst(mod.count + 1)) }.sorted() }
    }
    func isDenied(mod: String, project: String) -> Bool { lock.withLock { denied.contains(mod + "\n" + project) } }
    func isDeniedAnywhere(mod: String) -> Bool { lock.withLock { denied.contains { $0.hasPrefix(mod + "\n") } } }
    func setDenied(_ value: Bool, mod: String, project: String) {
        lock.withLock { if value { denied.insert(mod + "\n" + project) } else { denied.remove(mod + "\n" + project) } }
    }
    func log(_ use: PowerUse) { lock.withLock { log.append(use) } }
    func uses(mod: String, limit: Int) -> [PowerUse] {
        lock.withLock { Array(log.filter { $0.mod == mod }.reversed().prefix(limit)) }
    }
}

// MARK: In terminal.sqlite

struct ModGrantRecord: StoreRecord {
    static let databaseTableName = "mod_grant"

    /// `<mod>\n<project>`: one grant per mod and project.
    var id: String
    var mod: String
    var project: String
    var version: String
    var powersHash: String
    /// `programs` as JSON.
    var programs: String
    var grantedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, mod, project, version, programs
        case powersHash = "powers_hash"
        case grantedAt = "granted_at"
    }
}

struct PowerUseRecord: StoreRecord {
    static let databaseTableName = "power_use"

    var id: Int64?
    var mod: String
    var power: String
    var summary: String
    var outcome: String
    var reason: String?
    var bytes: Int
    var exitCode: Int?
    var time: Date

    enum CodingKeys: String, CodingKey {
        case id, mod, power, summary, outcome, reason, bytes, time
        case exitCode = "exit_code"
    }
}

/// SQLite reads a string bound as text only up to its first NUL (GRDB binds and reads text C-style), so a consent key
/// (`agents\0spinner`) or SW2's answered mark came back cut and matched other keys (the SW2 code review, 2026-12-03; it
/// failed closed: a yes never carried over). A string holding a NUL is bound and kept as its UTF-8 bytes instead (a
/// blob, which SQLite compares byte for byte and never equal to text); every other string stays text, so rows written
/// before read and match as they did.
nonisolated enum PowerStoreText {
    static func bind(_ text: String) -> any DatabaseValueConvertible {
        text.utf8.contains(0) ? Data(text.utf8) : text
    }

    static func read(_ value: DatabaseValue) -> String? {
        switch value.storage {
        case .string(let text): text
        case .blob(let data): String(data: data, encoding: .utf8)
        default: nil
        }
    }

    static func fetchAll(_ db: Database, sql: String, arguments: StatementArguments) throws -> [String] {
        try DatabaseValue.fetchAll(db, sql: sql, arguments: arguments).compactMap(read)
    }
}

extension TerminalDatabase: ModPowerStore {
    func grant(mod: String, project: String) -> ModGrant? {
        guard let record = try? writer.read({ db in try ModGrantRecord.fetchOne(db, key: mod + "\n" + project) }) else { return nil }
        let programs = (try? JSONDecoder().decode([String: String].self, from: Data(record.programs.utf8))) ?? [:]
        return ModGrant(mod: record.mod, project: record.project, version: record.version, powersHash: record.powersHash,
                        programs: programs, grantedAt: record.grantedAt)
    }

    func grantedProjects(mod: String) -> [String] {
        (try? writer.read { db in try String.fetchAll(db, sql: "SELECT project FROM mod_grant WHERE mod = ? ORDER BY project", arguments: [mod]) }) ?? []
    }

    func save(_ grant: ModGrant) {
        let programs = String(decoding: (try? JSONEncoder().encode(grant.programs)) ?? Data("{}".utf8), as: UTF8.self)
        let record = ModGrantRecord(id: grant.mod + "\n" + grant.project, mod: grant.mod, project: grant.project,
                                    version: grant.version, powersHash: grant.powersHash, programs: programs,
                                    grantedAt: grant.grantedAt)
        try? writer.write { db in try record.save(db) }
    }

    func forgetKept(mod: String) {
        try? writer.write { db in
            try db.execute(sql: "DELETE FROM mod_store WHERE mod = ?", arguments: [mod])
            try db.execute(sql: "DELETE FROM mod_picked WHERE mod = ?", arguments: [mod])
        }
    }

    func modsWithData() -> Set<String>? {
        try? writer.read { db in
            Set(try String.fetchAll(db, sql: """
                SELECT mod FROM mod_grant UNION SELECT mod FROM mod_consent UNION SELECT mod FROM mod_revoked
                UNION SELECT mod FROM mod_denied UNION SELECT mod FROM mod_store UNION SELECT mod FROM mod_picked
                """))
        }
    }

    func revoke(mod: String, project: String?) {
        try? writer.write { db in
            var request = ModGrantRecord.filter(Column("mod") == mod)
            if let project { request = request.filter(Column("project") == project) }
            _ = try request.deleteAll(db)
            // Taken back everywhere: the next yes starts from the card again.
            if project == nil {
                try db.execute(sql: "DELETE FROM mod_consent WHERE mod = ?", arguments: [mod])
                try db.execute(sql: "DELETE FROM mod_revoked WHERE mod = ?", arguments: [mod])
                try db.execute(sql: "DELETE FROM mod_denied WHERE mod = ?", arguments: [mod])
            }
        }
    }

    func consented(mod: String) -> Set<String> {
        let rows = (try? writer.read { db in try PowerStoreText.fetchAll(db, sql: "SELECT power FROM mod_consent WHERE mod = ?", arguments: [mod]) }) ?? []
        return Set(rows)
    }

    func isRevoked(mod: String, project: String) -> Bool {
        (try? writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM mod_revoked WHERE mod = ? AND project = ?", arguments: [mod, PowerStoreText.bind(project)])
        }) .flatMap { $0 } ?? false
    }

    func revokedProjects(mod: String) -> [String] {
        (try? writer.read { db in
            try PowerStoreText.fetchAll(db, sql: "SELECT project FROM mod_revoked WHERE mod = ? ORDER BY project", arguments: [mod])
        }) ?? []
    }

    func setRevoked(_ value: Bool, mod: String, project: String) {
        try? writer.write { db in
            if value {
                try db.execute(sql: "INSERT OR IGNORE INTO mod_revoked (mod, project) VALUES (?, ?)", arguments: [mod, PowerStoreText.bind(project)])
            } else {
                try db.execute(sql: "DELETE FROM mod_revoked WHERE mod = ? AND project = ?", arguments: [mod, PowerStoreText.bind(project)])
            }
        }
    }

    func isDenied(mod: String, project: String) -> Bool {
        (try? writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM mod_denied WHERE mod = ? AND project = ?", arguments: [mod, project])
        }) .flatMap { $0 } ?? false
    }

    /// No row: false. A database error: true (fails closed: a typed `claude` gets no words of this mod).
    func isDeniedAnywhere(mod: String) -> Bool {
        do {
            let row = try writer.read { db in
                try Bool.fetchOne(db, sql: "SELECT 1 FROM mod_denied WHERE mod = ? LIMIT 1", arguments: [mod])
            }
            return row ?? false
        } catch {
            return true
        }
    }

    func setDenied(_ value: Bool, mod: String, project: String) {
        try? writer.write { db in
            if value {
                try db.execute(sql: "INSERT OR IGNORE INTO mod_denied (mod, project) VALUES (?, ?)", arguments: [mod, project])
            } else {
                try db.execute(sql: "DELETE FROM mod_denied WHERE mod = ? AND project = ?", arguments: [mod, project])
            }
        }
    }

    func addConsent(mod: String, keys: Set<String>) {
        try? writer.write { db in
            for key in keys {
                try db.execute(sql: "INSERT OR IGNORE INTO mod_consent (mod, power) VALUES (?, ?)", arguments: [mod, PowerStoreText.bind(key)])
            }
        }
    }

    func log(_ use: PowerUse) {
        let record = PowerUseRecord(id: nil, mod: use.mod, power: use.power, summary: use.summary, outcome: use.outcome.rawValue,
                                    reason: use.reason, bytes: use.bytes, exitCode: use.exitCode, time: use.time)
        try? writer.write { db in
            try record.insert(db)
            // The log is kept to its newest rows: a mod that runs every 10 s writes about 9,000 a day. Per mod too, so
            // one mod's flood can't push out every other mod's history.
            try db.execute(sql: "DELETE FROM power_use WHERE id <= ?", arguments: [db.lastInsertedRowID - Self.powerUseRows])
            try db.execute(sql: """
                DELETE FROM power_use WHERE mod = ? AND id <= (SELECT id FROM power_use WHERE mod = ? ORDER BY id DESC LIMIT 1 OFFSET ?)
                """, arguments: [use.mod, use.mod, Self.powerUseRowsPerMod])
        }
    }

    static let powerUseRows: Int64 = 200_000
    static let powerUseRowsPerMod = 20_000

    func uses(mod: String, limit: Int) -> [PowerUse] {
        let records = (try? writer.read { db in
            try PowerUseRecord.filter(Column("mod") == mod).order(Column("id").desc).limit(limit).fetchAll(db)
        }) ?? []
        return records.map {
            PowerUse(mod: $0.mod, power: $0.power, summary: $0.summary, outcome: PowerUse.Outcome(rawValue: $0.outcome) ?? .failed,
                     reason: $0.reason, bytes: $0.bytes, exitCode: $0.exitCode, time: $0.time)
        }
    }
}
