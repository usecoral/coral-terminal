import CryptoKit
import Darwin
import Foundation
import Security
import TerminalKit
import TerminalKitRing

/// The exec hand-off (L6): after an update, the running host execs its own path, now the new build's binary, in
/// place. The pid, the shells (still its children) and their PTYs stay; what the new image needs to take the sessions
/// back is written here, into shared memory whose fd survives the exec and whose number comes as `--resume-fd`.
///
/// Tested 2026-11-08 with a throwaway launchd agent: a process that checked in a Mach name, then exec'd itself, checked
/// in again under the same pid and served new connections. Mach rights don't survive the exec, so the new image
/// checks in as the old one did; launchd holds messages for the name meanwhile.
enum ExecHandOff {
    /// The argument that hands the new image its state.
    static let argument = "--resume-fd"

    /// Bumped when `State` changes in a way an older or newer binary can't read; the new image then ends the sessions
    /// it can't take back (their PTYs close with the state fd), as a host restart would.
    static let version = 1

    struct State: Codable {
        var version = ExecHandOff.version
        var sessions: [Entry]
        /// A socket host's listening socket and the lock on its path, kept open across the exec so no other host can
        /// take the path meanwhile: a window that connects then waits in the backlog for the new image.
        var listener: Int32?
        var lock: Int32?
        /// The agent face's SEQ (`FaceBoard`), so `wait --after` keeps its meaning across the exec. Optional: a state
        /// without it decodes as before.
        var faceSeq: UInt64?
    }

    struct Entry: Codable {
        var id: UUID
        var pid: Int32
        /// Seconds since 1970.
        var startedAt: Double
        /// From another host (T0.13): its exit comes from kqueue, not `waitpid`.
        var adopted: Bool
        /// The PTY's master and the ring, by fd number in the new image.
        var master: Int32
        var ring: Int32
        /// Input the shell hadn't read yet.
        var input: Data
        /// The screen as a redraw (`ScreenModel.redraw`), and the output it stands for; nil starts one from the ring.
        var screen: Data?
        var parsed: UInt64?
    }

    /// Writes `state` into new, nameless shared memory (never a file: it holds what the shells printed) and returns
    /// its fd, which an exec keeps. With `sealKey` (a Release socket host, `ExecSeal`), the seal follows the state:
    /// the length covers the state alone, so an image that doesn't look for a seal reads it as before.
    static func write(_ state: State, sealKey: SymmetricKey? = nil, pid: pid_t = getpid()) throws -> Int32 {
        let data = try JSONEncoder().encode(state)
        let seal = sealKey.map { ExecSeal.seal(data, pid: pid, key: $0) } ?? Data()
        // The length goes first, as shared memory comes in whole pages.
        let size = 8 + data.count + seal.count
        let fd = tk_shm_create_anonymous(size)
        guard fd >= 0 else { throw Failure("shm_open", errno) }
        guard let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            let code = errno
            close(fd)
            throw Failure("mmap", code)
        }
        defer { munmap(base, size) }
        base.storeBytes(of: UInt64(data.count).littleEndian, as: UInt64.self)
        data.withUnsafeBytes { (base + 8).copyMemory(from: $0.baseAddress!, byteCount: data.count) }
        seal.withUnsafeBytes { if let from = $0.baseAddress { (base + 8 + data.count).copyMemory(from: from, byteCount: seal.count) } }
        return fd
    }

    /// What `read` found: the state, the bytes it was decoded from, and the seal after them (`ExecSeal`), if any.
    struct Sealed {
        var state: State
        var payload: Data
        var seal: Data?

        /// Whether the image before this one (same pid) sealed this state with `key`.
        func holds(key: SymmetricKey, pid: pid_t = getpid()) -> Bool {
            ExecSeal.holds(seal, payload: payload, pid: pid, key: key)
        }
    }

    /// Reads and closes the state at `fd`.
    static func read(fd: Int32) throws -> Sealed {
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= 8 else { throw Failure("fstat", errno) }
        let size = Int(info.st_size)
        guard let base = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            throw Failure("mmap", errno)
        }
        defer { munmap(base, size) }
        guard let length = Int(exactly: UInt64(littleEndian: base.loadUnaligned(as: UInt64.self))), length <= size - 8
        else { throw Failure("length", EINVAL) }
        let payload = Data(bytes: base + 8, count: length)
        let state = try JSONDecoder().decode(State.self, from: payload)
        guard state.version == version else { throw Failure("version \(state.version)", EINVAL) }
        // Shared memory comes in whole pages: the seal is the 32 bytes after the state, zero when there is none.
        let tail = min(SHA256.byteCount, size - 8 - length)
        let seal = Data(bytes: base + 8 + length, count: tail)
        let sealed = seal.count == SHA256.byteCount && seal.contains { $0 != 0 }
        return Sealed(state: state, payload: payload, seal: sealed ? seal : nil)
    }

    /// What only the first image does with its arguments: an fd it was given to serve once (Debug).
    static let oneShotArguments: Set<String> = [argument, "--test-serve-fd"]

    /// This process's arguments for the new image: the same, with `--resume-fd` naming `fd` (and any earlier one, and
    /// any other one-shot argument, dropped).
    static func arguments(resumeFD fd: Int32, from current: [String] = CommandLine.arguments) -> [String] {
        var kept: [String] = []
        var words = current.makeIterator()
        while let word = words.next() {
            if oneShotArguments.contains(word) {
                _ = words.next()
                continue
            }
            kept.append(word)
        }
        return kept + [argument, String(fd)]
    }

    /// Marks every open fd but `keep` close-on-exec, so the new image starts with nothing else: no client socket left
    /// half open (a window would wait on it forever), no listener, no old ring. `keep` loses the flag.
    static func closeOnExec(except keep: Set<Int32>) {
        // Only the open ones (`/dev/fd`), not every number up to the limit.
        let open = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd"))?.compactMap { Int32($0) }
            ?? Array(Int32(STDERR_FILENO + 1)..<Int32(min(getdtablesize(), 65536)))
        for fd in open where fd > STDERR_FILENO {
            let flags = fcntl(fd, F_GETFD)
            guard flags >= 0 else { continue }
            _ = fcntl(fd, F_SETFD, keep.contains(fd) ? flags & ~FD_CLOEXEC : flags | FD_CLOEXEC)
        }
    }

    /// Nil when the file at `path` may replace this image: its signature is intact and, in a team-signed build, it is
    /// our team's coral-pty-host. Else why not. An update that left a broken or foreign file there gets the retire
    /// instead, which never runs it.
    static func refusal(binary path: String, hasTeam: Bool = SignedPeer.hasTeam) -> String? {
        guard access(path, X_OK) == 0 else { return "the new binary isn't there" }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code
        else { return "the new binary has no signature" }
        var requirement: SecRequirement?
        if hasTeam {
            let text = CodeRequirement.team(HostIdentity.hostID)
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
                return "no code requirement for the new binary"
            }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            return hasTeam ? "the new binary isn't our coral-pty-host" : "the new binary's signature is broken"
        }
        return nil
    }

    /// `refusal(binary:)`, then the bundle around it: laid out as `PeerPolicy.forHost` needs (else the new image exits
    /// at once, and every session with it) and, in a team-signed build, whole, every file its signature seals there and
    /// intact. An update copied in file by file passes only once it is done.
    static func refusal(host path: String, hasTeam: Bool = SignedPeer.hasTeam) -> String? {
        if let why = refusal(binary: path, hasTeam: hasTeam) { return why }
        guard PeerPolicy.forHost(at: path) != nil else { return "the new bundle isn't whole" }
        guard hasTeam else { return nil }
        let bundle = (0..<3).reduce(path) { path, _ in (path as NSString).deletingLastPathComponent }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: bundle) as CFURL, [], &code) == errSecSuccess, let code
        else { return "the new bundle has no signature" }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return "the new bundle isn't whole" }
        return nil
    }

    /// Whether launchd runs this process as `label`'s job, by launchd's own record (`launchctl print`). Unlike the
    /// environment and parent `HostAgent.launchedThisProcess` looks at, no other process can make this true for itself:
    /// the job's pid only ever runs our host, or what our host exec'd. So a Release image trusts `--resume-fd` only
    /// then; any same-user process could start the host binary with a state of its own making (PTYs it holds, which a
    /// restored window would then type into).
    static func isLaunchdJob(label: String, pid: pid_t = getpid()) -> Bool {
        let pipe = Pipe()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["print", "gui/\(getuid())/\(label)"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return false
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return false }
        return jobPID(inLaunchctlPrint: output) == pid
    }

    /// The `pid = N` line of a job's `launchctl print`, at the job's own level (one tab).
    static func jobPID(inLaunchctlPrint output: String) -> pid_t? {
        for line in output.split(separator: "\n") where line.hasPrefix("\tpid = ") {
            return pid_t(line.dropFirst("\tpid = ".count))
        }
        return nil
    }

    /// The argument that makes a host print the state `version` it reads and exit: an older binary that doesn't know
    /// it exits with an error, and gets the retire instead of an exec it would fail at, with every PTY in it.
    static let versionArgument = "--print-exec-hand-off-version"

    /// Whether the binary at `path` takes this image's state, by asking it (it runs for a moment and exits).
    static func speaksThisVersion(binary path: String) -> Bool {
        let pipe = Pipe()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = [versionArgument]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return false
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        return task.terminationStatus == 0 && output.trimmingCharacters(in: .whitespacesAndNewlines) == String(version)
    }

    /// Replaces this image with the binary at `path`. Returns only when the exec failed, with its errno.
    static func exec(path: String, arguments: [String]) -> Int32 {
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        execv(path, argv)
        return errno
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ call: String, _ code: Int32) { description = "\(call): \(String(cString: strerror(code)))" }
    }
}
