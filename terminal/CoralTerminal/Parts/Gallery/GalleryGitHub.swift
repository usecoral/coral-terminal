import CoralParts
import Foundation

/// P8.4: what Coral asks GitHub when it installs or updates from the gallery, with no token and no cookie:
/// which repo an id is now (the API, once per install or update), the repo's versions (git's ref list, not the API),
/// and one commit's tarball (the download the gallery checked). Each answer is capped in size and time.
protocol GalleryFetching: Sendable {
    func repo(id: Int64) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo
    func refs(_ fullName: String) async throws(GalleryGitHub.Problem) -> GalleryRefs
    func tarball(_ fullName: String, commit: String) async throws(GalleryGitHub.Problem) -> Data
}

/// P8.8: what bringing a herdr share in asks besides: a repo by the name a person pasted, not by the gallery's id.
protocol HerdrFetching: GalleryFetching {
    func repo(owner: String, name: String) async throws(GalleryGitHub.Problem) -> GalleryGitHub.Repo
    /// P8.10: one file of a repo at one commit, at most `limit` bytes (herdr's own mods, `HerdrOwn`).
    func file(_ fullName: String, commit: String, path: String, limit: Int) async throws(GalleryGitHub.Problem) -> Data
}

extension HerdrFetching {
    func file(_ fullName: String, commit: String, path: String, limit: Int) async throws(GalleryGitHub.Problem) -> Data {
        throw GalleryGitHub.Problem("GitHub has no such repo or commit now")
    }
}

struct GalleryGitHub: GalleryFetching, HerdrFetching {
    struct Problem: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    /// A repo as GitHub names it now.
    struct Repo: Equatable, Sendable {
        let id: Int64
        let owner: String
        let name: String
        let isPrivate: Bool
        /// GitHub's topics (`herdr-layout`, `coral-mod`…) and default branch, read only by name (`repo(owner:name:)`).
        var topics: [String] = []
        var defaultBranch: String?
        var fullName: String { "\(owner)/\(name)" }
    }

    static let refsMax = 1024 * 1024
    static let repoMax = 256 * 1024

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.httpAdditionalHeaders = ["User-Agent": "Coral-Terminal"]
        return URLSession(configuration: configuration)
    }()

    func repo(id: Int64) async throws(Problem) -> Repo {
        let data = try await get("https://api.github.com/repositories/\(id)", limit: Self.repoMax,
                                 headers: ["Accept": "application/vnd.github+json"])
        struct Answer: Decodable {
            struct Owner: Decodable { let login: String }
            let id: Int64
            let name: String
            let owner: Owner
            let `private`: Bool
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.id == id,
              GalleryLink.isOwner(answer.owner.login), GalleryLink.isRepoName(answer.name) else {
            throw Problem("GitHub's answer about the repo can't be read")
        }
        return Repo(id: answer.id, owner: answer.owner.login, name: answer.name, isPrivate: answer.private)
    }

    /// A repo by its name (P8.8), through the same capped HTTPS-only read. A renamed repo answers with its new name.
    func repo(owner: String, name: String) async throws(Problem) -> Repo {
        guard GalleryLink.isOwner(owner), GalleryLink.isRepoName(name) else { throw Problem("That isn't a GitHub repo's name") }
        let data = try await get("https://api.github.com/repos/\(owner)/\(name)", limit: Self.repoMax,
                                 headers: ["Accept": "application/vnd.github+json"])
        struct Answer: Decodable {
            struct Owner: Decodable { let login: String }
            let id: Int64
            let name: String
            let owner: Owner
            let `private`: Bool
            let topics: [String]?
            let default_branch: String?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.id > 0,
              GalleryLink.isOwner(answer.owner.login), GalleryLink.isRepoName(answer.name) else {
            throw Problem("GitHub's answer about the repo can't be read")
        }
        let topics = (answer.topics ?? []).filter { $0.count <= 50 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
        return Repo(id: answer.id, owner: answer.owner.login, name: answer.name, isPrivate: answer.private,
                    topics: Array(topics.prefix(20)), defaultBranch: answer.default_branch.map { PartFinding.plain($0, limit: 100) })
    }

    func refs(_ fullName: String) async throws(Problem) -> GalleryRefs {
        let data = try await get("https://github.com/\(fullName).git/info/refs?service=git-upload-pack", limit: Self.refsMax)
        guard let refs = GalleryRefs.parse(data) else { throw Problem("GitHub's list of the repo's versions can't be read") }
        return refs
    }

    func tarball(_ fullName: String, commit: String) async throws(Problem) -> Data {
        try await get("https://codeload.github.com/\(fullName)/tar.gz/\(commit)", limit: GalleryTarball.zippedMax)
    }

    /// GitHub's raw file host, which serves a commit's file as it is: no API, so no hourly cap for a mod's few dozen.
    static let rawHost = "raw.githubusercontent.com"

    func file(_ fullName: String, commit: String, path: String, limit: Int) async throws(Problem) -> Data {
        let plain = { (text: String) in !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-/@".contains($0)) } }
        guard plain(fullName), commit.count == 40, commit.allSatisfy(\.isHexDigit), plain(path), !path.contains("..") else {
            throw Problem("Coral couldn't make GitHub's address")
        }
        return try await get("https://\(Self.rawHost)/\(fullName)/\(commit)/\(path)", limit: limit)
    }

    /// GitHub's own hosts: github.com, its subdomains, and its raw file host by that exact name.
    static func isGitHub(_ host: String) -> Bool {
        host == "github.com" || host.hasSuffix(".github.com") || host == rawHost
    }

    /// One GET, over HTTPS only (a redirect elsewhere is refused), the body read up to `limit` bytes.
    private func get(_ address: String, limit: Int, headers: [String: String] = [:]) async throws(Problem) -> Data {
        guard let url = URL(string: address) else { throw Problem("Coral couldn't make GitHub's address") }
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await Self.session.bytes(for: request, delegate: HTTPSOnly())
        } catch {
            throw Problem("GitHub can't be reached")
        }
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              http.url?.host.map(Self.isGitHub) == true else {
            throw Problem("GitHub sent Coral somewhere else")
        }
        switch http.statusCode {
        case 200: break
        case 404: throw Problem("GitHub has no such repo or commit now")
        case 403, 429: throw Problem("GitHub asked Coral to wait: try again in a few minutes")
        default: throw Problem("GitHub answered \(http.statusCode)")
        }
        if http.expectedContentLength > limit { throw Problem("GitHub's answer is larger than Coral reads") }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { throw Problem("GitHub's answer is larger than Coral reads") }
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem("GitHub stopped answering")
        }
        return data
    }

    /// Follows GitHub's own redirects (a renamed repo, codeload) only to HTTPS addresses of GitHub's.
    private final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, url.scheme == "https", let host = url.host, GalleryGitHub.isGitHub(host) else { return nil }
            return request
        }
    }
}
