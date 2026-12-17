import Darwin
import Foundation

/// Codex runs a hook only once it is trusted, else it shows a review screen first. The guard hook Coral passes
/// with `-c` is trusted for that one run by its key and hash, which only Codex can compute: Coral asks a
/// short-lived `codex app-server` once and keeps the answer until Codex or the guard path changes.
enum CodexHookTrust {
    /// What `hooks.state.<key>.trusted_hash` needs.
    struct Entry: Codable, Equatable, Sendable {
        var key: String
        var hash: String
    }

    /// `/bin/sh '<script path>' codex`.
    static func hookCommand(guard: AgentGuard) -> String {
        `guard`.hookCommand("codex")
    }

    /// The `-c` value that adds the guard as a `PreToolUse` hook for one Codex run.
    static func hookOverride(guard: AgentGuard) -> String {
        let command = GuardQuote.toml(hookCommand(guard: `guard`))
        return #"hooks.PreToolUse=[{matcher="*",hooks=[{type="command",command="#
            + command + #",timeout=30}]}]"#
    }

    /// The trust entry in Codex's answer to `hooks/list` (the whole JSON-RPC response or its `result`): the
    /// first `preToolUse` hook that came from session flags. Nil when there is none.
    static func parse(hooksList: Data) -> Entry? {
        guard let object = (try? JSONSerialization.jsonObject(with: hooksList)) as? [String: Any] else { return nil }
        let result = (object["result"] as? [String: Any]) ?? object
        guard let entries = result["data"] as? [[String: Any]] else { return nil }
        for entry in entries {
            for hook in entry["hooks"] as? [[String: Any]] ?? [] {
                guard hook["source"] as? String == "sessionFlags", hook["eventName"] as? String == "preToolUse",
                      let key = hook["key"] as? String, let hash = hook["currentHash"] as? String,
                      !key.isEmpty, !hash.isEmpty else { continue }
                return Entry(key: key, hash: hash)
            }
        }
        return nil
    }

    /// The entry for this Codex and this guard: from the cache when Codex and the hook are unchanged, else by
    /// asking Codex (`codex -c <hook> app-server`, run from "/" with a clean environment). Nil when Codex
    /// doesn't answer in time or lists no such hook; then Codex starts without the guard.
    static func resolve(codex: URL, guard: AgentGuard, timeout: TimeInterval = 10) async -> Entry? {
        guard let cacheKey = cacheKey(codex: codex, guard: `guard`) else { return nil }
        if let entry = cached(cacheKey: cacheKey, guard: `guard`) { return entry }
        let arguments = ["-c", hookOverride(guard: `guard`), "app-server"]
        guard let answer = await AppServerExchange.hooksList(codex: codex, arguments: arguments, timeout: timeout),
              let entry = parse(hooksList: answer) else { return nil }
        remember(entry, cacheKey: cacheKey, guard: `guard`)
        return entry
    }

    // MARK: Every hook (T3.5)

    /// Every hook Codex lists from session flags, in its order. Empty when there is none or the answer is no
    /// `hooks/list` result.
    static func parseAll(hooksList: Data) -> [Entry] {
        guard let object = (try? JSONSerialization.jsonObject(with: hooksList)) as? [String: Any] else { return [] }
        let result = (object["result"] as? [String: Any]) ?? object
        var found: [Entry] = []
        for entry in result["data"] as? [[String: Any]] ?? [] {
            for hook in entry["hooks"] as? [[String: Any]] ?? [] {
                guard hook["source"] as? String == "sessionFlags", let key = hook["key"] as? String,
                      let hash = hook["currentHash"] as? String, !key.isEmpty, !hash.isEmpty,
                      !found.contains(where: { $0.key == key }) else { continue }
                found.append(Entry(key: key, hash: hash))
            }
        }
        return found
    }

    /// The `-c` value that trusts `entries` for one run: one table, merged into the user's own hooks.state.
    static func trustOverride(_ entries: [Entry]) -> String {
        let items = entries.map { "\(GuardQuote.tomlKey($0.key))={trusted_hash=\(GuardQuote.toml($0.hash))}" }
        return "hooks.state={" + items.joined(separator: ",") + "}"
    }

    /// The trust of every hook in `overrides` (`AgentHooks.codexOverrides`), from the cache while Codex and the hooks
    /// are unchanged, else by asking Codex once. Nil when Codex doesn't answer in time.
    static func resolve(codex: URL, overrides: [String], guard: AgentGuard, timeout: TimeInterval = 10) async -> [Entry]? {
        guard let key = cacheKey(codex: codex, hooks: overrides) else { return nil }
        if let entries = readHooksCache(guard: `guard`)[key] { return entries }
        let arguments = overrides.flatMap { ["-c", $0] } + ["app-server"]
        guard let answer = await AppServerExchange.hooksList(codex: codex, arguments: arguments, timeout: timeout)
        else { return nil }
        let entries = parseAll(hooksList: answer)
        guard !entries.isEmpty else { return nil }
        let pathPrefix = String(key.prefix(while: { $0 != "\n" })) + "\n"
        let binaryPrefix = key.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false)
            .prefix(3).joined(separator: "\n") + "\n"
        let existing = readHooksCache(guard: `guard`)
        var all: [String: [Entry]] = [:]
        var sameBinaryKeys: [String] = []
        for (cachedKey, cachedEntries) in existing {
            if !cachedKey.hasPrefix(pathPrefix) {
                all[cachedKey] = cachedEntries
            } else if cachedKey.hasPrefix(binaryPrefix), cachedKey != key {
                sameBinaryKeys.append(cachedKey)
            }
        }
        for keptKey in sameBinaryKeys.sorted().suffix(7) {
            all[keptKey] = existing[keptKey]
        }
        all[key] = entries
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(HooksCacheFile(version: 1, entries: all)) {
            try? SecureFiles.ensureFolder(`guard`.folder, createParents: true)
            try? SecureFiles.writeAtomically(data, to: hooksCacheURL(guard: `guard`))
        }
        return entries
    }

    /// Like `cacheKey(codex:guard:)`, for a set of hooks.
    static func cacheKey(codex: URL, hooks: [String]) -> String? {
        var info = stat()
        guard stat(codex.path, &info) == 0 else { return nil }
        let mtime = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        return ([codex.path, String(info.st_size), mtime] + hooks).joined(separator: "\n")
    }

    /// `<guard folder>/codex-hooks-trust.json`.
    static func hooksCacheURL(guard: AgentGuard) -> URL {
        `guard`.folder.appendingPathComponent("codex-hooks-trust.json")
    }

    private struct HooksCacheFile: Codable {
        var version: Int
        var entries: [String: [Entry]]
    }

    private static func readHooksCache(guard: AgentGuard) -> [String: [Entry]] {
        guard (try? SecureFiles.checkFolderIfPresent(`guard`.folder)) == true,
              (try? SecureFiles.checkFile(hooksCacheURL(guard: `guard`))) == true,
              let data = SecureFiles.read(hooksCacheURL(guard: `guard`)),
              let file = try? JSONDecoder().decode(HooksCacheFile.self, from: data), file.version == 1 else { return [:] }
        return file.entries
    }

    // MARK: Cache

    /// `<guard folder>/codex-trust.json`.
    static func cacheURL(guard: AgentGuard) -> URL {
        `guard`.folder.appendingPathComponent("codex-trust.json")
    }

    /// Changes when Codex is replaced or updated (its path, size or modification time) or the hook changes.
    /// Nil when Codex isn't there.
    static func cacheKey(codex: URL, guard: AgentGuard) -> String? {
        var info = stat()
        guard stat(codex.path, &info) == 0 else { return nil }
        let mtime = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        return [codex.path, String(info.st_size), mtime, hookOverride(guard: `guard`)].joined(separator: "\n")
    }

    static func cached(cacheKey: String, guard: AgentGuard) -> Entry? {
        readCache(guard: `guard`)[cacheKey]
    }

    /// Keeps the entry, dropping older ones for the same Codex path. A cache that can't be written is skipped.
    static func remember(_ entry: Entry, cacheKey: String, guard: AgentGuard) {
        let path = String(cacheKey.prefix(while: { $0 != "\n" })) + "\n"
        var entries = readCache(guard: `guard`).filter { !$0.key.hasPrefix(path) }
        entries[cacheKey] = entry
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(CacheFile(version: 1, entries: entries)) else { return }
        try? SecureFiles.ensureFolder(`guard`.folder, createParents: true)
        try? SecureFiles.writeAtomically(data, to: cacheURL(guard: `guard`))
    }

    private struct CacheFile: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    private static func readCache(guard: AgentGuard) -> [String: Entry] {
        guard (try? SecureFiles.checkFolderIfPresent(`guard`.folder)) == true,
              (try? SecureFiles.checkFile(cacheURL(guard: `guard`))) == true,
              let data = SecureFiles.read(cacheURL(guard: `guard`)),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data), file.version == 1 else { return [:] }
        return file.entries
    }
}

/// One `codex app-server` run: initialize, initialized, then `hooks/list` for "/". Hands back the raw
/// `hooks/list` response line, or nil on an error, an exit or the timeout. Guarded by a lock.
private final class AppServerExchange: @unchecked Sendable {
    /// More output than this and the run is dropped.
    private static let outputCap = 8 * 1024 * 1024

    private let lock = NSLock()
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var continuation: CheckedContinuation<Data?, Never>?

    static func hooksList(codex: URL, arguments: [String], timeout: TimeInterval) async -> Data? {
        let exchange = AppServerExchange()
        return await withCheckedContinuation { continuation in
            exchange.start(codex: codex, arguments: arguments, timeout: timeout, continuation: continuation)
        }
    }

    private func start(codex: URL, arguments: [String], timeout: TimeInterval,
                       continuation: CheckedContinuation<Data?, Never>) {
        lock.withLock { self.continuation = continuation }
        process.executableURL = codex
        process.arguments = arguments
        process.environment = ConnectionsReader.cliEnvironment()
        // Never a project folder: a repo's own Codex config must not change what is listed.
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write after Codex exits must fail, not raise SIGPIPE in the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty { finish(nil) } else { received(data) }
        }
        process.terminationHandler = { [self] _ in
            // Let the last lines arrive first.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.finish(nil) }
        }
        do {
            try process.run()
        } catch {
            finish(nil)
            return
        }
        send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"coral-terminal","version":"1"},"#
            + #""capabilities":{"experimentalApi":true}}}"#)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in finish(nil) }
    }

    private func received(_ data: Data) {
        var lines: [Data] = []
        let overflow: Bool = lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return buffer.count > Self.outputCap
        }
        if overflow { return finish(nil) }
        for line in lines {
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let id = message["id"] as? Int, message["method"] == nil else { continue }
            if message["error"] != nil { return finish(nil) }
            if id == 1 {
                send(#"{"method":"initialized"}"#)
                send(#"{"id":2,"method":"hooks/list","params":{"cwds":["/"]}}"#)
            } else if id == 2 {
                return finish(Data(line))
            }
        }
    }

    private func send(_ line: String) {
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Hands back the answer once, then stops Codex: SIGTERM, and SIGKILL a second later.
    private func finish(_ answer: Data?) {
        let continuation = lock.withLock {
            let c = self.continuation
            self.continuation = nil
            return c
        }
        guard let continuation else { return }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        continuation.resume(returning: answer)
    }
}
