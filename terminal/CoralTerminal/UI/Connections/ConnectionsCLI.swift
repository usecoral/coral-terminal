import Foundation

/// What a CLI said and how it exited. Parsers keep only names and booleans from it; it is never shown or saved.
struct CLIResult: Sendable {
    var out: String
    var err: String
    var status: Int32
    /// stdout reached the run's cap: `out` is only its start.
    var outCut = false
}

extension ConnectionsReader {
    /// Each stream is cut at this size; the rest is read and dropped so the CLI never blocks on a full pipe.
    static let outputCap = 256 * 1024

    /// Runs `executable` with a clean environment and no input. Nil when it can't start or runs past `timeout`
    /// (then it gets SIGTERM, and SIGKILL a second later). Never prints or logs. `environment` adds to the clean one;
    /// each stream keeps at most `cap` bytes. `endsAtExit`: the result comes soon after the exit, whoever still holds the
    /// pipes (a helper the person's shell files started).
    static func runCLI(_ executable: URL, _ arguments: [String], _ timeout: Duration) async -> CLIResult? {
        await runCLI(executable, arguments, timeout, environment: [:], cap: outputCap)
    }

    static func runCLI(_ executable: URL, _ arguments: [String], _ timeout: Duration,
                       environment: [String: String], cap: Int, folder: URL? = nil,
                       endsAtExit: Bool = false) async -> CLIResult? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.environment = cliEnvironment().merging(environment) { _, new in new }
        // Never a project folder: a cloned repo's own CLI config (`.vercel`, `supabase/`) must not steer the run. Only the
        // /mcp card names one (`folder`): the agent already runs there, and Claude Code itself holds back the servers of
        // a folder the person hasn't trusted.
        process.currentDirectoryURL = folder ?? URL(fileURLWithPath: "/")
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let run = CLIRun(process: process, cap: cap)
        return await withCheckedContinuation { (continuation: CheckedContinuation<CLIResult?, Never>) in
            run.setContinuation(continuation)
            // Three things must end before the result is whole: stdout's EOF, stderr's EOF and the exit.
            let done = DispatchGroup()
            done.enter()
            done.enter()
            done.enter()
            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if run.endStream(err: false) { done.leave() }
                } else {
                    run.append(data, toErr: false)
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if run.endStream(err: true) { done.leave() }
                } else {
                    run.append(data, toErr: true)
                }
            }
            process.terminationHandler = { _ in
                done.leave()
                guard endsAtExit else { return }
                // What it printed is in the pipes by now: half a second to read it.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                    guard run.isPending else { return }
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    if run.endStream(err: false) { done.leave() }
                    if run.endStream(err: true) { done.leave() }
                }
            }

            do {
                try process.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                run.finish(nil)
                return
            }

            done.notify(queue: .global()) { run.finishWithOutput() }

            // Weak: a run that ended long before its timeout must not keep its process and pipes open until then.
            // While it is pending its handlers or the group's notify hold it (and the process holds the pipes).
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds(timeout)) { [weak run, weak outPipe, weak errPipe] in
                guard let run, let outPipe, let errPipe, run.isPending else { return }
                // A child that keeps the pipes open would leave the handlers waiting: stop listening.
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                // Count both streams as ended, so the group can finish once the process exits and nothing
                // (the run, the process, the pipes) stays held by its pending notify.
                if run.endStream(err: false) { done.leave() }
                if run.endStream(err: true) { done.leave() }
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                run.terminate()
                run.finish(nil)
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { run.kill() }
            }
        }
    }

    /// Only what CLIs need to find their own config and stay quiet. The app's own environment never passes through.
    static func cliEnvironment() -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = (defaultBinDirs(home: home).map(\.path) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: ":")
        return [
            "HOME": home.path,
            "USER": ProcessInfo.processInfo.environment["USER"] ?? NSUserName(),
            "PATH": path,
            "LANG": "en_US.UTF-8",
            "TERM": "dumb",
            "NO_COLOR": "1",
            "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1",
            "NO_UPDATE_NOTIFIER": "1",
        ]
    }

    /// Where CLIs usually live on a Mac, existing folders only, newest nvm Node first.
    static func defaultBinDirs(home: URL) -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin"),
            home.appendingPathComponent(".local/bin"),
            home.appendingPathComponent(".bun/bin"),
            home.appendingPathComponent(".volta/bin"),
            home.appendingPathComponent(".npm-global/bin"),
        ]
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? fm.contentsOfDirectory(atPath: nvm.path) {
            for version in versions.sorted(by: >) where !version.hasPrefix(".") {
                dirs.append(nvm.appendingPathComponent(version).appendingPathComponent("bin"))
            }
        }
        dirs.append(URL(fileURLWithPath: "/usr/bin"))
        return dirs.filter { dir in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    /// The first executable file called `name` in `binDirs`.
    func findBinary(_ name: String) -> URL? {
        let fm = FileManager.default
        for dir in binDirs {
            let url = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
               fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// One CLI run's shared state, touched from pipe handlers, the exit handler and the timeout. Guarded by a lock.
private final class CLIRun: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let cap: Int
    private var continuation: CheckedContinuation<CLIResult?, Never>?
    private var out = Data()
    private var err = Data()
    private var outEnded = false
    private var errEnded = false

    init(process: Process, cap: Int) {
        self.process = process
        self.cap = cap
    }

    func setContinuation(_ continuation: CheckedContinuation<CLIResult?, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func append(_ data: Data, toErr: Bool) {
        lock.withLock {
            let room = cap - (toErr ? err.count : out.count)
            guard room > 0 else { return }
            let piece = data.count > room ? data.prefix(room) : data
            if toErr { err.append(piece) } else { out.append(piece) }
        }
    }

    /// Marks stdout's (or stderr's) end; true only the first time, so the group is left once per stream.
    func endStream(err isErr: Bool) -> Bool {
        lock.withLock {
            if isErr {
                defer { errEnded = true }
                return !errEnded
            }
            defer { outEnded = true }
            return !outEnded
        }
    }

    /// True until the result (or nil) has been handed back.
    var isPending: Bool { lock.withLock { continuation != nil } }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func kill() {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    func finishWithOutput() {
        let result = lock.withLock {
            CLIResult(
                out: String(decoding: out, as: UTF8.self),
                err: String(decoding: err, as: UTF8.self),
                status: process.terminationStatus,
                outCut: out.count >= cap
            )
        }
        finish(result)
    }

    /// Resumes once; later calls do nothing.
    func finish(_ result: CLIResult?) {
        let continuation = lock.withLock {
            let c = self.continuation
            self.continuation = nil
            return c
        }
        continuation?.resume(returning: result)
    }
}
