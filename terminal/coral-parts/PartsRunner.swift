import CoralParts
import Foundation

/// The runner's whole behavior, apart from XPC: the loaded Parts, each in its own runtime, and the rules of docs/36
/// §8.1 and §9: a Part that fails is thrown away and loaded fresh alone, three failures in a minute turn it off, key
/// events reach only the Part whose slot has focus and pointer events only a node that asked. One queue calls it.
final class PartsRunner {
    private struct Loaded {
        let entry: String
        let files: [String: String]
        /// Nil once the Part is off.
        var runtime: PartRuntime?
        var failures: [Date] = []
        var offBecause: String?
    }

    private var parts: [String: Loaded] = [:]
    private var focused: String?
    private let baseFootprint = ProcessNumbers.footprint()
    var now: () -> Date = { Date() }

    func handle(_ request: RunnerRequest) -> RunnerReply {
        switch request {
        case .load(let part, let entry, let files): return load(part, entry: entry, files: files)
        case .transform(let part, let entry, let files): return Self.transform(part, entry: entry, files: files)
        case .read(_, let entry, let files): return HerdrReader.read(files, entry: entry)
        case .unload(let part):
            parts[part] = nil
            if focused == part { focused = nil }
            return RunnerReply(.ok)
        case .render(let part, let data): return render(part, data: data)
        case .derive(let part, let data):
            return call(part) { (runtime: PartRuntime) throws(PartRuntime.Failure) -> RunnerReply in
                var reply = RunnerReply(.ok)
                (reply.marks, reply.sends) = try runtime.derive(data: data)
                return reply
            }
        case .event(let part, let event, let payload, let data): return self.event(part, event, payload: payload, data: data)
        case .focus(let part):
            guard part == nil || parts[part!] != nil else { return RunnerReply(.unknownPart) }
            focused = part
            return RunnerReply(.ok)
        case .stats:
            var reply = RunnerReply(.ok)
            reply.stats = RunnerStats(pid: getpid(), footprint: ProcessNumbers.footprint(), baseFootprint: baseFootprint,
                                      parts: parts.compactMapValues { $0.runtime?.heapBytes })
            return reply
        case .quit:
            return RunnerReply(.ok)
        case .transformDelay(let ms):
            #if DEBUG
            qpart_set_transform_delay(ms)
            return RunnerReply(.ok)
            #else
            return RunnerReply(.refused)
            #endif
        case .threadFailures(let count):
            #if DEBUG
            qpart_set_thread_failures(Int32(count))
            return RunnerReply(.ok)
            #else
            return RunnerReply(.refused)
            #endif
        case .probe:
            #if DEBUG
            var reply = RunnerReply(.ok)
            reply.probe = SandboxProbe.run()
            return reply
            #else
            return RunnerReply(.refused)
            #endif
        }
    }

    // MARK: Loading

    /// What a load's files may be, whichever queue asks: nil when they may be loaded.
    private static func refusal(_ id: String, entry: String, files: [String: String]) -> RunnerReply? {
        guard PartsRunner.isPartID(id), files[entry] != nil, entry.hasPrefix(id + "/"),
              files.keys.allSatisfy({ HostModules.isModuleName($0) && !$0.hasPrefix("coral/") }) else {
            return RunnerReply(.refused, error: "a mod's files are named <id>/…, its blocks <author>/<name>; none may be coral/…")
        }
        guard files.count <= RunnerLimits.files, files.values.reduce(0, { $0 + $1.utf8.count }) <= RunnerLimits.sourceBytes else {
            return RunnerReply(.tooLarge, error: "a mod is at most \(RunnerLimits.files) files and \(RunnerLimits.sourceBytes / 1024) KB")
        }
        return nil
    }

    /// The read-ahead alone, on the transform queue: holds none of the runner's state (a runtime of its own, thrown
    /// away), so the Parts loaded go on drawing meanwhile. Its results stay in the engine's cache for the load.
    static func transform(_ id: String, entry: String, files: [String: String]) -> RunnerReply {
        if let refused = refusal(id, entry: entry, files: files) { return refused }
        guard files.keys.contains(where: PartModules.isTyped) else { return RunnerReply(.ok) }
        guard let runtime = PartRuntime(id: id, entry: entry, files: files) else {
            return RunnerReply(.memory, error: "the engine could not start")
        }
        do {
            try runtime.readAhead()
        } catch {
            return RunnerReply(error.status, error: error.message)
        }
        return RunnerReply(.ok)
    }

    private func load(_ id: String, entry: String, files: [String: String]) -> RunnerReply {
        if let refused = Self.refusal(id, entry: entry, files: files) { return refused }
        // Each of Coral's own pieces counts against places of its own, never the person's nor another piece's (P4.6).
        let piece = RunnerLimits.ownPiece(id)
        let own = piece != nil
        let held = parts.keys.filter { RunnerLimits.ownPiece($0) == piece }.count
        guard parts[id] != nil || held < (own ? RunnerLimits.ownPlaces : RunnerLimits.parts) else {
            return RunnerReply(.refused, error: "the runner holds \(RunnerLimits.parts) mods at most")
        }
        // The old copy goes first: a reload never leaves two heaps for one Part.
        parts[id] = nil
        var loaded = Loaded(entry: entry, files: files)
        let (runtime, reply) = start(id, loaded)
        // A Part that didn't load is not held: nothing of it stays behind to take one of the runner's places.
        guard let runtime else { return reply }
        loaded.runtime = runtime
        parts[id] = loaded
        return reply
    }

    /// A fresh runtime with the Part loaded, or the reply that says why not.
    private func start(_ id: String, _ loaded: Loaded) -> (PartRuntime?, RunnerReply) {
        guard let runtime = PartRuntime(id: id, entry: loaded.entry, files: loaded.files) else {
            return (nil, RunnerReply(.memory, error: "the engine could not start"))
        }
        do {
            try runtime.load()
        } catch {
            var reply = RunnerReply(error.status, error: error.message)
            reply.file = error.file
            reply.line = error.line
            reply.column = error.column
            reply.log = runtime.log
            return (nil, reply)
        }
        var reply = RunnerReply(.ok)
        reply.data = runtime.declaredData
        reply.every = runtime.declaredEvery
        reply.handlesEvents = runtime.handlesEvents
        reply.derives = runtime.derives
        reply.log = runtime.log
        return (runtime, reply)
    }

    // MARK: Calls

    private func render(_ id: String, data: String) -> RunnerReply {
        call(id) { (runtime: PartRuntime) throws(PartRuntime.Failure) -> RunnerReply in
            var reply = RunnerReply(.ok)
            reply.tree = try runtime.render(data: data)
            reply.wake = try runtime.wake()
            return reply
        }
    }

    private func event(_ id: String, _ event: PartEvent, payload: String, data: String?) -> RunnerReply {
        guard let loaded = parts[id] else { return RunnerReply(.unknownPart) }
        let name: String
        switch event {
        case .named(let given):
            guard !given.isEmpty, given.utf8.count <= 64, given != "key", given != "pointer" else {
                return RunnerReply(.refused, error: "not an event name")
            }
            name = given
        case .key:
            // A Part never sees a key typed anywhere else (§9.6).
            guard focused == id else { return RunnerReply(.refused, error: "this mod's slot does not have focus") }
            name = "key"
        case .pointer(let node):
            // Only over a node of its own that asked (§9.1).
            guard loaded.runtime?.pointerNodes.contains(node) == true else {
                return RunnerReply(.refused, error: "that node did not ask for pointer events")
            }
            name = "pointer"
        }
        guard payload.utf8.count <= RunnerLimits.stateBytes else { return RunnerReply(.tooLarge, error: "the event's values are too large") }
        return call(id) { (runtime: PartRuntime) throws(PartRuntime.Failure) -> RunnerReply in
            var reply = RunnerReply(.ok)
            // What it asked for goes back only when the call ended well: a failed event did nothing (docs/39 1.1).
            reply.effects = try runtime.event(name, payload: payload, data: data)
            reply.wake = try runtime.wake()
            return reply
        }
    }

    /// Runs `body` on the Part and applies the failure rules to how it ended.
    private func call(_ id: String, _ body: (PartRuntime) throws(PartRuntime.Failure) -> RunnerReply) -> RunnerReply {
        guard var loaded = parts[id] else { return RunnerReply(.unknownPart) }
        guard loaded.runtime != nil else { return RunnerReply(.disabled, error: loaded.offBecause) }
        let (outcome, ms, log) = PartsRunner.run(loaded.runtime!, body)
        var reply: RunnerReply
        switch outcome {
        case .success(let done):
            reply = done
            reply.ms = ms
            reply.log = log
            return reply
        case .failure(let failure):
            reply = RunnerReply(failure.status, error: failure.message)
            reply.file = failure.file
            reply.line = failure.line
            reply.column = failure.column
            reply.ms = ms
            reply.log = log
            // The caller's mistake: the Part itself is sound and keeps running. Everything else is the Part's,
            // a tree too large included: building one costs time whether or not it is sent.
            if failure.status == .refused { return reply }
            let time = now()
            loaded.failures = loaded.failures.filter { time.timeIntervalSince($0) < RunnerLimits.failureWindow } + [time]
            // The failed heap is freed here, before the fresh one is made: nothing else holds the runtime.
            loaded.runtime = nil
            parts[id] = loaded
            if loaded.failures.count >= RunnerLimits.failures {
                loaded.offBecause = "turned off: it failed \(RunnerLimits.failures) times in a minute. Last: \(failure.message)"
                reply.status = .disabled
                reply.error = loaded.offBecause
            } else {
                let (fresh, started) = start(id, loaded)
                loaded.runtime = fresh
                reply.restarted = fresh != nil
                if fresh == nil { loaded.offBecause = started.error }
            }
            parts[id] = loaded
            return reply
        }
    }

    /// The call alone, so its hold on the runtime ends with it.
    private static func run(_ runtime: PartRuntime, _ body: (PartRuntime) throws(PartRuntime.Failure) -> RunnerReply)
        -> (Result<RunnerReply, PartRuntime.Failure>, Double, String?) {
        let outcome: Result<RunnerReply, PartRuntime.Failure>
        do {
            outcome = .success(try body(runtime))
        } catch {
            outcome = .failure(error)
        }
        return (outcome, runtime.lastMs, runtime.log)
    }

    static func isPartID(_ id: String) -> Bool {
        let segments = id.split(separator: "/", omittingEmptySubsequences: false)
        // `you` is where the person's own blocks are named (`you/pr-card`): a mod of that name would share their names.
        return (1...2).contains(segments.count) && HostModules.isModuleName("x/" + id) && !id.hasPrefix("coral/") && id != "coral"
            && segments.first != "you"
    }
}

enum ProcessNumbers {
    /// What the kernel counts as this process's memory.
    static func footprint() -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }
}
