#if MAKE_IT_YOURS
import CoralParts
import CryptoKit
import Foundation

/// A herdr share in a folder of a repo (`github.com/runkids/skillshare/tree/main/herdr/skillshare`), fetched without
/// the whole repo: one API call lists the folder at one commit, and each file a share holds comes from GitHub's raw
/// host at that commit, held to the size and git object id the listing gave. So a big repo whose share is a small
/// folder of it never needs the repo's download (`GalleryTarball.zippedMax`), and what lands is still exactly that
/// commit's bytes. The same rules as an unpacked tarball: only what a share holds is written (`GalleryTarball.kept`),
/// nothing hidden, a link or another repo inside refuses the whole folder, two names one on a Mac's disk are refused,
/// and the counts and sizes are capped.
enum HerdrFolder {
    typealias Problem = GalleryGitHub.Problem

    // MARK: Where the link points

    /// The commit a link's place names and the share's folder at it. The link's parts start with a ref: the repo's
    /// default branch (its newest commit), a version tag, or the whole id of a commit one of those names. Another branch is refused, as herdr
    /// shares are read from what the author shares now. The folder is the share the link is in (`shareRoot`).
    static func resolve(_ spot: HerdrShare.Input.Spot, repo: GalleryGitHub.Repo,
                        refs: GalleryRefs) throws(Problem) -> (commit: String, folder: String) {
        let parts = spot.parts
        guard let first = parts.first else { throw Problem("That GitHub link isn't a repo's: it is github.com/<owner>/<repo>") }
        let branch = repo.defaultBranch.map { $0.split(separator: "/").map(String.init) } ?? []
        let commit: String
        let rest: [String]
        if !branch.isEmpty, parts.starts(with: branch), let head = refs.head {
            (commit, rest) = (head, Array(parts.dropFirst(branch.count)))
        } else if first == "HEAD", let head = refs.head {
            // GitHub's own name for the default branch: what Coral's own link back to a share says (`HerdrBringIn.link`).
            (commit, rest) = (head, Array(parts.dropFirst()))
        } else if GalleryLink.isCommit(first.lowercased()),
                  refs.head == first.lowercased() || refs.tags.values.contains(first.lowercased()) {
            // Only a commit this repo's own refs name: GitHub serves any commit of the repo's fork network under the
            // repo's name, so a stranger's fork commit would otherwise read as this repo's owner's.
            (commit, rest) = (first.lowercased(), Array(parts.dropFirst()))
        } else if GalleryRefs.version(first) != nil, let tagged = refs.tags[first] {
            (commit, rest) = (tagged, Array(parts.dropFirst()))
        } else {
            let main = repo.defaultBranch.map { PartFinding.plain($0, limit: 60) } ?? "its default branch"
            throw Problem("That link is to \(PartFinding.plain(first, limit: 60)). Coral reads \(repo.fullName) at \(main), a version tag or a commit")
        }
        return (commit, shareRoot(rest, isFile: spot.isFile).joined(separator: "/"))
    }

    /// The share a path in a repo is in: a file's own folder, and above `mods/`, `layouts/` or `themes/` when the path
    /// is inside one (a link to a mod's folder or a layout's file reads the share that holds it). The first such part
    /// from the top: a mod may hold its own `themes/` or `layouts/`.
    static func shareRoot(_ path: [String], isFile: Bool) -> [String] {
        var parts = path
        if isFile, !parts.isEmpty { parts.removeLast() }
        if let inside = parts.firstIndex(where: { ["mods", "layouts", "themes"].contains($0) }) { parts = Array(parts[..<inside]) }
        return parts
    }

    // MARK: What to fetch

    /// One file to fetch: its path under the folder, where it goes in the private copy, its size and git object id.
    struct Planned: Equatable {
        let source: String
        let target: String
        let size: Int
        let sha: String
    }

    /// What of the folder's listing a share holds, by the tarball's rules. A folder that is one herdr mod by itself
    /// (`main.js` and `mod.json` at its top, no `mods/` or `layouts/`) is placed as `mods/<its name>/`.
    static func plan(_ tree: GalleryGitHub.Tree, folderName: String) throws(Problem) -> [Planned] {
        guard !tree.truncated else { throw Problem("the folder has more files than GitHub lists at once") }
        guard tree.entries.count <= GalleryTarball.entriesMax else {
            throw Problem("the folder has over \(GalleryTarball.entriesMax) files and folders")
        }
        let isShare = tree.entries.contains { ["mods", "layouts", "themes"].contains($0.path.split(separator: "/").first.map(String.init) ?? "") }
        let top = Set(tree.entries.filter { $0.type == "blob" && !$0.path.contains("/") }.map(\.path))
        let loneMod = !isShare && top.contains(PartFiles.manifestName) && top.contains("main.js") && PartFiles.isID(folderName)

        var planned: [Planned] = []
        var seen: [String: String] = [:]
        var total = 0
        for entry in tree.entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
                throw Problem("a path in the folder leaves it")
            }
            let target = loneMod ? "\(PartFiles.modsName)/\(folderName)/\(entry.path)" : entry.path
            guard GalleryTarball.isKept(target), !GalleryTarball.isHidden(target) else { continue }
            let key = target.decomposedStringWithCanonicalMapping.lowercased()
            if let other = seen[key], other != target { throw Problem("\(entry.path) is the same name as \(other) on a Mac's disk") }
            seen[key] = target
            switch (entry.type, entry.mode) {
            case ("tree", _): continue
            case ("blob", "120000"): throw Problem("\(entry.path) is a link")
            case ("commit", _): throw Problem("\(entry.path) is another repo inside this one")
            case ("blob", "100644"), ("blob", "100755"): break
            default: throw Problem("\(entry.path) isn't a file or a folder")
            }
            guard let size = entry.size, size >= 0, entry.sha.count == 40, entry.sha.allSatisfy(\.isHexDigit) else {
                throw Problem("GitHub's list of the folder's files can't be read")
            }
            total += size
            guard total <= ShareRepo.totalBytes else { throw Problem("the folder is over \(ShareRepo.totalBytes / 1024 / 1024) MB") }
            planned.append(Planned(source: entry.path, target: target, size: size, sha: entry.sha.lowercased()))
        }
        return planned
    }

    /// A folder of Coral mods, not herdr's: Coral installs those from the repo's own link.
    static func coralShareWords(_ fullName: String) -> String {
        "These are Coral mods. Paste github.com/\(fullName) to install them."
    }

    /// Git's id of a file's bytes: SHA-1 of `blob <size>\0` and the bytes, what a tree lists a file by.
    static func blobID(_ data: Data) -> String {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Fetching

    /// Files fetched at once.
    static let together = 6

    /// The share in `folder` of `repo` at `commit`, fetched into a private folder of Coral's and read.
    static func fetch(_ repo: GalleryGitHub.Repo, commit: String, tag: String?, folder: String,
                      using github: any HerdrFetching) async throws(HerdrShare.Problem) -> HerdrShare.Fetched {
        let shown = PartFinding.plain("\(repo.fullName)/\(folder)", limit: 120)
        let planned: [Planned]
        do throws(Problem) {
            let tree: GalleryGitHub.Tree
            do throws(Problem) {
                tree = try await github.tree(repo.fullName, commit: commit, path: folder)
            } catch {
                guard error.words == "GitHub has no such repo or commit now" else { throw error }
                throw Problem("\(shown) isn't a folder at \(commit.prefix(7))")
            }
            planned = try plan(tree, folderName: String(folder.split(separator: "/").last ?? ""))
        } catch {
            throw HerdrShare.Problem(error.words.hasPrefix(shown) ? error.words : "\(shown) can't be brought in: \(error.words)")
        }
        guard let staged = ShareRepo.privateFolder() else { throw HerdrShare.Problem("Coral couldn't make a private folder to check it in") }
        do throws(HerdrShare.Problem) {
            try await download(planned, from: repo.fullName, commit: commit, folder: folder, into: staged.url, using: github)
        } catch {
            staged.discard()
            throw error
        }
        let origin = HerdrShare.Origin.github(owner: repo.owner, repo: repo.name, commit: commit, tag: tag, at: folder)
        var read = await HerdrShare.read(folder: staged.url, origin: origin)
        // Coral's install card fetches a repo from its root: say so, rather than that this isn't a herdr share.
        if read.isEmpty, !read.coralMods.isEmpty { read.emptyWords = coralShareWords(repo.fullName) }
        return HerdrShare.Fetched(read: read, staged: staged)
    }

    /// Each planned file from GitHub's raw host, `together` at a time, held to its size and git id, written under `root`.
    private static func download(_ planned: [Planned], from fullName: String, commit: String, folder: String, into root: URL,
                                 using github: any HerdrFetching) async throws(HerdrShare.Problem) {
        var start = 0
        while start < planned.count {
            // Not now on the sheet cancels the reading's task: no more is asked of GitHub.
            guard !Task.isCancelled else { throw HerdrShare.Problem("stopped") }
            let batch = Array(planned[start..<min(start + together, planned.count)])
            start += batch.count
            let got = await withTaskGroup(of: (Planned, Result<Data, Problem>).self) { group in
                for file in batch {
                    group.addTask {
                        do throws(Problem) {
                            return (file, .success(try await github.file(fullName, commit: commit, path: "\(folder)/\(file.source)", limit: file.size)))
                        } catch {
                            return (file, .failure(error))
                        }
                    }
                }
                var all: [(Planned, Result<Data, Problem>)] = []
                for await one in group { all.append(one) }
                return all
            }
            for (file, result) in got {
                let data: Data
                switch result {
                case .success(let bytes): data = bytes
                // Past the size the listing gave: not the commit's bytes.
                case .failure(let problem) where problem.words == GalleryGitHub.tooLargeWords:
                    throw HerdrShare.Problem("GitHub sent \(file.source) with other bytes than the commit holds")
                case .failure(let problem): throw HerdrShare.Problem("\(file.source) can't be fetched: \(problem.words)")
                }
                guard data.count == file.size, blobID(data) == file.sha else {
                    throw HerdrShare.Problem("GitHub sent \(file.source) with other bytes than the commit holds")
                }
                try write(data, to: file.target, under: root)
            }
        }
    }

    private static func write(_ data: Data, to path: String, under root: URL) throws(HerdrShare.Problem) {
        let url = path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            throw HerdrShare.Problem("Coral couldn't write \(path)")
        }
    }
}
#endif
