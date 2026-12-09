import CoreGraphics
import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers

/// One image pasted in a tab, kept in Coral Terminal's own folder.
struct PastedImage: Identifiable, Equatable, Sendable {
    /// The file's name without its extension.
    let id: String
    let tab: String
    /// The agent's own N ("[Image #N]"), once known.
    var number: Int?
    /// The agent session N counts in: Claude Code starts its numbers over in every session, and one tab can run
    /// several. nil while unknown.
    var session: String?
    let file: URL
    let pixelSize: CGSize
    let pastedAt: Date
    /// It went to the agent in a message (`PastedImageStore.markSent`): only then does the inspector list it. One
    /// still in the agent's draft, or taken out of it again, was never sent.
    var sent = false
    /// The message of a conversation this picture was found to be (`PastedImageStore.adopt(data:tab:at:message:)`),
    /// as a short key: reading the conversation again finds it by this, and no other message takes it.
    var message: String?
}

/// The images pasted into tabs (T5.7), on this Mac only: `<folder>/<tab id>/`, one file per image and a small
/// `index.json` with what the files can't say (each image's size, the agent's number for it once known, whether
/// it was sent). A tab's images are read from its folder the first time they are asked for, so a relaunch shows
/// the same ones. One store for the app (`app`), shared by its windows.
///
/// What comes from outside (the clipboard, the agent's own files, a session file's bytes) is only ever kept as a
/// still picture of a known kind and a bounded size (`kinds`, `Limits`), decided from its header before anything
/// is decoded. Reading the agent's files, comparing bytes and writing copies run off the main actor in the paths
/// the app uses while it shows (`refreshClaude`, `adopt(_:…)`, `saveConverted`).
@MainActor
@Observable
final class PastedImageStore {
    private nonisolated static let log = Logger(subsystem: "app.usecoral.Terminal", category: "images")

    enum SaveError: Error, Equatable {
        /// The tab's id can't name a folder (`isTabID`).
        case badTab
        /// ImageIO reads no picture in the data, or one of a kind or size that isn't kept.
        case notAnImage
        case tooLarge
        /// The folder or the file couldn't be written.
        case notSaved
        /// The tab holds as many images as it may and none of them can go (`Limits.perTab`).
        case full
    }

    struct Limits: Sendable {
        /// The largest file kept. A PNG on the clipboard is kept as it is, so this is its limit too.
        var bytes = 20 << 20
        /// The most clipboard data read to make a PNG from: a TIFF there is not compressed, so a screenshot that
        /// makes a small PNG can be several times `bytes`.
        var sourceBytes = 128 << 20
        /// Images kept per tab. Past it the oldest copies of the agent's own files go first (`evictable`).
        var perTab = 200
        /// The most pixels a picture may have, and its longest side: read from its header, before any decode. A
        /// small file can claim a picture that takes gigabytes to draw.
        var pixels = 64_000_000
        var side = 16_384

        func fits(_ size: CGSize) -> Bool {
            size.width >= 1 && size.height >= 1 && size.width <= CGFloat(side) && size.height <= CGFloat(side)
                && size.width * size.height <= CGFloat(pixels)
        }
    }

    /// How long a pasted image that was never sent is kept: after it nobody can reach it (a draft whose message
    /// box is long gone), so it is deleted when the tab's images are next read at launch.
    nonisolated static let orphanAge: TimeInterval = 7 * 24 * 3600
    /// The most new files of the agent taken in one `refreshClaude` pass.
    nonisolated static let perPass = 8

    /// The app's store: `Images` in Coral Terminal's data folder.
    static let app = PastedImageStore(
        folder: AgentGuard.appSupportFolder.appendingPathComponent("Images", isDirectory: true))

    let folder: URL
    let limits: Limits
    /// Bumped on every change, so a view that read a tab's images reads them again.
    private var revision = 0
    /// Each tab's images, oldest first, once read from its folder.
    @ObservationIgnored private var loaded: [String: [PastedImage]] = [:]
    /// The images that wait in Chat's message boxes, by id (`DraftImages` says): never dropped to make room.
    @ObservationIgnored var waiting: Set<String> = []

    /// The time, for what goes by age (`orphanAge`). Tests give their own.
    @ObservationIgnored private let now: @Sendable () -> Date

    init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }, limits: Limits = Limits()) {
        self.folder = folder.standardizedFileURL
        self.now = now
        self.limits = limits
    }

    // MARK: Reading

    /// The tab's images, oldest first.
    func images(for tab: String) -> [PastedImage] {
        _ = revision
        return load(tab)
    }

    /// The tab's images that were sent in a message, oldest first: what the inspector's Images lists.
    func sentImages(for tab: String) -> [PastedImage] {
        images(for: tab).filter(\.sent)
    }

    /// The image the agent calls N in this tab: the newest one, when several sessions used the number. Where the
    /// session is known, ask with it (`image(tab:number:session:)`), so an earlier session's image never answers.
    func image(tab: String, number: Int) -> PastedImage? {
        images(for: tab).last { $0.number == number }
    }

    /// The image `session` calls N, else one with that number whose session was never told.
    func image(tab: String, number: Int, session: String) -> PastedImage? {
        let numbered = images(for: tab).filter { $0.number == number }
        return numbered.last { $0.session == session } ?? numbered.last { $0.session == nil }
    }

    // MARK: Saving

    /// Saves clipboard image data as a PNG in the tab's folder. Throws when it isn't an image or is too large.
    /// Everything happens here and now: for a PNG that is one write; data of another kind is first written as a
    /// PNG, which `saveConverted` does off the main actor.
    func save(_ data: Data, tab: String, at date: Date = .now) throws -> PastedImage {
        guard Self.isTabID(tab) else { throw SaveError.badTab }
        let png = try Self.png(from: data, limits: limits)
        _ = load(tab)
        let image = try Self.place(png.data, size: png.size, kind: "p", ext: "png", tab: tab, at: date, in: folder)
        guard insert(image) else { throw SaveError.full }
        return image
    }

    /// `save` for clipboard data that isn't a PNG (a TIFF): made into a PNG and written off the main actor.
    func saveConverted(_ data: Data, tab: String, at date: Date = .now) async throws -> PastedImage {
        guard Self.isTabID(tab) else { throw SaveError.badTab }
        _ = load(tab)
        let (limits, folder) = (limits, folder)
        let image = try await Task.detached(priority: .userInitiated) {
            let png = try Self.png(from: data, limits: limits)
            return try Self.place(png.data, size: png.size, kind: "p", ext: "png", tab: tab, at: date, in: folder)
        }.value
        guard insert(image) else { throw SaveError.full }
        return image
    }

    /// A picture file dropped on a terminal, saved as a pasted one is (`saveConverted`): read off the main actor,
    /// at most `sourceBytes`. nil for a file that is no picture or can't be kept (too large, a link): its own path
    /// goes in then.
    func saveDropped(_ file: URL, tab: String, at date: Date = .now) async -> PastedImage? {
        guard Self.isTabID(tab),
              (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
        else { return nil }
        let limit = limits.sourceBytes
        guard let data = await Task.detached(priority: .userInitiated, operation: {
            Self.read(file, limit: limit)?.data
        }).value else { return nil }
        do {
            return try await saveConverted(data, tab: tab, at: date)
        } catch {
            ImagePaste.log.error("Couldn't save the dropped image: \(Self.brief(error), privacy: .public)")
            return nil
        }
    }

    /// Whether clipboard data is a PNG already, which `save` keeps byte for byte with one write.
    nonisolated static func isPNG(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    // MARK: Adopting

    /// Data from outside, looked at off the main actor: what kind and size of picture it is, and which of the
    /// tab's images hold these very bytes.
    struct Prepared: Sendable {
        let data: Data
        let size: CGSize
        let ext: String
        let same: Set<String>
    }

    /// Looks at `data` (header only) and compares it with the files of `images`. nil when it is no picture that
    /// is kept, or too large. Reads files: for a background thread, or a test.
    nonisolated static func prepare(_ data: Data, among images: [PastedImage], limits: Limits) -> Prepared? {
        guard data.count <= limits.bytes, let seen = inspect(data, limits: limits) else { return nil }
        return Prepared(data: data, size: seen.size, ext: seen.ext,
                        same: Set(images.filter { holds($0.file, data) }.map(\.id)))
    }

    /// Takes in the agent's own file for number N (copies it), or gives N to the pasted image it matches: the
    /// same bytes, else one whose path was handed to the agent just before the file appeared (`handed`). The same
    /// number twice changes nothing. `session`: the agent session N counts in; pass it whenever it is known,
    /// since without it a number a later session uses again can't be told from this one. `base`: the folder the
    /// file must really be in, whatever links its path goes through. Reads and writes here and now (tests, the
    /// sample); the app's own path is `refreshClaude`.
    @discardableResult
    func adopt(file: URL, number: Int, tab: String, session: String? = nil, under base: URL? = nil) -> PastedImage? {
        guard Self.isTabID(tab), number >= 0 else { return nil }
        // Known under this session already: nothing to read.
        if let session, let known = load(tab).last(where: { $0.number == number && $0.session == session }) {
            return known
        }
        guard let read = Self.read(file, limit: limits.bytes, under: base),
              let prepared = Self.prepare(read.data, among: load(tab), limits: limits) else { return nil }
        return take(prepared, written: read.modified, filedAt: nil, number: number, tab: tab, session: session)
    }

    /// Same, from bytes (a transcript's image block). `written`: when the agent got the image, if the transcript
    /// says; without it only the same bytes match a pasted image. `at`: when the message that carried it was sent,
    /// the time a new copy is filed under; it never matches anything.
    @discardableResult
    func adopt(data: Data, number: Int, tab: String, session: String? = nil, written: Date? = nil,
               at date: Date? = nil) -> PastedImage? {
        guard Self.isTabID(tab), number >= 0,
              let prepared = Self.prepare(data, among: load(tab), limits: limits) else { return nil }
        return take(prepared, written: written, filedAt: date, number: number, tab: tab, session: session)
    }

    /// The same for data already looked at (`prepare`), with a new copy written off the main actor: what the app
    /// uses while it shows.
    @discardableResult
    func adopt(_ prepared: Prepared, number: Int, tab: String, session: String?, written: Date? = nil,
               at date: Date? = nil) async -> PastedImage? {
        guard Self.isTabID(tab), number >= 0 else { return nil }
        if let known = settle(prepared, written: written, number: number, tab: tab, session: session) { return known }
        guard let copy = await placeCopy(prepared, tab: tab, at: written ?? date ?? .now) else { return nil }
        return keepCopy(copy, number: number, session: session)
    }

    /// Keeps a picture of a sent message that no number names for sure (a Codex message's, whose numbers start
    /// over in every message). It was sent, by definition, and is marked so.
    /// In this order: the image already found for `message`; the image of the tab with these very bytes; a
    /// pasted image no message has yet that is the same picture written again (`sameAgain`); else a new copy
    /// without a number, filed under `date`. Asked again for the same message it answers with the same image and
    /// writes nothing. `message`: a short key for the message's image (`TranscriptImages`), nil when there is none.
    @discardableResult
    func adopt(data: Data, tab: String, at date: Date? = nil, message: String? = nil) -> PastedImage? {
        guard Self.isTabID(tab) else { return nil }
        if let known = known(message: message, tab: tab) { return known }
        guard let prepared = Self.prepare(data, among: load(tab), limits: limits) else { return nil }
        if let found = settle(prepared, tab: tab, at: date, message: message) { return found }
        guard var copy = try? Self.place(prepared.data, size: prepared.size, kind: "a", ext: prepared.ext, tab: tab,
                                         at: date ?? .now, in: folder) else { return nil }
        copy.message = message
        copy.sent = true
        return insert(copy) ? copy : nil
    }

    /// The same for data already looked at, with a new copy written off the main actor.
    @discardableResult
    func adopt(_ prepared: Prepared, tab: String, at date: Date? = nil, message: String? = nil) async -> PastedImage? {
        guard Self.isTabID(tab) else { return nil }
        if let known = known(message: message, tab: tab) { return known }
        if let found = settle(prepared, tab: tab, at: date, message: message) { return found }
        guard var copy = await placeCopy(prepared, tab: tab, at: date ?? .now) else { return nil }
        copy.message = message
        copy.sent = true
        return insert(copy) ? copy : nil
    }

    /// The tab's image already found for a message, without reading anything.
    func known(message: String?, tab: String) -> PastedImage? {
        guard let message else { return nil }
        return load(tab).first { $0.message == message }
    }

    /// What Coral knows of an image whose path went into an agent or a terminal.
    struct Handed: Sendable {
        /// When the path went in.
        var at: Date
        /// The numbers of the agent's own image files that were there just before: a file among them was not
        /// made from this paste, whatever time it carries.
        var present: Set<Int> = []
        /// How many agent placeholders the bottom of the screen showed just before (`SentImages.sentAtReturn`).
        var placeholders: Int?
    }

    @ObservationIgnored private var handedOver: [String: Handed] = [:]

    /// The paths of `images` went into their tab's terminal now: pasted there with ⌘V, or handed over by a Chat
    /// send. The agent writes its own copy right after, and only an image handed over can be found by that file's
    /// time (one still waiting in Chat's message box never is). In memory.
    func handed(_ images: [PastedImage], at date: Date = .now, present: Set<Int> = [], placeholders: Int? = nil) {
        for image in images { handedOver[image.id] = Handed(at: date, present: present, placeholders: placeholders) }
    }

    func handedInfo(_ id: String) -> Handed? { handedOver[id] }

    // MARK: Claude Code's own files

    /// A file of the agent that couldn't be read or is no picture that is kept, as it was then: not read again
    /// until it changes.
    struct Unreadable: Hashable, Sendable {
        let path: String
        let size: Int64
        let modified: TimeInterval
    }

    @ObservationIgnored private var unreadable: Set<Unreadable> = []
    @ObservationIgnored private var refreshing: Set<String> = []
    /// When each tab's agent files were last read on a miss (`refreshClaudeIfDue`).
    @ObservationIgnored private var refreshed: [String: Date] = [:]

    /// Claude Code keeps its own copy of every image pasted in a session, named by its number
    /// (`ClaudeImageFiles`): takes in those this tab doesn't have yet, `perPass` at most. The listing, the reads,
    /// the checks and the comparing of bytes run off the main actor; what they found is applied here. A file that
    /// can't be used is remembered and left alone until it changes. Returns how many it took.
    @discardableResult
    func refreshClaude(tab: String, session: String, files: ClaudeImageFiles = ClaudeImageFiles()) async -> Int {
        guard Self.isTabID(tab), refreshing.insert(tab).inserted else { return 0 }
        defer { refreshing.remove(tab) }
        let have = load(tab)
        let known = Set(have.filter { $0.session == session }.compactMap(\.number))
        let (skip, limits) = (unreadable, limits)
        let found = await Task.detached(priority: .utility) { () -> (read: [(Int, Prepared, Date)], bad: [Unreadable]) in
            var read: [(Int, Prepared, Date)] = []
            var bad: [Unreadable] = []
            for file in files.files(session: session) where !known.contains(file.number) {
                guard read.count < Self.perPass else { break }
                let stamp = Self.stamp(file.file)
                if let stamp, skip.contains(stamp) { continue }
                guard let bytes = Self.read(file.file, limit: limits.bytes, under: files.base),
                      let prepared = Self.prepare(bytes.data, among: have, limits: limits) else {
                    if let stamp { bad.append(stamp) }
                    continue
                }
                read.append((file.number, prepared, bytes.modified))
            }
            return (read, bad)
        }.value
        if unreadable.count > 2000 { unreadable.removeAll() }
        unreadable.formUnion(found.bad)
        var taken = 0
        for (number, prepared, modified) in found.read {
            if await adopt(prepared, number: number, tab: tab, session: session, written: modified) != nil { taken += 1 }
        }
        return taken
    }

    /// `refreshClaude`, at most once a second per tab and never waited for: for the pointer over a number the
    /// tab has no image for and for a panel coming on screen, which can ask many times a second. What it finds
    /// shows when it is in.
    func refreshClaudeIfDue(tab: String, session: String, now: Date = .now,
                            files: ClaudeImageFiles = ClaudeImageFiles()) {
        if let last = refreshed[tab], abs(now.timeIntervalSince(last)) < 1 { return }
        refreshed[tab] = now
        Task { await refreshClaude(tab: tab, session: session, files: files) }
    }

    // MARK: Sent

    /// The numbers each session's sent messages carry, by tab: an image that learns its number after the message
    /// was read is sent at once. In memory; the conversation is read again after a relaunch.
    @ObservationIgnored private var sentNumbers: [String: [String: Set<Int>]] = [:]

    /// These images went to the agent in a message.
    func markSent(_ images: [PastedImage]) {
        for (tab, ids) in Dictionary(grouping: images, by: \.tab).mapValues({ Set($0.map(\.id)) }) {
            markSent(tab: tab) { ids.contains($0.id) }
        }
    }

    /// Sent messages of `session` carry images `numbers` (its transcript says so): the tab's images with those
    /// numbers in that session are sent, now or as soon as they learn their number. Claude Code's rule, where a
    /// number names one image.
    func markSent(tab: String, numbers: Set<Int>, session: String) {
        guard Self.isTabID(tab), !numbers.isEmpty else { return }
        sentNumbers[tab, default: [:]][session, default: []].formUnion(numbers)
        let ids = Set(numbers.compactMap { image(tab: tab, number: $0, session: session)?.id })
        markSent(tab: tab) { ids.contains($0.id) }
    }

    private func markSent(tab: String, where matches: (PastedImage) -> Bool) {
        var images = load(tab)
        var changed = false
        for i in images.indices where !images[i].sent && matches(images[i]) {
            images[i].sent = true
            changed = true
        }
        if changed { commit(images, tab: tab) }
    }

    /// Whether a sent message of `session` is known to carry image `number` of the tab.
    private func isSent(tab: String, number: Int, session: String?) -> Bool {
        session.flatMap { sentNumbers[tab]?[$0]?.contains(number) } ?? false
    }

    // MARK: Removing

    /// Deletes one image (the message box's "Remove image").
    func remove(_ image: PastedImage) {
        var images = load(image.tab)
        guard let i = images.firstIndex(where: { $0.id == image.id }) else { return }
        try? FileManager.default.removeItem(at: images[i].file)
        images.remove(at: i)
        handedOver[image.id] = nil
        waiting.remove(image.id)
        commit(images, tab: image.tab)
    }

    /// Deletes the tab's folder: the tab is gone for good.
    func forget(tab: String) {
        guard Self.isTabID(tab) else { return }
        let dir = folder(of: tab)
        let had = FileManager.default.fileExists(atPath: dir.path)
        loaded[tab] = nil
        refreshed[tab] = nil
        sentNumbers[tab] = nil
        guard had else { return }
        do {
            try FileManager.default.removeItem(at: dir)
        } catch {
            Self.log.error("Couldn't delete a tab's images: \(Self.brief(error), privacy: .public)")
        }
        revision += 1
    }

    /// Deletes the folders of tabs that are gone: every one not in `tabs`. The tabs that stay have their images
    /// read, which drops what was pasted long ago and never sent (`orphanAge`).
    func sweep(keeping tabs: Set<String>) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return }
        var removed = 0
        for name in names {
            let dir = folder.appendingPathComponent(name, isDirectory: true)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: dir.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            guard !tabs.contains(name) else {
                _ = load(name)
                continue
            }
            do {
                try files.removeItem(at: dir)
                loaded[name] = nil
                removed += 1
            } catch {
                Self.log.error("Couldn't delete a closed tab's images: \(Self.brief(error), privacy: .public)")
            }
        }
        guard removed > 0 else { return }
        Self.log.notice("Deleted the images of \(removed, privacy: .public) tabs that are gone")
        revision += 1
    }

    // MARK: Names

    /// Whether `tab` can name a folder of its own: one plain file-name component of ASCII letters, digits, '-',
    /// '_' and '.', not starting with a dot, so no slash and no ".." can reach a path.
    nonisolated static func isTabID(_ tab: String) -> Bool {
        let bytes = Array(tab.utf8)
        guard (1...128).contains(bytes.count), bytes[0] != UInt8(ascii: ".") else { return false }
        return bytes.allSatisfy { b in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b) || b == UInt8(ascii: "-")
                || b == UInt8(ascii: "_") || b == UInt8(ascii: ".")
        }
    }

    /// "p-1794556800123-9f8e7d6c": `p` for a paste and `a` for a copy of the agent's own file, the time in
    /// milliseconds (a paste's own, a copy's file's), and a few random characters.
    nonisolated static func time(ofID id: String) -> Date? {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "p" || parts[0] == "a", let ms = Int64(parts[1]), ms >= 0,
              !parts[2].isEmpty else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// Whether an image was pasted here by the user (and not copied from the agent's files or a conversation).
    nonisolated static func isPaste(_ image: PastedImage) -> Bool { image.id.hasPrefix("p-") }

    /// What an error is, for the log, without the path it may name: "NSCocoaErrorDomain 513", "notSaved".
    nonisolated static func brief(_ error: any Error) -> String {
        if let own = error as? SaveError { return String(describing: own) }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    private func folder(of tab: String) -> URL {
        folder.appendingPathComponent(tab, isDirectory: true)
    }

    // MARK: The tab's folder

    private nonisolated static let indexName = "index.json"

    /// What the files can't say, by image id.
    private struct Index: Codable {
        struct Entry: Codable {
            var w: Int
            var h: Int
            var n: Int?
            var s: String?
            /// Sent in a message. Absent (an index written before this was kept): not sent.
            var sent: Bool?
            /// The message of a conversation it was found to be.
            var m: String?
        }
        var images: [String: Entry] = [:]
    }

    private func load(_ tab: String) -> [PastedImage] {
        if let images = loaded[tab] { return images }
        guard Self.isTabID(tab) else { return [] }
        let images = Self.read(folder: folder(of: tab), tab: tab, limits: limits, now: now())
        loaded[tab] = images
        return images
    }

    /// The images in a tab's folder, oldest first. Only regular files named as this store names them; a file the
    /// index doesn't know (the app ended between the two writes) is measured again. Two kinds of file are deleted
    /// on the way: a picture larger than is kept (written before that was checked), so nothing is ever asked to
    /// draw it, and a paste that was never sent and is older than `orphanAge`.
    private nonisolated static func read(folder dir: URL, tab: String, limits: Limits, now: Date) -> [PastedImage] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let indexFile = dir.appendingPathComponent(indexName)
        let index = (try? Data(contentsOf: indexFile)).flatMap { try? JSONDecoder().decode(Index.self, from: $0) }
        var images: [PastedImage] = []
        var dropped = 0
        for name in names where name != indexName {
            let file = dir.appendingPathComponent(name)
            let id = file.deletingPathExtension().lastPathComponent
            guard let pasted = time(ofID: id),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let entry = index?.images[id]
            let known = entry.map { CGSize(width: $0.w, height: $0.h) }
            let measured = known ?? CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(pixelSize)
            guard let size = measured else { continue }
            let image = PastedImage(id: id, tab: tab, number: entry?.n, session: entry?.s, file: file,
                                    pixelSize: size, pastedAt: pasted, sent: entry?.sent ?? false, message: entry?.m)
            let orphan = isPaste(image) && !image.sent && now.timeIntervalSince(pasted) > orphanAge
            guard limits.fits(size), !orphan else {
                try? FileManager.default.removeItem(at: file)
                dropped += 1
                continue
            }
            images.append(image)
        }
        if dropped > 0 { log.notice("Deleted \(dropped, privacy: .public) images that are too large or were never sent") }
        return images.sorted(by: older)
    }

    private nonisolated static func older(_ a: PastedImage, _ b: PastedImage) -> Bool {
        a.pastedAt != b.pastedAt ? a.pastedAt < b.pastedAt : a.id < b.id
    }

    /// Writes one image file in the tab's folder, made when missing. Both are made with their final modes (0600,
    /// 0700), never opened up first and closed after; the file is new (`O_EXCL`) and never written through a link.
    private nonisolated static func place(_ data: Data, size: CGSize, kind: String, ext: String, tab: String,
                                          at date: Date, in folder: URL) throws -> PastedImage {
        let dir = folder.appendingPathComponent(tab, isDirectory: true)
        guard makeFolder(folder), makeFolder(dir) else { throw SaveError.notSaved }
        let ms = Int64((max(date.timeIntervalSince1970, 0) * 1000).rounded(.down))
        let id = "\(kind)-\(ms)-\(UUID().uuidString.prefix(8).lowercased())"
        let file = dir.appendingPathComponent("\(id).\(ext)")
        guard create(file, data) else { throw SaveError.notSaved }
        // The time as the name keeps it, so the next launch reads back the very same image.
        return PastedImage(id: id, tab: tab, number: nil, session: nil, file: file, pixelSize: size,
                           pastedAt: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// A folder of the store, made 0700 from the start. True when it is there afterwards as a real folder.
    private nonisolated static func makeFolder(_ url: URL) -> Bool {
        if mkdir(url.path, 0o700) == 0 { return true }
        guard errno == EEXIST else {
            if errno == ENOENT {
                // The data folder itself isn't there yet (a first run, a test's temp folder): its parents are made
                // the usual way, then this one with its mode.
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if mkdir(url.path, 0o700) == 0 || errno == EEXIST { return isFolder(url) }
            }
            log.error("Couldn't make an images folder: errno \(errno, privacy: .public)")
            return false
        }
        return isFolder(url)
    }

    private nonisolated static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// A new file with `data`, 0600 from the start. False when it exists already or can't be written whole.
    private nonisolated static func create(_ file: URL, _ data: Data) -> Bool {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            return true
        } catch {
            try? handle.close()
            unlink(file.path)
            return false
        }
    }

    /// A copy of the agent's picture, written off the main actor.
    private func placeCopy(_ prepared: Prepared, tab: String, at date: Date) async -> PastedImage? {
        _ = load(tab)
        let folder = folder
        return await Task.detached(priority: .utility) {
            try? Self.place(prepared.data, size: prepared.size, kind: "a", ext: prepared.ext, tab: tab, at: date,
                            in: folder)
        }.value
    }

    private func keepCopy(_ image: PastedImage, number: Int, session: String?) -> PastedImage? {
        var copy = image
        // Asked twice at once, the first to finish has it: the second copy isn't kept.
        if let session, let known = load(copy.tab).last(where: { $0.number == number && $0.session == session }) {
            try? FileManager.default.removeItem(at: copy.file)
            return known
        }
        copy.number = number
        copy.session = session
        copy.sent = isSent(tab: copy.tab, number: number, session: session)
        return insert(copy) ? copy : nil
    }

    /// Adds a written image to its tab. Past the cap the oldest images that may go are dropped (`evictable`);
    /// when none may, the new one is not kept (its file is deleted) and this is false.
    private func insert(_ image: PastedImage) -> Bool {
        var images = load(image.tab)
        let over = images.count + 1 - limits.perTab
        if over > 0 {
            let going = Self.evictable(images, waiting: waiting, now: now()).prefix(over)
            guard going.count == over else {
                try? FileManager.default.removeItem(at: image.file)
                Self.log.notice("A tab holds as many images as it may; a new one was not kept")
                return false
            }
            let gone = Set(going.map(\.id))
            for old in going { try? FileManager.default.removeItem(at: old.file) }
            images.removeAll { gone.contains($0.id) }
        }
        images.append(image)
        images.sort(by: Self.older)
        commit(images, tab: image.tab)
        return true
    }

    /// The images that may be dropped to make room, in the order they go. Never one that waits in Chat's message
    /// box, nor a paste that wasn't sent yet and is younger than `orphanAge` (it may still be in the agent's
    /// draft). First the copies of the agent's own files that were sent, oldest first: the conversation still has
    /// them. Then its other copies, then sent pastes, then pastes long abandoned.
    nonisolated static func evictable(_ images: [PastedImage], waiting: Set<String>, now: Date) -> [PastedImage] {
        func rank(_ image: PastedImage) -> Int? {
            if waiting.contains(image.id) { return nil }
            switch (isPaste(image), image.sent) {
            case (false, true): return 0
            case (false, false): return 1
            case (true, true): return 2
            case (true, false): return now.timeIntervalSince(image.pastedAt) > orphanAge ? 3 : nil
            }
        }
        return images.compactMap { image in rank(image).map { (rank: $0, image: image) } }
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : older($0.image, $1.image) }
            .map(\.image)
    }

    private func commit(_ images: [PastedImage], tab: String) {
        loaded[tab] = images
        writeIndex(images, tab: tab)
        revision += 1
    }

    /// The index, written whole to a new 0600 file beside it and moved into place: never readable by others for
    /// a moment, and never half written.
    private func writeIndex(_ images: [PastedImage], tab: String) {
        let dir = folder(of: tab)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        var index = Index()
        for image in images {
            index.images[image.id] = Index.Entry(w: Int(image.pixelSize.width), h: Int(image.pixelSize.height),
                                                 n: image.number, s: image.session, sent: image.sent ? true : nil,
                                                 m: image.message)
        }
        let file = dir.appendingPathComponent(Self.indexName)
        let fresh = dir.appendingPathComponent(".index-\(UUID().uuidString.prefix(8)).tmp")
        guard let data = try? JSONEncoder().encode(index), Self.create(fresh, data),
              rename(fresh.path, file.path) == 0 else {
            unlink(fresh.path)
            // The images stay; a number lost here comes back the next time the agent's file is found.
            Self.log.error("Couldn't write a tab's image index: errno \(errno, privacy: .public)")
            return
        }
    }

    // MARK: Matching

    /// How long before the agent wrote its file a path may have gone in and still be that image. A second of
    /// slack the other way, for a file system that keeps whole seconds.
    private nonisolated static let window: ClosedRange<TimeInterval> = -1...10
    /// How long before a message a paste may have gone in and still be that message's picture (`sameAgain`).
    private nonisolated static let messageWindow: ClosedRange<TimeInterval> = -5...600

    /// Whether `again` can be the picture `original` written again by the agent: the same size, or the same shape
    /// (sides in the same proportion within 1%) and no larger. An agent scales a large picture down and may
    /// write it as another kind of file; it never makes it bigger or another shape.
    nonisolated static func sameAgain(_ original: CGSize, _ again: CGSize) -> Bool {
        guard original.width > 0, original.height > 0, again.width > 0, again.height > 0 else { return false }
        if original == again { return true }
        guard again.width <= original.width, again.height <= original.height else { return false }
        let a = original.width / original.height, b = again.width / again.height
        return abs(a - b) <= 0.01 * max(a, b)
    }

    /// Gives number N to the image `prepared` is, when the tab has it: the same number already (under the same
    /// session, or the same picture where a session was never told), the same bytes, or the pasted image this
    /// file was made from. That last one only by all of: the image's path was handed to the agent (`handed`), the
    /// file wasn't there before that, it is that picture written again (`sameAgain`), and it was written in the
    /// seconds after. Among several, the one handed over closest to the file's time. nil: the tab has no such
    /// image, and a copy is to be kept.
    private func settle(_ prepared: Prepared, written: Date?, number: Int, tab: String, session: String?) -> PastedImage? {
        var images = load(tab)
        if let i = images.lastIndex(where: { image in
            image.number == number && ((session != nil && image.session == session)
                                       || ((image.session == nil || session == nil) && prepared.same.contains(image.id)))
        }) {
            if images[i].session == nil, let session {
                images[i].session = session
                if isSent(tab: tab, number: number, session: session) { images[i].sent = true }
                commit(images, tab: tab)
            }
            return images[i]
        }
        let unnumbered = images.indices.filter { images[$0].number == nil }
        var match = unnumbered.first { prepared.same.contains(images[$0].id) }
        if match == nil, let written {
            match = unnumbered.compactMap { i -> (index: Int, apart: TimeInterval)? in
                guard Self.isPaste(images[i]), let handed = handedOver[images[i].id], !handed.present.contains(number),
                      Self.sameAgain(images[i].pixelSize, prepared.size) else { return nil }
                let after = written.timeIntervalSince(handed.at)
                return Self.window.contains(after) ? (i, abs(after)) : nil
            }.min { $0.apart < $1.apart }?.index
        }
        guard let match else { return nil }
        images[match].number = number
        images[match].session = session
        if isSent(tab: tab, number: number, session: session) { images[match].sent = true }
        handedOver[images[match].id] = nil
        commit(images, tab: tab)
        return images[match]
    }

    private func take(_ prepared: Prepared, written: Date?, filedAt: Date?, number: Int, tab: String,
                      session: String?) -> PastedImage? {
        if let known = settle(prepared, written: written, number: number, tab: tab, session: session) { return known }
        guard let copy = try? Self.place(prepared.data, size: prepared.size, kind: "a", ext: prepared.ext, tab: tab,
                                         at: written ?? filedAt ?? .now, in: folder) else { return nil }
        return keepCopy(copy, number: number, session: session)
    }

    /// The tab's image a message's picture is, without a number to go by: the one with these very bytes, else a
    /// pasted image no message has yet whose path went in during the ten minutes before the message and that is
    /// this picture written again; the latest such one. It is tied to the message. nil: none, keep a copy.
    private func settle(_ prepared: Prepared, tab: String, at date: Date?, message: String?) -> PastedImage? {
        var images = load(tab)
        var match = images.firstIndex { prepared.same.contains($0.id) }
        if match == nil, let date {
            match = images.indices.compactMap { i -> (index: Int, before: TimeInterval)? in
                guard Self.isPaste(images[i]), images[i].message == nil, images[i].number == nil,
                      Self.sameAgain(images[i].pixelSize, prepared.size) else { return nil }
                let before = date.timeIntervalSince(handedOver[images[i].id]?.at ?? images[i].pastedAt)
                return Self.messageWindow.contains(before) ? (i, before) : nil
            }.min { $0.before < $1.before }?.index
        }
        guard let match else { return nil }
        let tie = images[match].message == nil && message != nil
        if tie || !images[match].sent {
            if tie { images[match].message = message }
            images[match].sent = true
            commit(images, tab: tab)
        }
        return images[match]
    }

    /// Whether the file holds exactly `data`. The sizes are compared first, so a different image is never read.
    nonisolated static func holds(_ file: URL, _ data: Data) -> Bool {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard size == data.count else { return false }
        return (try? Data(contentsOf: file)) == data
    }

    /// A file's path, size and time, to know it again without reading it.
    private nonisolated static func stamp(_ file: URL) -> Unreadable? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return Unreadable(path: file.path, size: Int64(info.st_size), modified: modified)
    }

    /// A regular file's bytes and when it was written. The agent's folder is not Coral's own, so: never through a
    /// link at the file itself (`O_NOFOLLOW`), never a file that has another name somewhere (a hard link), never
    /// past `limit`, and with `base` given only a file that really lies under it once every link in its path is
    /// followed (a linked `images` folder would lead anywhere).
    nonisolated static func read(_ file: URL, limit: Int, under base: URL? = nil) -> (data: Data, modified: Date)? {
        if let base {
            guard let root = real(base.path), let own = real(file.path),
                  own.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_size > 0,
              info.st_size <= limit, let data = try? handle.read(upToCount: limit + 1), data.count <= limit
        else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return (data, Date(timeIntervalSince1970: modified))
    }

    /// The path with every link in it followed, as the system resolves it. nil when it leads nowhere.
    private nonisolated static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: ImageIO

    /// The picture's size in pixels as it shows, a turned photo's sides swapped. nil when ImageIO reads none.
    /// From the file's header: nothing is decoded.
    private nonisolated static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let turned = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue).map { (5...8).contains($0) }
        return turned == true ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The kinds of picture kept, by ImageIO's own name for each: still raster images. ImageIO reads more (a PDF's
    /// page, an SVG, a camera's raw file, a film of frames), and none of that is a pasted screenshot.
    nonisolated static let kinds: Set<String> = [
        "public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.tiff", "public.heic",
        "public.heif", "com.microsoft.bmp",
    ]

    /// What ImageIO makes of `data`: its size, and the extension its kind of file goes by. nil when it reads no
    /// picture there, one of a kind that isn't kept (`kinds`), or one with more pixels than are kept
    /// (`Limits.fits`). Only the header is read, so a picture that would take gigabytes to draw costs nothing here
    /// and is never drawn anywhere.
    private nonisolated static func inspect(_ data: Data, limits: Limits) -> (size: CGSize, ext: String, source: CGImageSource)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let name = CGImageSourceGetType(source) as String?, kinds.contains(name),
              let size = pixelSize(source), limits.fits(size), let type = UTType(name) else { return nil }
        return (size, type.preferredFilenameExtension ?? "img", source)
    }

    /// The data as a PNG and its size in pixels. A PNG is kept byte for byte, so the agent's own copy of a small
    /// one is the same file; anything else ImageIO reads (the clipboard's TIFF) is written as one, which decodes
    /// the whole picture: off the main actor where the app does it (`saveConverted`).
    nonisolated static func png(from data: Data, limits: Limits = Limits()) throws -> (data: Data, size: CGSize) {
        guard data.count <= limits.sourceBytes else { throw SaveError.tooLarge }
        guard let seen = inspect(data, limits: limits) else { throw SaveError.notAnImage }
        if seen.ext == "png" {
            guard data.count <= limits.bytes else { throw SaveError.tooLarge }
            return (data, seen.size)
        }
        let out = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(seen.source, 0, nil),
              let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { throw SaveError.notAnImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw SaveError.notAnImage }
        guard out.length <= limits.bytes else { throw SaveError.tooLarge }
        return (out as Data, CGSize(width: image.width, height: image.height))
    }
}
