import Darwin
import Foundation
import ImageIO

/// What `file.open` may open (docs/36 §6): a file inside the project, links followed first, of a kind that shows and
/// doesn't run: a picture, a PDF, Markdown, plain text or a video. Never an app, a script, a `.command` or anything
/// executable. The kind is read from the file's bytes, and its name must say the same kind, since the name is what
/// picks the app that opens it.
enum FileOpenCheck {
    enum Kind: String, Sendable {
        case picture, pdf, markdown, text, video
    }

    /// By the file's extension, lowercased. Nothing else is opened at all.
    static let kinds: [String: Kind] = [
        "png": .picture, "jpg": .picture, "jpeg": .picture, "gif": .picture, "heic": .picture, "webp": .picture,
        "tif": .picture, "tiff": .picture, "bmp": .picture,
        "pdf": .pdf,
        "md": .markdown, "markdown": .markdown,
        "txt": .text,
        "mp4": .video, "mov": .video, "m4v": .video,
    ]

    /// How much of a file is read to tell its kind.
    static let sniffBytes = 64 * 1024

    /// The file's real path when it may be opened, or why not.
    /// - Parameters:
    ///   - path: as the mod gave it: relative to the project, or absolute.
    ///   - roots: the folders it must be inside, real paths (the project's, the mod's own data folder).
    static func check(_ path: String, in project: String, roots: [String]) -> Result<(path: String, kind: Kind), BrokerRefusal> {
        guard !path.isEmpty, path.utf8.count <= 1024, !path.utf8.contains(0) else { return .failure(.init("not a plain path")) }
        let joined = path.hasPrefix("/") ? path : project + "/" + path
        guard let real = RealPath.of(joined) else { return .failure(.init("no such file in the project")) }
        guard roots.contains(where: { RealPath.isInside(real, $0) }) else { return .failure(.init("the file is outside the project")) }
        var info = stat()
        guard lstat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .failure(.init("not a plain file (an app or a folder is never opened)"))
        }
        guard info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) == 0 else { return .failure(.init("the file can be run, so it is not opened")) }
        let ext = (real as NSString).pathExtension.lowercased()
        guard let named = kinds[ext] else { return .failure(.init("a .\(ext.isEmpty ? "(none)" : ext) file is not a kind that opens")) }
        guard let handle = FileHandle(forReadingAtPath: real) else { return .failure(.init("the file can't be read")) }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: sniffBytes)) ?? Data()
        guard let found = kind(of: head, named: named), found == named else {
            return .failure(.init("the file's contents are not a \(named.rawValue)"))
        }
        return .success((real, named))
    }

    /// The kind the bytes are, judged for the kind the name says. Text must be UTF-8 with no NUL and no `#!` line.
    static func kind(of head: Data, named: Kind) -> Kind? {
        switch named {
        case .pdf:
            return head.starts(with: Array("%PDF-".utf8)) ? .pdf : nil
        case .video:
            // An ISO media file (MP4, QuickTime): a box whose type is `ftyp`, `moov`, `wide`, `mdat` or `free`.
            guard head.count >= 8 else { return nil }
            let type = String(decoding: head[head.startIndex + 4..<head.startIndex + 8], as: UTF8.self)
            return ["ftyp", "moov", "wide", "mdat", "free"].contains(type) ? .video : nil
        case .picture:
            guard let source = CGImageSourceCreateWithData(head as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let type = CGImageSourceGetType(source) as String? else { return nil }
            let pictures: Set<String> = ["public.png", "public.jpeg", "com.compuserve.gif", "public.heic", "public.heif",
                                         "org.webmproject.webp", "public.webp", "public.tiff", "com.microsoft.bmp"]
            return pictures.contains(type) ? .picture : nil
        case .markdown, .text:
            guard !head.contains(0), !head.starts(with: Array("#!".utf8)) else { return nil }
            // A cut at `sniffBytes` may split a character: only the last three bytes may be an unfinished one.
            let cuts = head.count == sniffBytes ? 0...3 : 0...0
            return cuts.contains(where: { String(data: Data(head.dropLast($0)), encoding: .utf8) != nil }) ? named : nil
        }
    }
}
