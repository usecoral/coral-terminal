import CoralParts
import Foundation
import Security

// coral-parts: the sandboxed service that runs Parts (docs/36 §8.1). It has no network, no files and no home folder;
// it knows only what Coral Terminal sends it, and answers each request with one reply. Only the app that carries it
// can reach it: an XPC service inside an app's bundle is that app's alone.

/// Ends the process when one request runs far past its budget. The engine's own stop is polite: a few native calls
/// never look at the clock, and some swallow the stop (`new Promise(() => { for (;;) {} })` in a loop), so a Part
/// could hold the one queue forever. A one-shot timer per request, on a queue of its own; nothing runs while idle.
final class Watchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.usecoral.parts.watchdog")
    private var timer: DispatchSourceTimer?
    private var fired = false

    /// Starts the clock. `onFire` runs on the watchdog's queue if the time passes before `disarm`.
    func arm(milliseconds: Double, onFire: @escaping @Sendable () -> Void) {
        queue.sync {
            fired = false
            let made = DispatchSource.makeTimerSource(queue: queue)
            made.schedule(deadline: .now() + .microseconds(Int(milliseconds * 1000)))
            made.setEventHandler { [weak self] in
                self?.fired = true
                onFire()
            }
            timer = made
            made.resume()
        }
    }

    /// Stops the clock. False when it already fired: the reply is the watchdog's to send, and the process is ending.
    func disarm() -> Bool {
        queue.sync {
            timer?.cancel()
            timer = nil
            return !fired
        }
    }
}

final class RunnerService: NSObject, PartsRunnerXPC, NSXPCListenerDelegate, @unchecked Sendable {
    /// Every Part runs here, one call at a time: a stopped Part holds nobody else for longer than its 50 ms, or its
    /// load's 500 ms. Reading a mod's TypeScript is not done here when the app asked for it first (`transform`).
    private let queue = DispatchQueue(label: "app.usecoral.parts.runner")
    /// Turning TypeScript into JavaScript ahead of a load (`RunnerRequest.transform`): one at a time, beside the queue
    /// above, so the Parts on screen go on drawing while it reads. It holds none of the runner's state.
    private let transformQueue = DispatchQueue(label: "app.usecoral.parts.transform")
    private let runner = PartsRunner()
    private let watchdog = Watchdog()
    private let transformWatchdog = Watchdog()
    /// Reading a herdr mod's code (`RunnerRequest.read`), beside the two above, for the same reason.
    private let readQueue = DispatchQueue(label: "app.usecoral.parts.read")
    private let readWatchdog = Watchdog()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // In a build our team signed, only our app, by our team and its own identifier, may talk to this (V1.6 security
        // audit). launchd already keeps a bundled service its app's alone; an ad-hoc build (Debug, tests) relies on that.
        #if DEBUG
        if let requirement = AppPeer.requirement { connection.setCodeSigningRequirement(requirement) }
        #else
        // A Release runner that can't say its team takes no one: the app requires our team of it in turn
        // (`PartsRunnerClient.requirement`), so both ends fail closed together.
        guard let requirement = AppPeer.requirement else { return false }
        connection.setCodeSigningRequirement(requirement)
        #endif
        connection.exportedInterface = NSXPCInterface(with: PartsRunnerXPC.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func send(_ request: Data, reply: @escaping (Data) -> Void) {
        nonisolated(unsafe) let reply = reply
        guard let decoded = RunnerCoding.decode(RunnerRequest.self, from: request) else {
            reply(RunnerCoding.encode(RunnerReply(.refused, error: "not a request")))
            return
        }
        if case .transform(let part, let entry, let files) = decoded {
            transformQueue.async {
                _ = qpart_prepare_transformer()
                self.serve(decoded, budget: RunnerLimits.transformBudgetMs, watchdog: self.transformWatchdog, reply: reply) {
                    PartsRunner.transform(part, entry: entry, files: files)
                }
            }
            return
        }
        if case .read(_, let entry, let files) = decoded {
            readQueue.async {
                // The reader's own load, then its call.
                self.serve(decoded, budget: RunnerLimits.loadBudgetMs + RunnerLimits.readBudgetMs, watchdog: self.readWatchdog, reply: reply) {
                    HerdrReader.read(files, entry: entry)
                }
            }
            return
        }
        queue.async {
            let budget: Double
            if case .load(_, _, let files) = decoded {
                // Sucrase is compiled once, before any clock starts: Coral's own work is no Part's time (P3.9). A load
                // whose files weren't read ahead (a reload after a restart) reads them here on the transform's own
                // clock first: the watchdog allows for both.
                let typed = files.keys.contains(where: PartModules.isTyped)
                budget = RunnerLimits.loadBudgetMs + (typed ? RunnerLimits.transformBudgetMs : 0)
                if typed { _ = qpart_prepare_transformer() }
            } else {
                budget = RunnerLimits.callBudgetMs
            }
            self.serve(decoded, budget: budget, watchdog: self.watchdog, reply: reply) { self.runner.handle(decoded) }
        }
    }

    /// One request under its watchdog, and its reply.
    private func serve(_ decoded: RunnerRequest, budget: Double, watchdog: Watchdog, reply: @escaping (Data) -> Void,
                       _ body: () -> RunnerReply) {
        nonisolated(unsafe) let reply = reply
        watchdog.arm(milliseconds: budget + RunnerLimits.watchdogGraceMs) {
            // Says whose request it was, then goes: the app turns that Part off if it happens again.
            var late = RunnerReply(.timeout, error: "stopped: it ran far past its time limit, and the runner had to restart")
            late.runnerEnded = true
            reply(RunnerCoding.encode(late))
            usleep(50_000)
            _exit(70)
        }
        let answer = body()
        guard watchdog.disarm() else { return }
        reply(RunnerCoding.encode(answer))
        // A moment after the reply, so it has left before the process does.
        if decoded == .quit { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { exit(0) } }
    }
}

// Sucrase (vendor/SUCRASE.md), for mods written in TypeScript or JSX: read from the service's own bundle, which is
// all the sandbox lets it read. Compiled only when a load first needs it.
if let url = Bundle.main.url(forResource: "sucrase", withExtension: "js"), let source = try? Data(contentsOf: url) {
    _ = source.withUnsafeBytes { qpart_set_transformer($0.baseAddress?.assumingMemoryBound(to: CChar.self), source.count) }
}

let service = RunnerService()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()

/// Who may call this service: the app that carries it, by its signature (V1.6 security audit).
enum AppPeer {
    /// Our team's requirement for the app (this service's bundle id less `.parts` or `.parts-own`); nil in an ad-hoc
    /// build, which has no team to require.
    static let requirement: String? = {
        #if DEBUG
        // A Debug build is ad-hoc: no team to require (the app decides the same, `PartsRunnerClient.signedByTeam`).
        return nil
        #else
        guard let team = ownTeam(), let id = Bundle.main.bundleIdentifier else { return nil }
        let app = id.hasSuffix(".parts-own") ? String(id.dropLast(".parts-own".count))
            : id.hasSuffix(".parts") ? String(id.dropLast(".parts".count)) : nil
        guard let app else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(app)\""
        #endif
    }()

    /// The team this process is signed by, or nil (ad-hoc).
    private static func ownTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return team?.isEmpty == false ? team : nil
    }
}
