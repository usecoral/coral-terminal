import Foundation

/// How the usage readers reach the outside world: processes, the network and files. Each is a seam tests
/// replace with fixtures. Nothing here logs what it reads; tokens and response bodies never leave memory.
public enum UsageIO {
    /// Runs an executable with arguments and returns its stdout, or nil when it couldn't start or timed out.
    /// stdin is /dev/null and stderr is dropped.
    public nonisolated(unsafe) static var runProcess: @Sendable (_ executable: String, _ arguments: [String],
                                                                 _ timeout: Duration) async -> String? = { executable, arguments, timeout in
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runBlocking(executable, arguments, timeout: timeout))
            }
        }
    }

    /// Sends a request and returns the body and HTTP status, or nil when the network failed.
    public nonisolated(unsafe) static var fetch: @Sendable (URLRequest) async -> (data: Data, status: Int)? = { request in
        // The sign-in goes to the endpoint asked and nowhere else: a redirect is refused, not followed.
        guard let (data, response) = try? await session.data(for: request, delegate: NoRedirects()) else { return nil }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Starts a newline-delimited JSON-RPC server, writes `lines` to its stdin, and returns the first line
    /// whose `id` is `responseID`; the process is ended either way. Nil when it failed or timed out.
    public nonisolated(unsafe) static var runJSONRPC: @Sendable (_ executable: String, _ arguments: [String], _ lines: [String],
                                                                 _ responseID: Int, _ timeout: Duration) async -> Data? = { executable, arguments, lines, id, timeout in
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runJSONRPCBlocking(executable, arguments: arguments, lines: lines,
                                                                  responseID: id, timeout: timeout))
            }
        }
    }

    /// The contents of a file, or nil when it's missing or unreadable.
    public nonisolated(unsafe) static var readFile: @Sendable (String) -> Data? = { FileManager.default.contents(atPath: $0) }

    /// The first executable with this name on the login PATH or in the usual folders. Each app sets its own
    /// (it knows the login shell's PATH); this one only looks in the usual folders and the process's PATH.
    public nonisolated(unsafe) static var locate: @Sendable (String) async -> String? = { name in
        guard !name.isEmpty, !name.contains("/") else { return nil }
        // Absolute folders only: "." or "bin" on PATH would resolve against whatever folder the app started in.
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") } ?? []
        return (usualFolders(home: home()) + path).lazy.map { $0 + "/" + name }.first(where: isExecutable)
    }

    /// Where command-line tools usually live when the login shell can't be asked.
    public static func usualFolders(home: String) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.npm-global/bin", home + "/.bun/bin",
         home + "/.volta/bin", "/usr/bin", "/bin"]
    }

    /// Whether a file is an executable (for the fixed app-bundle paths).
    public nonisolated(unsafe) static var isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }

    /// Whether a file exists, without opening it (for sign-in files that must never be read).
    public nonisolated(unsafe) static var fileExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    /// The user's home folder.
    public nonisolated(unsafe) static var home: @Sendable () -> String = { NSHomeDirectory() }

    /// No cache, no cookies: each fetch carries only its own headers.
    private static let session = URLSession(configuration: .ephemeral)

    /// Refuses every redirect.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// What a tool is run with: it starts in "/" with a few variables of the app's own and a PATH of its own folder
    /// and the usual ones, so neither the folder the app started in nor a variable set for every app
    /// (`launchctl setenv NODE_OPTIONS …`) can steer it. Its folder comes first so an npm-installed tool finds its
    /// `node`.
    static func environment(for executable: String, from own: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        var env = own.filter { keptVariables.contains($0.key) }
        let folder = (executable as NSString).deletingLastPathComponent
        env["PATH"] = ([folder] + usualFolders(home: own["HOME"] ?? NSHomeDirectory()) + ["/usr/sbin", "/sbin"])
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        return env
    }

    /// The app's variables a tool still gets: who and where the user is, and where each tool keeps its settings.
    static let keptVariables: Set<String> = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SHELL",
                                             "XDG_CONFIG_HOME", "CODEX_HOME", "GH_CONFIG_DIR", "GH_HOST"]

    /// Sets what every tool is run with (`environment(for:)`, started in "/").
    private static func prepare(_ process: Process, _ executable: String) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.environment = environment(for: executable)
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
    }

    // MARK: Process runner

    /// stdin is /dev/null, stderr is dropped, and the process is ended at `timeout`.
    private static func runBlocking(_ executable: String, _ arguments: [String], timeout: Duration) -> String? {
        let process = Process()
        prepare(process, executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let buffer = Buffer()
        let eof = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                eof.signal()
            } else {
                buffer.append(data)
            }
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        if done.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // A background job the process started can hold the pipe open; don't wait on it for long.
        _ = eof.wait(timeout: .now() + 1)
        pipe.fileHandleForReading.readabilityHandler = nil
        return String(decoding: buffer.data, as: UTF8.self)
    }

    /// Bytes appended from one thread and read from another, at most 4 MB (a reader's answer is far smaller).
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func append(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            guard storage.count < 4 << 20 else { return }
            storage.append(data)
        }

        var data: Data {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    // MARK: JSON-RPC runner

    private static func runJSONRPCBlocking(_ executable: String, arguments: [String], lines: [String],
                                           responseID: Int, timeout: Duration) -> Data? {
        let process = Process()
        prepare(process, executable)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let reader = LineReader(responseID: responseID)
        let answered = DispatchSemaphore(value: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                answered.signal()
            } else if reader.append(data) {
                answered.signal()
            }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // A server that exits before reading must not kill Coral with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let request = lines.map { $0 + "\n" }.joined()
        try? input.fileHandleForWriting.write(contentsOf: Data(request.utf8))

        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        _ = answered.wait(timeout: .now() + seconds)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        return reader.response
    }

    /// Splits stdout into lines and keeps the first JSON-RPC response with the wanted id.
    private final class LineReader: @unchecked Sendable {
        private let lock = NSLock()
        private let responseID: Int
        private var pending = Data()
        private var found: Data?

        init(responseID: Int) { self.responseID = responseID }

        var response: Data? {
            lock.lock(); defer { lock.unlock() }
            return found
        }

        /// Adds bytes; true once the response has arrived.
        func append(_ data: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard found == nil else { return true }
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<newline])
                pending = Data(pending[(newline + 1)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   (object["id"] as? NSNumber)?.intValue == responseID {
                    found = line
                    return true
                }
            }
            // A server that never sends a newline can't grow this without bound.
            if pending.count > 1 << 20 { pending.removeAll() }
            return false
        }
    }
}

/// Date and number helpers shared by the readers.
public enum UsageParse {
    /// An ISO 8601 date with or without fractional seconds (any number of digits), or a bare `yyyy-MM-dd` (UTC).
    public static func date(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let trimmed = string.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: trimmed) { return date }
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: trimmed)
    }

    /// A JSON number as a Double; nil for anything else (including booleans).
    public static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    /// Epoch seconds as a date; nil when missing or zero.
    public static func epoch(_ value: Any?) -> Date? {
        guard let seconds = number(value), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The JSON object in `data`, or nil.
    public static func object(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// A plan name for display: "max" → "Max", "team_plus" → "Team Plus". Nil when empty.
    public static func plan(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }
}
