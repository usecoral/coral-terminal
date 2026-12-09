import Compression
import Foundation

/// P8.4: GitHub's tarball of one commit (a gzip of a tar, every path under one `<owner>-<repo>-<sha>/` folder),
/// unpacked into a private folder of Coral's as the repo's root, so `PartsTool.validated` reads it as it reads any
/// repo (and copies it once more, under its own rules, before anything reads a file).
///
/// It is the same bytes the gallery checked (`site/lib/gallery/tarball.ts`): GitHub's tarball, not a clone. So, as
/// the gallery does, a repo whose `.gitattributes` uses `export-ignore` or `export-subst` is refused (the tarball
/// would differ from the repo), and two names one on a Mac's disk (`mod.json`, `Mod.json`; composed and decomposed
/// letters) are refused, so what lands is what was checked. Only what a share holds is written (`RECIPE.md`,
/// `preview.png`, `mods/`, `layouts/`, `themes/`); a link, a hard link or a device there refuses the whole tarball.
/// Nothing is run, and the sizes are capped before and after unzipping.
enum GalleryTarball {
    static let zippedMax = 24 * 1024 * 1024
    static let unzippedMax = ShareRepo.totalBytes + entriesMax * 2048
    static let entriesMax = 4000

    struct Problem: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    static let kept = [ShareRepo.recipe, ShareRepo.preview, "mods", "layouts", "themes"]

    /// Unpacks `gzipped` into a new private folder. `commit`: the commit it must be, by GitHub's own global header.
    static func unpack(_ gzipped: Data, commit: String) throws(Problem) -> ShareRepo.Staged {
        let tar = try gunzip(gzipped)
        let entries = try read(tar)
        guard entries.globalCommit == commit else {
            throw Problem("GitHub sent a different commit than \(commit.prefix(7))")
        }
        guard let staged = ShareRepo.privateFolder() else { throw Problem("Coral couldn't make a private folder to check it in") }
        do throws(Problem) {
            try write(entries.files, into: staged.url)
        } catch {
            staged.discard()
            throw error
        }
        return staged
    }

    // MARK: gzip

    /// RFC 1952, one member: the header skipped by its flags, the deflate body inflated (raw deflate is what
    /// `COMPRESSION_ZLIB` reads), at most `unzippedMax` bytes, and the trailer's size checked against what came out.
    static func gunzip(_ data: Data) throws(Problem) -> Data {
        guard data.count <= zippedMax else { throw Problem("the repo's download is over \(zippedMax / 1024 / 1024) MB") }
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { throw Problem("GitHub's download isn't a gzip") }
        let flags = bytes[3]
        var at = 10
        if flags & 4 != 0 {
            guard at + 2 <= bytes.count else { throw Problem("the download is broken") }
            at += 2 + (Int(bytes[at]) | (Int(bytes[at + 1]) << 8))
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            while at < bytes.count, bytes[at] != 0 { at += 1 }
            at += 1
        }
        if flags & 2 != 0 { at += 2 }
        guard at < bytes.count - 8 else { throw Problem("the download is broken") }
        let body = bytes[at..<(bytes.count - 8)]
        let expected = bytes[(bytes.count - 4)...].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }

        var out = Data()
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: chunk, src_ptr: buffer, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Problem("the download can't be unzipped")
        }
        defer { compression_stream_destroy(&stream) }
        var finished = false
        try body.withUnsafeBufferPointer { (source: UnsafeBufferPointer<UInt8>) throws(Problem) in
            stream.src_ptr = source.baseAddress!
            stream.src_size = source.count
            while !finished {
                stream.dst_ptr = buffer
                stream.dst_size = chunk
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(buffer, count: chunk - stream.dst_size)
                guard out.count <= unzippedMax else { throw Problem("the repo is over \(ShareRepo.totalBytes / 1024 / 1024) MB") }
                switch status {
                case COMPRESSION_STATUS_END: finished = true
                case COMPRESSION_STATUS_OK: if stream.src_size == 0 && stream.dst_size == chunk { throw Problem("the download ends early") }
                default: throw Problem("the download is broken")
                }
            }
        }
        guard out.count & 0xFFFF_FFFF == expected else { throw Problem("the download is broken") }
        return out
    }

    // MARK: tar

    enum Kind: Equatable { case file, folder, link, hardLink, other }

    struct Entry: Equatable {
        let path: String
        let kind: Kind
        let bytes: Data
    }

    struct Entries: Equatable {
        var globalCommit: String?
        var files: [Entry] = []
    }

    /// ustar with pax (`x`, and GitHub's global `g` whose `comment` is the commit) and GNU long names (`L`).
    static func read(_ tar: Data) throws(Problem) -> Entries {
        let bytes = [UInt8](tar)
        var entries = Entries()
        var pax: [String: String] = [:]
        var longName: String?
        var at = 0
        var total = 0
        var count = 0
        while at + 512 <= bytes.count {
            let header = bytes[at..<at + 512]
            if header.allSatisfy({ $0 == 0 }) { break }
            let size = try octal(header, 124, 12)
            let type = header[header.startIndex + 156]
            let start = at + 512
            guard size <= bytes.count - start else { throw Problem("the download ends early") }
            let data = Data(bytes[start..<start + size])
            at = start + (size + 511) / 512 * 512

            switch type {
            case UInt8(ascii: "g"):
                entries.globalCommit = records(data)["comment"]
                continue
            case UInt8(ascii: "x"):
                pax = records(data)
                continue
            case UInt8(ascii: "L"):
                longName = text(data[...])
                continue
            default: break
            }
            let prefix = text(header, 345, 155)
            let base = text(header, 0, 100)
            let name = pax["path"] ?? longName ?? (prefix.isEmpty ? base : "\(prefix)/\(base)")
            pax = [:]
            longName = nil

            // Every path is under GitHub's one top folder; what is under it is the repo.
            guard let slash = name.firstIndex(of: "/") else { continue }
            var path = String(name[name.index(after: slash)...])
            while path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty { continue }
            guard !path.hasPrefix("/"), path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
                throw Problem("a path in the download leaves the repo")
            }
            count += 1
            guard count <= entriesMax else { throw Problem("the repo has over \(entriesMax) files and folders") }
            let kind: Kind = switch type {
            case UInt8(ascii: "0"), 0, UInt8(ascii: "7"): .file
            case UInt8(ascii: "5"): .folder
            case UInt8(ascii: "2"): .link
            case UInt8(ascii: "1"): .hardLink
            default: .other
            }
            if kind == .file {
                total += size
                guard total <= ShareRepo.totalBytes else { throw Problem("the repo is over \(ShareRepo.totalBytes / 1024 / 1024) MB") }
            }
            entries.files.append(Entry(path: path, kind: kind, bytes: kind == .file ? data : Data()))
        }
        return entries
    }

    private static func text(_ slice: ArraySlice<UInt8>, _ start: Int, _ length: Int) -> String {
        text(slice[(slice.startIndex + start)..<(slice.startIndex + start + length)])
    }

    private static func text(_ slice: some Collection<UInt8>) -> String {
        String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func octal(_ header: ArraySlice<UInt8>, _ start: Int, _ length: Int) throws(Problem) -> Int {
        let value = text(header, start, length).trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return 0 }
        guard value.count <= 11, value.allSatisfy({ ("0"..."7").contains($0) }), let number = Int(value, radix: 8) else {
            throw Problem("a size in the download isn't a number")
        }
        return number
    }

    /// A pax header's records, "<length> key=value\n", the length in bytes.
    static func records(_ data: Data) -> [String: String] {
        let bytes = [UInt8](data)
        var out: [String: String] = [:]
        var at = 0
        while at < bytes.count {
            guard let space = bytes[at...].firstIndex(of: 0x20), space - at <= 10,
                  let length = Int(String(decoding: bytes[at..<space], as: UTF8.self)),
                  length > space - at + 1, at + length <= bytes.count else { break }
            let record = bytes[(space + 1)..<(at + length - 1)]
            if let equals = record.firstIndex(of: 0x3D), equals > record.startIndex {
                out[String(decoding: record[..<equals], as: UTF8.self)] = String(decoding: record[(equals + 1)...], as: UTF8.self)
            }
            at += length
        }
        return out
    }

    // MARK: Writing

    /// A name starting with a dot anywhere in the path: never written. Coral's check never reads one (`ShareRepo`
    /// copies none), and Coral's own `.log` or `.status.json` must not arrive written by someone else.
    static func isHidden(_ path: String) -> Bool { path.split(separator: "/").contains { $0.hasPrefix(".") } }

    /// Whether a path is part of what a share holds.
    static func isKept(_ path: String) -> Bool {
        kept.contains { path == $0 || path.hasPrefix("\($0)/") }
    }

    /// The gallery's own rules on the entries (`site/lib/gallery/repo-rules.ts`), then the kept ones written.
    static func write(_ entries: [Entry], into root: URL) throws(Problem) {
        for entry in entries where entry.kind == .file && entry.path.split(separator: "/").last == ".gitattributes" {
            let text = String(decoding: entry.bytes, as: UTF8.self)
            for word in ["export-ignore", "export-subst"] where text.contains(word) {
                throw Problem("\(entry.path) uses \(word): GitHub's download of the repo would differ from the repo")
            }
        }
        var seen: [String: String] = [:]
        for entry in entries where isKept(entry.path) && !isHidden(entry.path) {
            let key = entry.path.decomposedStringWithCanonicalMapping.lowercased()
            if let other = seen[key], other != entry.path {
                throw Problem("\(entry.path) is the same name as \(other) on a Mac's disk")
            }
            seen[key] = entry.path
            switch entry.kind {
            case .link: throw Problem("\(entry.path) is a link")
            case .hardLink: throw Problem("\(entry.path) is a second name for another file")
            case .other: throw Problem("\(entry.path) isn't a file or a folder")
            case .folder, .file: break
            }
        }
        let manager = FileManager.default
        for entry in entries where isKept(entry.path) && !isHidden(entry.path) {
            let url = root.appendingPathComponent(entry.path, isDirectory: entry.kind == .folder)
            do {
                if entry.kind == .folder {
                    try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                } else {
                    try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
                    try entry.bytes.write(to: url, options: .withoutOverwriting)
                }
            } catch {
                throw Problem("Coral couldn't unpack \(entry.path)")
            }
        }
    }
}
