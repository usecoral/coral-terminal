#if MAKE_IT_YOURS
import CoralParts
import CryptoKit
import Foundation

/// P8.10 (docs/36 §17.9): herdr's own mods and layouts (`defaults/` in herdrdev/herdr-app, Apache-2.0), fetched from
/// GitHub when a layout names them (the user, 2026-12-04: fetched, never shipped in Coral). Only the files
/// `HerdrOwnPin` lists, at its one commit, each held to its pinned size and SHA-256: whatever GitHub sends, what lands
/// is the bytes Coral was checked against. They go into a private folder laid out as a share (`mods/<id>/…`,
/// `layouts/…`) and from there through the same read, check and card as any herdr mod.
enum HerdrOwn {
    struct File: Equatable, Sendable {
        /// Under `defaults/`: `mods/<id>/…` or `layouts/<name>.json`.
        let path: String
        let size: Int
        let sha256: String
    }

    static let owner = "herdrdev"
    static let repo = "herdr-app"
    static var fullName: String { "\(owner)/\(repo)" }
    static var origin: HerdrShare.Origin { .github(owner: owner, repo: repo, commit: HerdrOwnPin.commit, tag: nil) }

    /// Whether a pasted repo is herdr-app itself, whose layouts and mods live under `defaults/`.
    static func isHerdrApp(owner: String, repo: String) -> Bool {
        owner.lowercased() == Self.owner && repo.lowercased() == Self.repo
    }

    /// The mods herdr ships, by folder name.
    static let names: Set<String> = Set(HerdrOwnPin.files.compactMap(modID))

    /// Files fetched at once.
    static let together = 6

    private static func modID(_ file: File) -> String? {
        let parts = file.path.split(separator: "/")
        return parts.count >= 3 && parts[0] == "mods" ? String(parts[1]) : nil
    }

    /// The pictures of each mod a mod's code names by its whole path (`mods/workspace-chrome/x.svg`): herdr's built-ins
    /// borrow each other's icons, and `HerdrInstall.addPictures` takes them from the sibling's folder.
    static func siblings(of code: String) -> Set<String> {
        guard let pattern = try? NSRegularExpression(pattern: #"mods/([a-z0-9][a-z0-9_-]*)/"#) else { return [] }
        let found = pattern.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap {
            Range($0.range(at: 1), in: code).map { String(code[$0]) }
        }
        return Set(found).intersection(names)
    }

    struct Got {
        let copy: HerdrInstall.Copy
        let mods: [HerdrShare.Mod]
    }

    /// The mods `ids` names that herdr ships, fetched and checked, with the pictures of the siblings their code names.
    /// Throws when any file can't be fetched or isn't the pinned bytes: nothing of a partial fetch is read.
    static func mods(_ ids: [String], using github: any HerdrFetching) async throws(HerdrShare.Problem) -> Got {
        let wanted = Set(ids).intersection(names)
        guard let staged = ShareRepo.privateFolder() else { throw HerdrShare.Problem("Coral couldn't make a private folder to check them in") }
        let copy = HerdrInstall.Copy(staged)
        let own = HerdrOwnPin.files.filter { modID($0).map(wanted.contains) == true }
        try await fetch(own, into: staged.url, using: github)
        var code = ""
        for file in own where PartModules.codeEndings.contains(where: file.path.hasSuffix) {
            code += (try? String(contentsOf: staged.url.appendingPathComponent(file.path), encoding: .utf8)) ?? ""
            code += "\n"
        }
        let borrowed = siblings(of: code).subtracting(wanted)
        let pictures = HerdrOwnPin.files.filter { file in
            modID(file).map(borrowed.contains) == true && PartFiles.pictureTypes.contains((file.path as NSString).pathExtension.lowercased())
        }
        try await fetch(pictures, into: staged.url, using: github)
        let mods = wanted.sorted().map { id in
            let manifest = PartFiles.plainFile(at: staged.url.appendingPathComponent("mods/\(id)/\(PartFiles.manifestName)"), limit: PartFiles.manifestBytes)
            let object = manifest.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            return HerdrShare.Mod(id: id, title: HerdrShare.title(object?["title"]) ?? id, recipe: nil, origin: origin)
        }
        return Got(copy: copy, mods: mods)
    }

    /// herdr-app pasted: its own layouts, read as a share's. The mods they place are herdr's own, fetched on Run.
    static func layouts(using github: any HerdrFetching) async throws(HerdrShare.Problem) -> HerdrShare.Fetched {
        guard let staged = ShareRepo.privateFolder() else { throw HerdrShare.Problem("Coral couldn't make a private folder to check it in") }
        do throws(HerdrShare.Problem) {
            try await fetch(HerdrOwnPin.files.filter { $0.path.hasPrefix("layouts/") }, into: staged.url, using: github)
        } catch {
            staged.discard()
            throw error
        }
        return HerdrShare.Fetched(read: await HerdrShare.read(folder: staged.url, origin: origin), staged: staged)
    }

    /// Each file from GitHub at the pinned commit, `together` at a time, held to its size and digest, written under
    /// `root` by its pinned path (Coral's own list: no stranger's name is ever a path here).
    static func fetch(_ files: [File], into root: URL, using github: any HerdrFetching) async throws(HerdrShare.Problem) {
        for file in files where !isPlain(file.path) { throw HerdrShare.Problem("herdr's own \(file.path) isn't a path Coral writes") }
        var start = 0
        while start < files.count {
            // Not now on the sheet cancels the reading's task: no more is asked of GitHub.
            guard !Task.isCancelled else { throw HerdrShare.Problem("stopped") }
            let batch = Array(files[start..<min(start + together, files.count)])
            start += batch.count
            let got = await withTaskGroup(of: (File, Result<Data, GalleryGitHub.Problem>).self) { group in
                for file in batch {
                    group.addTask {
                        do throws(GalleryGitHub.Problem) {
                            return (file, .success(try await github.file(fullName, commit: HerdrOwnPin.commit, path: "defaults/\(file.path)", limit: file.size)))
                        } catch {
                            return (file, .failure(error))
                        }
                    }
                }
                var all: [(File, Result<Data, GalleryGitHub.Problem>)] = []
                for await one in group { all.append(one) }
                return all
            }
            for (file, result) in got {
                let data: Data
                switch result {
                case .success(let bytes): data = bytes
                case .failure(let problem): throw HerdrShare.Problem("herdr's own mods can't be fetched: \(problem.words)")
                }
                guard data.count == file.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                    throw HerdrShare.Problem("GitHub sent herdr's own \(file.path) with other bytes than Coral checked")
                }
                try write(data, to: file.path, under: root)
            }
        }
    }

    /// Two parts or more, each plain (letters, digits, `.`, `_`, `-`, `@`), none empty or hidden.
    static func isPlain(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-@".contains($0)) }
        }
    }

    private static func write(_ data: Data, to path: String, under root: URL) throws(HerdrShare.Problem) {
        guard isPlain(path) else { throw HerdrShare.Problem("herdr's own \(path) isn't a path Coral writes") }
        let parts = path.split(separator: "/").map(String.init)
        let url = parts.reduce(root) { $0.appendingPathComponent($1) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            throw HerdrShare.Problem("Coral couldn't write herdr's own \(path)")
        }
    }
}
#endif
