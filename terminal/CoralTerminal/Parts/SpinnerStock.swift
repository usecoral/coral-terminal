import CoralParts
import Darwin
import Foundation

/// SW · each mod's stock of fresh working words (docs/36 §6.2 4): up to 100 cleaned words per mod, in a file of its own
/// in Coral's own Application Support folder (`spinner/<mod>.json`, the folder 0700, the file 0600, written atomically,
/// refused when a link or someone else's), never in the Config folder, which agents write. What it reads back is
/// cleaned again (`SpinnerWords.clean`), so a word put in the file by anyone else still keeps every rule.
///
/// Each word is shown once before any is shown again: a start takes up to 12 not yet seen and marks them seen.
nonisolated struct SpinnerStock: Sendable {
    let folder: URL

    /// `~/Library/Application Support/Coral Terminal/spinner`, beside (never inside) `Config`.
    static let `default` = SpinnerStock(folder: AgentGuard.appSupportFolder.appendingPathComponent("spinner", isDirectory: true))

    /// What the file holds.
    struct Kept: Codable, Equatable, Sendable {
        /// Oldest first.
        var words: [String] = []
        /// The words already shown.
        var seen: [String] = []
        /// When Coral last asked for more for this mod (an ask that started), answered or not: at most once an hour.
        var askedAt: Date?
        /// Asks in a row that kept no word (review round 1, F5): the next waits 1 h, then 4 h, then 24 h.
        var failures: Int?

        /// Adds fresh words after the ones kept (cleaned, those already there out). Over 100, the seen ones go first,
        /// oldest first, then the oldest. Returns how many were new.
        @discardableResult
        mutating func add(_ fresh: [String]) -> Int {
            let known = Set(words.map { $0.lowercased() })
            let new = SpinnerWords.clean(fresh, limit: SpinnerWords.stockMax).filter { !known.contains($0.lowercased()) }
            words += new
            var over = words.count - SpinnerWords.stockMax
            if over > 0 {
                let shown = Set(seen)
                words.removeAll { word in
                    guard over > 0, shown.contains(word) else { return false }
                    over -= 1
                    return true
                }
                if over > 0 { words.removeFirst(over) }
            }
            let present = Set(words)
            seen = seen.filter { present.contains($0) }
            return new.count
        }

        /// Marks these words seen, the ones it holds.
        mutating func markSeen(_ shown: [String]) {
            let present = Set(words), already = Set(seen)
            seen += Set(shown).filter { present.contains($0) && !already.contains($0) }.sorted()
        }

        var unseen: [String] {
            let shown = Set(seen)
            return words.filter { !shown.contains($0) }
        }
    }

    /// A stock file is never larger than this; a larger one reads as empty.
    static let maxBytes = 64 * 1024

    init(folder: URL) {
        self.folder = folder.standardizedFileURL
    }

    /// The mod's file, or nil for an id that is no plain folder name.
    func url(_ mod: String) -> URL? {
        guard PartFiles.isID(mod) else { return nil }
        return folder.appendingPathComponent("\(mod).json", isDirectory: false)
    }

    /// The mod's stock, cleaned again: empty when there is none, or the file is unsafe, too large or not Coral's JSON.
    func read(_ mod: String) -> Kept {
        guard let url = url(mod), (try? SecureFiles.checkFolderIfPresent(folder)) == true,
              let data = Self.readBounded(url), let kept = try? Self.decoder.decode(Kept.self, from: data) else { return Kept() }
        let words = SpinnerWords.clean(kept.words, limit: SpinnerWords.stockMax)
        let present = Set(words)
        return Kept(words: words, seen: kept.seen.filter { present.contains($0) }, askedAt: kept.askedAt,
                    failures: kept.failures.map { min(max(0, $0), 100) })
    }

    /// The file's bytes (review round 1, H4): opened with no link followed and without waiting on a pipe, checked to be
    /// a regular file of this user's no larger than `maxBytes` on the open descriptor, and read up to one byte past
    /// that. Nil for anything else.
    static func readBounded(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= off_t(maxBytes) else { return nil }
        let capacity = maxBytes + 1
        var buffer = [UInt8](repeating: 0, count: capacity)
        var total = 0
        while total < capacity {
            let got = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + total, capacity - total) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            total += got
        }
        guard total <= maxBytes else { return nil }
        return Data(buffer.prefix(total))
    }

    func write(_ mod: String, _ kept: Kept) throws {
        guard let url = url(mod) else { throw AgentGuardError.unsafe(mod) }
        try SecureFiles.checkFolderIfPresent(folder)
        _ = try SecureFiles.checkFile(url)
        try SecureFiles.ensureFolder(folder, createParents: true)
        var tidy = kept
        tidy.words = SpinnerWords.clean(kept.words, limit: SpinnerWords.stockMax)
        let present = Set(tidy.words)
        tidy.seen = Array(Set(kept.seen.filter { present.contains($0) })).sorted()
        try SecureFiles.writeAtomically(try Self.encoder.encode(tidy), to: url)
    }

    /// Up to `count` words not seen yet, oldest first, marked seen. Fewer when the stock is short.
    func take(_ mod: String, count: Int) -> [String] {
        var kept = read(mod)
        let taken = Array(kept.unseen.prefix(max(0, count)))
        guard !taken.isEmpty else { return [] }
        kept.seen += taken
        try? write(mod, kept)
        return taken
    }

    /// Up to `count` unseen words, left unseen: what a `claude` typed in a Terminal tab gets.
    func peek(_ mod: String, count: Int) -> [String] { Array(read(mod).unseen.prefix(max(0, count))) }

    func unseenCount(_ mod: String) -> Int { read(mod).unseen.count }

    /// Adds fresh words after the ones kept (`Kept.add`). Returns how many were new.
    @discardableResult
    func add(_ mod: String, words fresh: [String]) -> Int {
        var kept = read(mod)
        let new = kept.add(fresh)
        try? write(mod, kept)
        return new
    }

    /// Notes that Coral asked for this mod now.
    func noteAsked(_ mod: String, at time: Date) {
        var kept = read(mod)
        kept.askedAt = time
        try? write(mod, kept)
    }

    /// Forgets the mod's stock: when the mod is removed.
    func remove(_ mod: String) {
        guard let url = url(mod), (try? SecureFiles.checkFolderIfPresent(folder)) == true, (try? SecureFiles.checkFile(url)) == true else { return }
        unlink(url.path)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
