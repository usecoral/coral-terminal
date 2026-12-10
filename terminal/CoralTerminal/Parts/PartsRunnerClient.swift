import CoralKit
import CoralParts
import Foundation
import TerminalKit

/// What one draw of a Part came to.
enum PartRender: Equatable, Sendable {
    /// The tree, checked against CoralParts' limits.
    case tree(PartNode, ms: Double, log: String?)
    /// A newer draw of the same Part was asked for before this one ran: nothing to do.
    case superseded
    /// The Part failed or is off. `last` is the last tree it drew, which the window keeps showing (docs/36 §8.1).
    case failed(RunnerReply, last: PartNode?)
}

/// Coral Terminal's side of the Parts runner (docs/36 §8.1): the connection to the sandboxed `coral-parts` service,
/// what is loaded in it, and each Part's last tree. When the service's process ends (a crash in the engine, or
/// `shedMemory`), the next request starts a fresh one and loads every Part again; the last trees stay meanwhile.
/// launchd waits before it starts a service again that lived under 10 seconds (seen: a 10 s wait in the tests), so
/// after a crash right at the start the Parts stand still for that long. That the service is a fresh one is read
/// from its replies (`saysRestarted`), not from XPC's interruption handler, which may run after the reload.
///
/// One request is on the wire at a time (the service runs one at a time anyway), so when the service's process
/// ends, the request it ended under is known, and with it the Part. A Part that ends the runner twice in a minute,
/// or fails three times, is turned off here until it is loaded again; the service's own count dies with its process.
/// Nothing the service sends is trusted: a tree is read through `PartTree.read`.
///
/// Two services, one line (V1.6, security audit 2026-11-18): Coral's own pieces drawn from files run in
/// `coral-parts-own`, apart from the person's mods and blocks in `coral-parts`. A mod that broke out of QuickJS holds
/// only its own process, so it can never draw or answer for Coral's own pieces, whose presses run without a card.
actor PartsRunnerClient {
    /// The two runner services. Which one a request goes to is decided by its Part's name alone (`service(for:)`).
    enum Service: CaseIterable, Sendable {
        /// The person's mods, their blocks and every edit tried.
        case mods
        /// Coral's own pieces drawn from files (`RunnerLimits.coralsOwn`) and their copies.
        case own

        var bundle: String { self == .own ? "coral-parts-own.xpc" : "coral-parts.xpc" }
        var suffix: String { self == .own ? ".parts-own" : ".parts" }
    }

    /// Where a Part runs: Coral's own pieces and their copies in their own service, everything else with the mods.
    nonisolated static func service(for part: String?) -> Service {
        part.map(RunnerLimits.isOwn) == true ? .own : .mods
    }

    /// The Part a request is for, if any.
    nonisolated static func part(of request: RunnerRequest) -> String? {
        switch request {
        case .load(let part, _, _), .transform(let part, _, _), .read(let part, _, _), .unload(let part), .render(let part, _),
             .event(let part, _, _, _), .derive(let part, _):
            return part
        case .focus(let part):
            return part
        case .stats, .quit, .probe, .transformDelay, .threadFailures:
            return nil
        }
    }

    private struct Source {
        let entry: String
        let files: [String: String]
    }

    /// Both services are inside this build (Debug builds only until Parts ship). Looked up once.
    nonisolated static let isBuiltIn: Bool = {
        guard let services = Bundle.main.builtInPlugInsURL?.deletingLastPathComponent().appendingPathComponent("XPCServices") else { return false }
        return Service.allCases.allSatisfy { FileManager.default.fileExists(atPath: services.appendingPathComponent($0.bundle).path) }
    }()

    /// Whether views run in this launch: the service is here, and this is no safe start (`SafeStart`), where the
    /// window is the one a build without views has.
    nonisolated static var isAvailable: Bool { isBuiltIn && !SafeStart.isOn }

    /// A service's name: its bundle id, a child of this app's.
    nonisolated static func serviceName(_ service: Service = .mods) -> String {
        (Bundle.main.bundleIdentifier ?? "app.usecoral.Terminal") + service.suffix
    }

    private var connections: [Service: NSXPCConnection] = [:]
    private var loaded: [String: Source] = [:]
    private var focused: String?
    private var lastTrees: [String: PartNode] = [:]
    private var renderAsked: [String: Int] = [:]
    private var renderedAt: [String: ContinuousClock.Instant] = [:]
    /// What each Part's last draw said of its next timer (`RunnerReply.wake`, P8.9 S4), until the caller takes it.
    private var drawnWake: [String: Double] = [:]
    /// Parts turned off, and why. Cleared by loading the Part again.
    private var off: [String: String] = [:]
    /// When the runner's process ended under each Part's request, and when each Part failed, lately.
    private var endings: [String: [ContinuousClock.Instant]] = [:]
    private var failures: [String: [ContinuousClock.Instant]] = [:]
    /// Transforms on the wire beside the line, and whether the runner ended while one was: such an ending is the
    /// transformed mod's, not the line's request's.
    private var reading: Task<RunnerReply, Never>?
    private var transforming: [Service: Int] = [:]
    private var endedWhileTransforming: [Service: ContinuousClock.Instant] = [:]

    /// Whether an ending the line just saw may be a transform's beside it: one is on the wire, or one saw an ending
    /// a moment ago. Asked once per ending.
    /// Per service: a transform in one runner never excuses an ending in the other.
    private func endingBesideTransform(in service: Service) -> Bool {
        defer { endedWhileTransforming[service] = nil }
        if transforming[service, default: 0] > 0 { return true }
        return endedWhileTransforming[service].map { ContinuousClock.now - $0 < .seconds(2) } ?? false
    }
    /// Goes up each time every Part was loaded again.
    private var generation = 0
    /// The end of the line every request waits in.
    private var line: Task<Void, Never>?
    private var shedding = false
    /// Draws of one Part are at most this far apart; the latest asked for wins (§8.3: 30 a second, coalesced).
    var renderInterval: Duration = .milliseconds(33)
    /// How long the runner must stay above what it should hold before it is restarted (§8.1).
    var shedAfter: Duration = .seconds(5)

    func lastTree(of part: String) -> PartNode? { lastTrees[part] }
    /// Why a Part is off, or nil when it isn't.
    func offReason(of part: String) -> String? { off[part] }

    // MARK: The wire

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private(set) var timedOut = false
        func claim(timeout: Bool = false) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            timedOut = timeout
            return true
        }
    }

    /// What a service must be signed as to be talked to (V1.6 security audit): in a build our team signed, our team with
    /// the service's own identifier. Nil in an ad-hoc build (Debug, tests), as `SignedPeer` decides for the PTY host's
    /// peers: an ad-hoc signature proves nothing a same-user program couldn't make, and launchd already keeps a service
    /// inside an app's bundle that app's alone.
    nonisolated static func requirement(_ service: Service, hasTeam: Bool = signedByTeam) -> String? {
        hasTeam ? CodeRequirement.team(serviceName(service)) : nil
    }

    /// Whether this build is signed by our team, from how it was built rather than read from its signature: a Release
    /// build always is (tools/release.sh checks the app and both runners), a Debug one is ad-hoc. Reading this process's
    /// own signing information made the system log a line to the mods tool's stderr.
    nonisolated static let signedByTeam: Bool = {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }()

    private func proxy(_ service: Service, onError: @escaping @Sendable () -> Void) -> PartsRunnerXPC? {
        if connections[service] == nil {
            let made = NSXPCConnection(serviceName: PartsRunnerClient.serviceName(service))
            // Replies from anything else are dropped by XPC (the error handler then answers `unavailable`).
            if let requirement = Self.requirement(service) { made.setCodeSigningRequirement(requirement) }
            made.remoteObjectInterface = NSXPCInterface(with: PartsRunnerXPC.self)
            let id = ObjectIdentifier(made)
            made.invalidationHandler = { [weak self] in Task { await self?.connectionLost(service, id) } }
            made.resume()
            connections[service] = made
        }
        return connections[service]?.remoteObjectProxyWithErrorHandler { _ in onError() } as? PartsRunnerXPC
    }

    private func connectionLost(_ service: Service, _ lost: ObjectIdentifier) {
        if let connection = connections[service], ObjectIdentifier(connection) == lost { connections[service] = nil }
    }

    /// One request, one reply, as it is. `.unavailable` when the service did not answer in time: its process is
    /// then ended from here (its own watchdog should have done that long before).
    private func exchange(_ request: RunnerRequest, to chosen: Service? = nil) async -> RunnerReply {
        guard PartsRunnerClient.isAvailable else { return RunnerReply(.unavailable, error: "this build has no Parts runner") }
        let service = chosen ?? Self.service(for: Self.part(of: request))
        let data = RunnerCoding.encode(request)
        let once = Once()
        let answer: Data? = await withCheckedContinuation { continuation in
            // XPC calls exactly one of its two; the clock is the third, and the first of the three wins.
            let finish: @Sendable (Data?, Bool) -> Void = { data, timeout in
                if once.claim(timeout: timeout) { continuation.resume(returning: data) }
            }
            guard let proxy = proxy(service, onError: { finish(nil, false) }) else {
                finish(nil, false)
                return
            }
            proxy.send(data) { finish($0, false) }
            DispatchQueue.global().asyncAfter(deadline: .now() + RunnerLimits.replySeconds) { finish(nil, true) }
        }
        if once.timedOut, let connection = connections[service] {
            let pid = connection.processIdentifier
            if pid > 0 { kill(pid, SIGKILL) }
            connection.invalidate()
            connections[service] = nil
        }
        guard let answer, answer.count <= RunnerLimits.replyBytes, var reply = RunnerCoding.decode(RunnerReply.self, from: answer) else {
            return RunnerReply(.unavailable, error: "the Parts runner did not answer")
        }
        // Text from the service is shown and logged: never more than a little of it.
        if let error = reply.error, error.count > 2_000 { reply.error = String(error.prefix(2_000)) }
        if let log = reply.log, log.utf8.count > 64 * 1024 { reply.log = String(log.prefix(64 * 1024)) }
        // A place is one of the Part's files and a line in it, or it is nothing.
        if reply.file.map({ $0.utf8.count > 120 }) == true || reply.line.map({ $0 < 1 || $0 > 1_000_000 }) == true {
            reply.file = nil
            reply.line = nil
        }
        return reply
    }

    /// Runs `body` when every request before it is done: one at a time, in the order asked.
    private func inLine<T: Sendable>(_ body: @escaping @Sendable (isolated PartsRunnerClient) async -> T) async -> T {
        let before = line
        let mine = Task { [weak self] () -> T? in
            await before?.value
            guard let self else { return nil }
            return await body(self)
        }
        line = Task { _ = await mine.value }
        return await mine.value!
    }

    /// Whether this reply says the service is not the one the Parts were loaded into: it didn't answer (its
    /// process ended under the request), its watchdog ended it, or it doesn't know a Part that is loaded (its
    /// process ended while idle, and launchd started an empty one for this request).
    private func saysRestarted(_ reply: RunnerReply, part: String?) -> Bool {
        if reply.status == .unavailable || reply.runnerEnded == true { return true }
        return reply.status == .unknownPart && part.map { loaded[$0] != nil } == true
    }

    private func recent(_ times: [ContinuousClock.Instant]?) -> [ContinuousClock.Instant] {
        let now = ContinuousClock.now
        return (times ?? []).filter { now - $0 < .seconds(RunnerLimits.failureWindow) } + [now]
    }

    private func turnOff(_ part: String, _ reason: String) {
        off[part] = reason
        loaded[part] = nil
    }

    /// The runner's process ended under this Part's request. True when that turned the Part off.
    private func noteEnding(_ part: String) -> Bool {
        endings[part] = recent(endings[part])
        guard endings[part]!.count >= RunnerLimits.endings else { return false }
        turnOff(part, "turned off: the runner had to restart \(RunnerLimits.endings) times in a minute while running it")
        return true
    }

    /// Loads every Part that is on into a fresh service. A Part the service won't take again is dropped; one whose
    /// load ends the service is dropped too, and the rest start over in the next process. Only the Parts of the
    /// service that restarted: the other one still holds its own.
    private func reloadAll(afterEnding: Bool = false, in service: Service) async {
        // A process that said it is ending is still there for a moment; a load sent now would die with it and be
        // taken for that Part's doing.
        if afterEnding { try? await Task.sleep(for: .milliseconds(200)) }
        let mine = { self.loaded.keys.filter { Self.service(for: $0) == service }.sorted() }
        var names = mine()
        while let part = names.first {
            names.removeFirst()
            guard let source = loaded[part] else { continue }
            let reply = await exchange(.load(part: part, entry: source.entry, files: source.files))
            if reply.status != .ok { loaded[part] = nil }
            if saysRestarted(reply, part: nil) {
                off[part] = "turned off: the runner had to restart while loading it"
                names = mine()
            }
        }
        if let focused, loaded[focused] != nil, Self.service(for: focused) == service { _ = await exchange(.focus(part: focused)) }
        generation += 1
    }

    /// A Part's request, with the rules around it. Call inside `inLine`.
    private func ask(_ part: String, _ request: RunnerRequest) async -> RunnerReply {
        if let reason = off[part] { return RunnerReply(.disabled, error: reason) }
        var reply = await exchange(request)
        if saysRestarted(reply, part: part) {
            // Ended while a mod's TypeScript was being read beside the line: that mod's load counts it.
            let besideTransform = endingBesideTransform(in: Self.service(for: part))
            let ended = (reply.status == .unavailable || reply.runnerEnded == true) && !besideTransform
            if ended, noteEnding(part) {
                await reloadAll(afterEnding: true, in: Self.service(for: part))
                return RunnerReply(.disabled, error: off[part])
            }
            await reloadAll(afterEnding: true, in: Self.service(for: part))
            // The watchdog's own reply is the answer: the same call would hang again.
            if reply.runnerEnded == true { return reply }
            // Once more, in the fresh process: once, so a Part that brings the engine down can't hold the app.
            reply = await exchange(request)
            if reply.status == .unavailable || reply.runnerEnded == true {
                let isOff = noteEnding(part)
                await reloadAll(afterEnding: true, in: Self.service(for: part))
                if isOff { return RunnerReply(.disabled, error: off[part]) }
                return reply
            }
        }
        switch reply.status {
        case .disabled:
            turnOff(part, reply.error ?? "turned off")
        case .timeout, .memory, .exception, .tooLarge:
            // The service counts these too, but its count ends with its process (a memory shed, a crash).
            failures[part] = recent(failures[part])
            if failures[part]!.count >= RunnerLimits.failures {
                turnOff(part, "turned off: it failed \(RunnerLimits.failures) times in a minute. Last: \(reply.error ?? reply.status.rawValue)")
                _ = await exchange(.unload(part: part))
                reply.status = .disabled
                reply.error = off[part]
                reply.restarted = nil
            }
        default:
            break
        }
        return reply
    }

    // MARK: Parts

    /// Loads or replaces a Part, and turns it on again if it was off. `files` by full module name
    /// (`<id>/view.js`, `you/pr-card`). A Part that didn't load is not kept.
    /// A mod with TypeScript or JSX has it read first, beside the line (`RunnerRequest.transform`): the runner reads it
    /// on a queue of its own while the other Parts go on drawing, and the load in the line finds it in its cache.
    @discardableResult
    func load(part: String, entry: String, files: [String: String]) async -> RunnerReply {
        if files.keys.contains(where: PartModules.isTyped) {
            let service = Self.service(for: part)
            transforming[service, default: 0] += 1
            let read = await exchange(.transform(part: part, entry: entry, files: files))
            transforming[service, default: 0] -= 1
            if read.status == .unavailable || read.runnerEnded == true {
                // The runner ended while it read this mod's TypeScript: the ending is this mod's, whatever else was
                // asked meanwhile (`ask` leaves it out). The load in the line goes on as after any ending.
                endedWhileTransforming[service] = .now
                if noteEnding(part) { return RunnerReply(.disabled, error: off[part]) }
            } else if read.status == .timeout {
                // Its TypeScript took longer than the transform's clock: nothing to load, and no use trying again in
                // the line, which would wait as long.
                return read
            }
        }
        return await inLine { client in
            await client.loadNow(part: part, entry: entry, files: files)
        }
    }

    /// What a herdr mod's code would run (P8.9 S5), read in the runner beside the line: nothing is loaded and none of
    /// the mod's code runs. `files` by their own names.
    /// One at a time: a second one waits here, not in the service, where its wait would count as no answer.
    func read(part: String, entry: String, files: [String: String]) async -> RunnerReply {
        let before = reading
        let mine = Task { [weak self] () -> RunnerReply in
            _ = await before?.value
            guard let self else { return RunnerReply(.unavailable) }
            return await self.readNow(part: part, entry: entry, files: files)
        }
        reading = mine
        return await mine.value
    }

    private func readNow(part: String, entry: String, files: [String: String]) async -> RunnerReply {
        if let why = off[part] { return RunnerReply(.disabled, error: why) }
        let reply = await exchange(.read(part: part, entry: entry, files: files))
        // The service ended while it read this one, by its own word or by a crash: the ending is this mod's, never the
        // ones drawing meanwhile, and a second one in a minute is the last.
        if reply.runnerEnded == true || reply.status == .unavailable {
            endedWhileTransforming[Self.service(for: part)] = .now
            _ = noteEnding(part)
        }
        return reply
    }

    private func loadNow(part: String, entry: String, files: [String: String]) async -> RunnerReply {
        off[part] = nil
        failures[part] = nil
        if loaded[part] == nil { lastTrees[part] = nil }
        loaded[part] = nil
        var reply = await exchange(.load(part: part, entry: entry, files: files))
        if saysRestarted(reply, part: nil) {
            // Loading it ended the runner. The others get their fresh start; this one may try again once. An ending
            // while another mod's TypeScript was read beside the line is that mod's.
            let isOff = endingBesideTransform(in: Self.service(for: part)) ? false : noteEnding(part)
            await reloadAll(afterEnding: true, in: Self.service(for: part))
            if isOff { return RunnerReply(.disabled, error: off[part]) }
            if reply.runnerEnded == true { return reply }
            reply = await exchange(.load(part: part, entry: entry, files: files))
            if saysRestarted(reply, part: nil) {
                _ = noteEnding(part)
                await reloadAll(afterEnding: true, in: Self.service(for: part))
                return off[part].map { RunnerReply(.disabled, error: $0) } ?? reply
            }
        }
        if reply.status == .ok { loaded[part] = Source(entry: entry, files: files) }
        return reply
    }

    func unload(part: String) async {
        await inLine { client in
            client.forget(part)
            _ = await client.exchange(.unload(part: part))
        }
    }

    private func forget(_ part: String) {
        loaded[part] = nil
        lastTrees[part] = nil
        renderAsked[part] = nil
        renderedAt[part] = nil
        drawnWake[part] = nil
        off[part] = nil
        failures[part] = nil
        endings[part] = nil
        if focused == part { focused = nil }
    }

    /// Draws a Part with `data` (a JSON object). Draws of one Part are spaced `renderInterval` apart, and one that
    /// a newer call overtook while waiting is dropped.
    func render(part: String, data: String) async -> PartRender {
        let mine = (renderAsked[part] ?? 0) + 1
        renderAsked[part] = mine
        if let last = renderedAt[part] {
            let wait = last + renderInterval - ContinuousClock.now
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard renderAsked[part] == mine else { return .superseded }
        }
        renderedAt[part] = ContinuousClock.now
        let reply = await inLine { client in await client.ask(part, .render(part: part, data: data)) }
        if reply.restarted == true { considerShedding() }
        guard reply.status == .ok, let json = reply.tree, let tree = try? PartTree.read(Data(json.utf8)) else {
            var failed = reply
            if reply.status == .ok {
                failed.status = .exception
                failed.error = "the runner's tree could not be read"
            }
            return .failed(failed, last: lastTrees[part])
        }
        // Unloaded while it drew: nothing of it is kept.
        if loaded[part] != nil {
            lastTrees[part] = tree
            drawnWake[part] = reply.wake
        }
        return .tree(tree, ms: reply.ms ?? 0, log: reply.log)
    }

    /// What the Part's last draw said of its next timer, once: nil when it said none or was taken already.
    func takeWake(_ part: String) -> Double? { drawnWake.removeValue(forKey: part) }

    /// Hands an event to a Part's `onEvent`. `payload` is JSON; `data` the copy's last composed data, a JSON object
    /// (docs/39 section 1.1). The caller draws again after `.ok`, and decides on the reply's `effects`.
    func event(part: String, _ event: PartEvent, payload: String = "null", data: String? = nil) async -> RunnerReply {
        let reply = await inLine { client in await client.ask(part, .event(part: part, event: event, payload: payload, data: data)) }
        if reply.restarted == true { considerShedding() }
        return reply
    }

    /// Calls a Part's `marks(data)` and `sends(data)` (I3) with one project's data (a JSON object). The reply's
    /// `marks` and `sends` are its JSON, read by the caller as untrusted.
    func derive(part: String, data: String) async -> RunnerReply {
        let reply = await inLine { client in await client.ask(part, .derive(part: part, data: data)) }
        if reply.restarted == true { considerShedding() }
        return reply
    }

    /// Says which Part's slot has the keyboard; only that one gets key events. The service that held the focus
    /// before is told no Part of its has it any more.
    func focus(part: String?) async {
        await inLine { client in
            let before = client.focused.map(Self.service(for:))
            client.focused = part
            let service = Self.service(for: part)
            if let before, before != service {
                let reply = await client.exchange(.focus(part: nil), to: before)
                if client.saysRestarted(reply, part: nil) { await client.reloadAll(in: before) }
            }
            let reply = await client.exchange(.focus(part: part), to: service)
            if client.saysRestarted(reply, part: part) { await client.reloadAll(in: service) }
        }
    }

    /// What one service holds (the mods' by default).
    func stats(of service: Service = .mods) async -> RunnerStats? {
        await inLine { client in await client.exchange(.stats, to: service).stats }
    }

    #if DEBUG
    func probe(of service: Service = .mods) async -> [String: String]? {
        await inLine { client in await client.exchange(.probe, to: service).probe }
    }

    /// For tests: one request as it is, with none of the client's care around it.
    func sendRaw(_ request: RunnerRequest) async -> RunnerReply {
        await inLine { client in await client.exchange(request) }
    }
    #endif

    // MARK: Shedding memory

    /// After a Part was reset: when the process holds more than its base, its Parts' own heaps and one Part's cap,
    /// it is not handing the failed Part's pages back (P1.3), so it is restarted and every Part that is on is
    /// loaded again. Their states start over, which is why the test counts what the Parts hold now.
    private func considerShedding() {
        guard !shedding else { return }
        shedding = true
        Task {
            defer { shedding = false }
            for attempt in 0..<2 {
                try? await Task.sleep(for: shedAfter)
                var over: [Service] = []
                for service in Service.allCases where loaded.keys.contains(where: { Self.service(for: $0) == service }) {
                    if let stats = await stats(of: service), PartsRunnerClient.holdsTooMuch(stats) { over.append(service) }
                }
                guard !over.isEmpty else { return }
                // Above it twice in a row: now.
                if attempt > 0 { await shedMemory(over) }
            }
        }
    }

    nonisolated static func holdsTooMuch(_ stats: RunnerStats) -> Bool {
        let heaps = stats.parts.values.reduce(0) { $0 + UInt64(max($1, 0)) }
        return stats.footprint > stats.baseFootprint + heaps + UInt64(RunnerLimits.memoryBytes)
    }

    /// Ends a service's process, in its turn in the line, and loads every Part of it that is on into the next one.
    func shedMemory(_ services: [Service] = [.mods]) async {
        await inLine { client in
            for service in services {
                _ = await client.exchange(.quit, to: service)
                await client.reloadAll(afterEnding: true, in: service)
            }
        }
    }
}
