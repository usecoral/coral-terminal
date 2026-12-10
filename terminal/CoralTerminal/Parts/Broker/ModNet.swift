import AppKit
import CoralKit
import CoralParts
import Foundation
import Observation

/// K11 · a mod's network by domain (docs/39 section 13). Three ways in, one set of rules:
/// - `fetch(url, { method, headers, body, parse, onResult })` from `coral/host`: GET or POST, on any event (a read like
///   a file's), its answer to `onResult` as `{ ok, status, headers, value, size, truncated }`;
/// - a data entry `{ fetch: "https://…", parse, every, headers }`: a GET while a copy shows, every `every` (never under
///   `PartManifest.everyFloor`), on `data.refresh`, handed to the view as the same shape plus `at`;
/// - a picture whose `src` is `https://…` (`image`): fetched by Coral, decoded off the main thread, kept per mod.
///
/// Every one needs a domain under `powers.net` that covers the address, the person's yes in the copy's project (the
/// card's "Reach …" row), and the mod not paused. The request itself is `NetClient`'s: resolved and checked address,
/// TLS to the declared name, no cookie, cache, proxy or login. Limits per mod: `Limits.atOnce` requests at a time and
/// `Limits.perMinute` a minute (entries included); pictures have their own. The power log has each request's method,
/// host and byte counts, never its path, headers or body.
@MainActor
@Observable
final class ModNet {
    struct Limits {
        var perMinute = 60
        var atOnce = 4
        var picturesPerMinute = 120
        var picturesAtOnce = 4
        var pictureBytes = 10 * 1024 * 1024
        /// The longest side a remote picture's header may say; larger is never decoded.
        var pictureSide = 4096
        var picturesKept = 64
        /// What one mod's kept pictures may take decoded, in all (a still is width × height × 4; a GIF every frame).
        var pictureMemory = 96 * 1024 * 1024
        /// Addresses remembered as failed, per mod, at most.
        var failedKept = 512
        /// A picture that failed is not asked for again for this long.
        var pictureRetry: Double = 60
        /// `fetch` data entries one mod may have.
        var entries = 4
        /// A refresh of an entry asked again within this many seconds fetches nothing.
        var refreshGap: Double = 5
    }

    @ObservationIgnored var limits = Limits()
    @ObservationIgnored private weak var manager: PartsManager?
    /// The client for a mod's domains. Tests put one of their own here, which reaches their own server.
    @ObservationIgnored var client: @MainActor (_ domains: [String]) -> NetClient = { NetClient(domains: $0) }
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Waits this many seconds; throws when cancelled. Tests put a clock of their own here.
    @ObservationIgnored var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    @ObservationIgnored private var inFlight: [String: Int] = [:]
    @ObservationIgnored private var startedAt: [String: [Date]] = [:]
    /// Requests sent, by mod (tests read it).
    @ObservationIgnored private(set) var sent: [String: Int] = [:]

    init(_ manager: PartsManager?) {
        self.manager = manager
    }

    private static let instances = NSMapTable<PartsManager, ModNet>.weakToStrongObjects()

    static func of(_ manager: PartsManager) -> ModNet? { instances.object(forKey: manager) }

    static func register(_ manager: PartsManager) {
        let net = ModNet(manager)
        instances.setObject(net, forKey: manager)
        manager.handle("net.fetch") { [weak net] effect, context in net?.fetch(effect, context) ?? .refused("Coral is closing") }
        manager.provide(ModDataProvider(version: { [weak net] in net?.version(of: $0) ?? 0 }, values: { [weak net] in net?.values(for: $0) ?? [:] }))
        manager.whenSynced { [weak net] in net?.synced() }
        manager.whenRemoved { [weak net] in net?.forget($0) }
        manager.whenYesTakenBack { [weak net] in net?.dropPictures(of: $0) }
        manager.whenRefreshed { [weak net, weak manager] _, copy, key in
            let fetched = net?.refresh(copy, key: key) ?? false
            guard let key else { return fetched }
            return manager?.modCopy(copy)?.read.others.contains { $0.kind == "fetch" && $0.key == key } ?? fetched
        }
    }

    // MARK: The request a mod wrote

    /// `fetch`'s values as a request, or why they aren't one. A refusal here counts toward the pause: the mod asked
    /// for what its powers don't allow (another host, a header that is Coral's).
    static func request(_ args: [String: JSONValue], domains: [String]) -> Result<NetRequest, BrokerRefusal> {
        guard let method = NetRequest.Method(rawValue: (args["method"]?.string ?? "GET").uppercased()) else {
            return .failure(BrokerRefusal("method is GET or POST", counts: false))
        }
        let address: NetRules.Address
        switch NetRules.address(args["url"]?.string ?? "", domains: domains) {
        case .failure(let refusal): return .failure(BrokerRefusal(refusal.reason))
        case .success(let found): address = found
        }
        var headers: [(name: String, value: String)] = []
        if case .object(let given)? = args["headers"] {
            guard given.count <= NetClient.maxHeaders else { return .failure(BrokerRefusal("at most \(NetClient.maxHeaders) headers", counts: false)) }
            var total = 0
            for (name, value) in given.sorted(by: { $0.key < $1.key }) {
                guard let text = value.string else { return .failure(BrokerRefusal("a header's value is text", counts: false)) }
                if let problem = NetClient.headerProblem(name, text) { return .failure(BrokerRefusal(problem)) }
                total += name.utf8.count + text.utf8.count
                headers.append((name, text))
            }
            guard total <= NetClient.headerTotal else { return .failure(BrokerRefusal("headers are at most \(NetClient.headerTotal / 1024) KB in all", counts: false)) }
        }
        var body: Data?
        if let text = args["body"]?.string {
            guard method == .post else { return .failure(BrokerRefusal("a body goes with POST only", counts: false)) }
            body = Data(text.utf8)
            guard body!.count <= NetClient.bodyMax else { return .failure(BrokerRefusal("a body is at most \(NetClient.bodyMax / 1024) KB", counts: false)) }
        }
        return .success(NetRequest(method: method, address: address, headers: headers, body: body))
    }

    /// What the power log says of a request: the method and the host, nothing of the path.
    static func summary(_ args: [String: JSONValue]) -> String {
        let method = (args["method"]?.string ?? "GET").uppercased()
        let host = URLComponents(string: args["url"]?.string ?? "")?.host?.lowercased() ?? "?"
        return "\(PartFinding.plain(method, limit: 8)) \(PartFinding.plain(host, limit: 120))"
    }

    // MARK: fetch from coral/host

    func fetch(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let onResult = effect.args["onResult"]?.string
        let mod = context.mod, summary = Self.summary(effect.args)
        guard let parse = ModData.Parse(rawValue: effect.args["parse"]?.string ?? "text") else {
            return refused(context, onResult, "parse is \"text\", \"json\" or \"lines\"")
        }
        guard let manager, let broker = manager.broker else { return refused(context, onResult, "Coral is closing") }
        guard let project = context.project, let folder = manager.projectFolder?(project) else {
            return refused(context, onResult, "a mod reaches the network only where it shows in a project")
        }
        if case .failure(let refusal) = broker.checkNet(context.manifest, project: folder, summary: summary) {
            return refused(context, onResult, refusal.reason)
        }
        let request: NetRequest
        switch Self.request(effect.args, domains: context.manifest.powers.net) {
        case .failure(let refusal): return refused(context, onResult, broker.refuseNet(mod, summary: summary, refusal).reason)
        case .success(let made): request = made
        }
        if let over = admit(mod) {
            return refused(context, onResult, broker.refuseNet(mod, summary: summary, BrokerRefusal(over, counts: false, retryable: true)).reason)
        }
        let client = client(context.manifest.powers.net)
        let answer = context.answer
        let logFolder = manager.folder
        Task { [weak self] in
            let result = await client.send(request)
            guard let self else { return }
            self.done(mod)
            switch result {
            case .success(let reply):
                broker.noteNet(mod, project: folder, summary: summary, (200..<300).contains(reply.status) ? .ran : .failed,
                               reason: "status \(reply.status), sent \(reply.sent) bytes", sent: reply.sent, received: reply.received)
                if let onResult { _ = answer(onResult, Self.payload(reply, parse, cap: ModFileRules.resultBytes)) }
            case .failure(let refusal):
                broker.noteNet(mod, project: folder, summary: summary, refusal.reason.hasPrefix("no answer") ? .timedOut : .failed, reason: refusal.reason)
                PartFiles.log("fetch: \(summary): \(PartFinding.plain(refusal.reason, limit: 200))\n", for: mod, in: logFolder)
                if let onResult { _ = answer(onResult, Self.failure(refusal.reason)) }
            }
        }
        return .done
    }

    private func refused(_ context: ModEffectContext, _ onResult: String?, _ reason: String) -> ModEffectOutcome {
        if let onResult { _ = context.answer(onResult, Self.failure(reason)) }
        return .refused(reason)
    }

    static func failure(_ reason: String) -> JSONValue {
        .object(["ok": .bool(false), "status": .number(0), "error": .string(PartFinding.plain(reason, limit: 300))])
    }

    /// The answer a mod gets: `ok` for a 2xx status, the status, the kept headers, the body as `parse` says (at most
    /// `cap` as JSON: text and lines are cut, JSON that doesn't fit is an error), its size and whether it was cut.
    nonisolated static func payload(_ reply: NetReply, _ parse: ModData.Parse, cap: Int) -> JSONValue {
        var fields: [String: JSONValue] = [
            "ok": .bool((200..<300).contains(reply.status)), "status": .number(Double(reply.status)),
            "headers": .object(reply.headers.mapValues(JSONValue.string)), "size": .number(Double(reply.body.count)),
        ]
        if reply.body.isEmpty {
            fields["value"] = parse == .json ? .null : parse == .lines ? .array([]) : .string("")
            fields["truncated"] = .bool(reply.truncated)
            return .object(fields)
        }
        if parse == .json, reply.truncated {
            fields["ok"] = .bool(false)
            fields["error"] = .string("the reply is larger than \(NetClient.Limits().bodyBytes / 1024 / 1024) MB, too large for JSON")
            fields["value"] = .null
            fields["truncated"] = .bool(true)
            return .object(fields)
        }
        switch ModFiles.parsed(reply.body, parse, cap: cap) {
        case .success(let parsed):
            fields["value"] = parsed.value
            fields["truncated"] = .bool(parsed.truncated || reply.truncated)
        case .failure(let refusal):
            fields["ok"] = .bool(false)
            fields["error"] = .string(refusal.reason.replacingOccurrences(of: "the file", with: "the reply"))
            fields["value"] = .null
            fields["truncated"] = .bool(reply.truncated)
        }
        return .object(fields)
    }

    /// Takes one of the mod's requests, or says which limit holds it back.
    private func admit(_ mod: String) -> String? {
        let time = now()
        var recent = (startedAt[mod] ?? []).filter { time.timeIntervalSince($0) < 60 }
        guard inFlight[mod, default: 0] < limits.atOnce else { return "\(limits.atOnce) requests at once at most; wait for one to end" }
        guard recent.count < limits.perMinute else { return "\(limits.perMinute) requests a minute at most" }
        recent.append(time)
        startedAt[mod] = recent
        inFlight[mod, default: 0] += 1
        sent[mod, default: 0] += 1
        return nil
    }

    private func done(_ mod: String) {
        inFlight[mod] = max(0, inFlight[mod, default: 0] - 1)
    }

    // MARK: Data entries

    struct Entry: Equatable {
        let key: String
        let url: String
        let parse: ModData.Parse
        let every: Int?
        let headers: [String: String]
    }

    /// A mod's `fetch` entries, and what was dropped or changed and why, a line each for its `.log`.
    static func entries(_ read: ModData.Read, max: Int) -> (entries: [Entry], problems: [String]) {
        var entries: [Entry] = [], problems: [String] = []
        for other in read.others where other.kind == "fetch" {
            let shown = PartFinding.plain(other.key, limit: 40)
            guard entries.count < max else {
                problems.append("data.\(shown): \(max) fetch entries at most; this one fetches nothing")
                continue
            }
            guard let url = other.fields["fetch"]?.string else {
                problems.append("data.\(shown): fetch is an https address")
                continue
            }
            if let unknown = other.fields.keys.sorted().first(where: { !["fetch", "parse", "every", "headers"].contains($0) }) {
                problems.append("data.\(shown): \(PartFinding.plain(unknown, limit: 40)) is not a fetch entry's; it has fetch, parse, every and headers")
            }
            var parse = ModData.Parse.json
            if let given = other.fields["parse"] {
                guard let word = given.string, let known = ModData.Parse(rawValue: word) else {
                    problems.append("data.\(shown): parse is \"json\", \"lines\" or \"text\"")
                    continue
                }
                parse = known
            }
            var every: Int?
            if let given = other.fields["every"] {
                if let seconds = ModScreenFeed.seconds(given) {
                    if seconds < PartManifest.everyFloor {
                        problems.append("data.\(shown): every is \(PartManifest.everyFloor)s at least; it fetches every \(PartManifest.everyFloor)s")
                    }
                    every = Swift.max(seconds, PartManifest.everyFloor)
                } else {
                    problems.append("data.\(shown): every is a time, as \"30s\" or \"5m\"; it fetches only when shown and on data.refresh")
                }
            }
            var headers: [String: String] = [:]
            if case .object(let given)? = other.fields["headers"] {
                for (name, value) in given { if let text = value.string { headers[name] = text } }
            }
            entries.append(Entry(key: other.key, url: url, parse: parse, every: every, headers: headers))
        }
        return (entries, problems)
    }

    /// What one copy's clock fetches for: the same while it runs; anything else starts it over.
    struct Spec: Equatable {
        let mod: String
        let project: String
        let folder: String
        let entries: [Entry]
        let manifest: PartManifest
    }

    @ObservationIgnored private(set) var specs: [String: Spec] = [:]
    @ObservationIgnored private var loops: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var values: [String: [String: JSONValue]] = [:]
    @ObservationIgnored private var versions: [String: Int] = [:]
    @ObservationIgnored private var due: [String: [String: Date]] = [:]
    /// Each entry's request in flight, by a token of its own: a clock that starts over can send again at once, and an
    /// old answer never clears the new one's slot.
    @ObservationIgnored private var fetching: [String: UUID] = [:]
    @ObservationIgnored private var lastRefresh: [String: Date] = [:]
    @ObservationIgnored private var said: [String: ModData.Read] = [:]

    func version(of copy: ModCopy) -> Int { versions[copy.name] ?? 0 }

    /// Each fetch entry's last answer, `null` until one came or while it can't fetch.
    func values(for copy: ModCopy) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for other in copy.read.others where other.kind == "fetch" {
            out[other.key] = values[copy.name]?[other.key] ?? .null
        }
        return out
    }

    /// What may fetch was worked out again: the clocks of copies that may fetch now start, the others stop.
    func synced() {
        guard let manager else { return }
        var next: [String: Spec] = [:]
        for name in manager.isStopped ? [] : manager.shownCopies {
            guard let copy = manager.modCopy(name), copy.read.others.contains(where: { $0.kind == "fetch" }) else { continue }
            let (entries, problems) = Self.entries(copy.read, max: limits.entries)
            if said[copy.mod] != copy.read {
                said[copy.mod] = copy.read
                for problem in problems { PartFiles.log(problem + "\n", for: copy.mod, in: manager.folder) }
            }
            guard !manager.feed.asleep, !entries.isEmpty, let project = copy.project, let folder = manager.projectFolder?(project),
                  manager.hasYes(copy.mod, project: project) else { continue }
            next[name] = Spec(mod: copy.mod, project: project, folder: folder, entries: entries, manifest: copy.manifest)
        }
        for (name, spec) in specs where next[name] != spec { stop(name) }
        for (name, spec) in next where specs[name] != spec { start(name, spec) }
        // A picture is kept only while its mod has the yes in its project (Don't allow, a pause, new powers).
        var checked: [String: Bool] = [:]
        for key in pictures.keys {
            let parts = key.split(separator: "\u{0}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let pair = parts[0] + "\u{0}" + parts[1]
            if checked[pair] == nil { checked[pair] = manager.hasYes(parts[0], project: parts[1]) }
            if checked[pair] == false {
                pictures[key] = nil
                pictureCost[key] = nil
                pictureOrder[parts[0]]?.removeAll { $0 == key }
            }
        }
    }

    private func start(_ name: String, _ spec: Spec) {
        specs[name] = spec
        due[name] = Dictionary(uniqueKeysWithValues: spec.entries.map { ($0.key, now()) })
        restart(name)
    }

    private func stop(_ name: String) {
        guard specs.removeValue(forKey: name) != nil else { return }
        loops.removeValue(forKey: name)?.task.cancel()
        due[name] = nil
        lastRefresh = lastRefresh.filter { !$0.key.hasPrefix(name + "\u{0}") }
        fetching = fetching.filter { !$0.key.hasPrefix(name + "\u{0}") }
        // What it fetched is no one's once it can't fetch: off screen, no yes, asleep.
        if values.removeValue(forKey: name) != nil {
            versions[name, default: 0] += 1
            manager?.providedDataChanged(copies: [name])
        }
    }

    /// The mod is gone: nothing of it fetches or is kept.
    func forget(_ mod: String) {
        for (name, spec) in specs where spec.mod == mod { stop(name) }
        said[mod] = nil
        startedAt[mod] = nil
        dropPictures(of: mod)
    }

    /// `data.refresh` for this copy: the entry with `key` (all when nil) fetches now. False when nothing did.
    func refresh(_ name: String, key: String?) -> Bool {
        guard let spec = specs[name] else { return false }
        var any = false
        for entry in spec.entries where key == nil || entry.key == key {
            let slot = name + "\u{0}" + entry.key
            if let last = lastRefresh[slot], now().timeIntervalSince(last) < limits.refreshGap { continue }
            lastRefresh[slot] = now()
            due[name]?[entry.key] = now()
            any = true
        }
        if any { restart(name) }
        return any
    }

    private func restart(_ name: String) {
        loops.removeValue(forKey: name)?.task.cancel()
        guard specs[name] != nil else { return }
        let id = UUID()
        loops[name] = (id, Task { [weak self] in
            await self?.loop(name)
            if self?.loops[name]?.id == id { self?.loops[name] = nil }
        })
    }

    /// Whether a copy's clock runs (tests read it).
    func ticking(_ name: String) -> Bool { loops[name] != nil }

    private func loop(_ name: String) async {
        while !Task.isCancelled, let spec = specs[name] {
            guard manager?.isStopped == false else { return }
            let time = now()
            for entry in spec.entries {
                guard let at = due[name]?[entry.key], at <= time else { continue }
                // Held back by the limits: tried again after the floor, never in a tight loop.
                let next = fetchEntry(name, spec, entry) ? entry.every.map(Double.init) : Double(PartManifest.everyFloor)
                due[name]?[entry.key] = next.map { time.addingTimeInterval($0) } ?? .distantFuture
            }
            guard let next = due[name]?.values.min(), next < .distantFuture else { return }
            do { try await sleep(max(0, next.timeIntervalSince(now()))) } catch { return }
        }
    }

    /// Sends one entry's GET; false when a limit held it back (not sent).
    private func fetchEntry(_ name: String, _ spec: Spec, _ entry: Entry) -> Bool {
        guard let manager, let broker = manager.broker else { return true }
        let slot = name + "\u{0}" + entry.key
        guard fetching[slot] == nil else { return true }
        var args: [String: JSONValue] = ["url": .string(entry.url), "method": .string("GET")]
        args["headers"] = .object(entry.headers.mapValues(JSONValue.string))
        let summary = Self.summary(args)
        if case .failure = broker.checkNet(spec.manifest, project: spec.folder, summary: summary, scheduled: true) { return true }
        let request: NetRequest
        switch Self.request(args, domains: spec.manifest.powers.net) {
        case .failure(let refusal):
            broker.refuseNet(spec.mod, summary: summary, refusal, scheduled: true)
            set(name, entry.key, .object(["error": .string(PartFinding.plain(refusal.reason, limit: 300))]))
            return true
        case .success(let made): request = made
        }
        guard admit(spec.mod) == nil else { return false }
        let token = UUID()
        fetching[slot] = token
        let client = client(spec.manifest.powers.net)
        let mod = spec.mod, folder = spec.folder, parse = entry.parse, key = entry.key
        Task { [weak self] in
            let result = await client.send(request)
            guard let self else { return }
            self.done(mod)
            if self.fetching[slot] == token { self.fetching[slot] = nil }
            var value: JSONValue
            switch result {
            case .success(let reply):
                broker.noteNet(mod, project: folder, summary: summary, (200..<300).contains(reply.status) ? .ran : .failed,
                               reason: "status \(reply.status)", sent: reply.sent, received: reply.received, scheduled: true)
                value = Self.payload(reply, parse, cap: ModData.valueBytes)
            case .failure(let refusal):
                broker.noteNet(mod, project: folder, summary: summary, refusal.reason.hasPrefix("no answer") ? .timedOut : .failed,
                               reason: refusal.reason, scheduled: true)
                value = Self.failure(refusal.reason)
            }
            // Only for the copy and entry that still fetch the same: an answer for a stopped clock goes nowhere.
            guard self.specs[name] == spec else { return }
            if case .object(var fields) = value {
                fields["at"] = .number((self.now().timeIntervalSince1970 * 1000).rounded())
                value = .object(fields)
            }
            self.set(name, key, value)
        }
        return true
    }

    private func set(_ name: String, _ key: String, _ value: JSONValue) {
        let old = values[name]?[key]
        // The same answer again keeps when it first came: no draw for a clock that saw nothing new.
        guard old.map(Self.withoutTime) != Self.withoutTime(value) else { return }
        values[name, default: [:]][key] = value
        versions[name, default: 0] += 1
        manager?.providedDataChanged(copies: [name])
    }

    static func withoutTime(_ value: JSONValue) -> JSONValue {
        guard case .object(var fields) = value else { return value }
        fields["at"] = nil
        return .object(fields)
    }

    // MARK: Pictures

    /// Pictures fetched, by mod, project and address. Read by the views as they draw, so a picture that arrives
    /// draws them again.
    private(set) var pictures: [String: PartPicture] = [:]
    @ObservationIgnored private var pictureOrder: [String: [String]] = [:]
    @ObservationIgnored private var pictureCost: [String: Int] = [:]
    @ObservationIgnored private var pictureLoading: Set<String> = []
    @ObservationIgnored private var pictureFailed: [String: Date] = [:]
    @ObservationIgnored private var picturesStarted: [String: [Date]] = [:]
    @ObservationIgnored private var picturesInFlight: [String: Int] = [:]

    /// The picture `src` (an `https://` address) for a copy of `mod` shown in `project`; nil until it came (the view is
    /// drawn again then), and when it can't come. Called while a view draws, so it only notes what to fetch.
    func picture(_ src: String, mod: String, project: String?) -> PartPicture? {
        let key = [mod, project ?? "", src].joined(separator: "\u{0}")
        if let found = pictures[key] { return found }
        guard let project, !pictureLoading.contains(key) else { return nil }
        if let failed = pictureFailed[key], now().timeIntervalSince(failed) < limits.pictureRetry { return nil }
        pictureFailed[key] = nil
        pictureLoading.insert(key)
        Task { [weak self] in self?.loadPicture(key, src: src, mod: mod, project: project) }
        return nil
    }

    private func loadPicture(_ key: String, src: String, mod: String, project: String) {
        guard let manager, let broker = manager.broker, let manifest = manager.modCopy(mod)?.manifest,
              let folder = manager.projectFolder?(project), manager.hasYes(mod, project: project) else {
            pictureLoading.remove(key)
            return
        }
        let args: [String: JSONValue] = ["url": .string(src), "method": .string("GET"), "headers": .object(["Accept": .string("image/*")])]
        let summary = Self.summary(args) + " (picture)"
        func failed() {
            pictureLoading.remove(key)
            noteFailed(key, mod: mod)
        }
        if case .failure = broker.checkNet(manifest, project: folder, summary: summary, scheduled: true) { return failed() }
        let request: NetRequest
        switch Self.request(args, domains: manifest.powers.net) {
        case .failure(let refusal):
            // A picture off its domains is the mod asking for what it may not: it counts toward the pause.
            broker.refuseNet(mod, summary: summary, refusal)
            PartFiles.log("picture: \(PartFinding.plain(refusal.reason, limit: 200))\n", for: mod, in: manager.folder)
            return failed()
        case .success(let made): request = made
        }
        let time = now()
        var recent = (picturesStarted[mod] ?? []).filter { time.timeIntervalSince($0) < 60 }
        guard picturesInFlight[mod, default: 0] < limits.picturesAtOnce, recent.count < limits.picturesPerMinute else {
            // Asked again on a later draw: not a failure to remember.
            pictureLoading.remove(key)
            return
        }
        recent.append(time)
        picturesStarted[mod] = recent
        picturesInFlight[mod, default: 0] += 1
        var client = client(manifest.powers.net)
        client.limits.bodyBytes = limits.pictureBytes
        let side = limits.pictureSide
        Task { [weak self] in
            let result = await client.send(request)
            var decoded: RemotePicture?
            if case .success(let reply) = result, reply.status == 200, !reply.truncated {
                decoded = await Task.detached(priority: .utility) { Self.decode(reply.body, side: side) }.value
            }
            guard let self else { return }
            self.picturesInFlight[mod] = max(0, self.picturesInFlight[mod, default: 0] - 1)
            self.pictureLoading.remove(key)
            switch result {
            case .success(let reply):
                broker.noteNet(mod, project: folder, summary: summary, decoded == nil ? .failed : .ran,
                               reason: decoded == nil ? "status \(reply.status), not a picture Coral draws" : "status \(reply.status)",
                               sent: reply.sent, received: reply.received, scheduled: true)
            case .failure(let refusal):
                broker.noteNet(mod, project: folder, summary: summary, .failed, reason: refusal.reason, scheduled: true)
            }
            guard let decoded, let picture = decoded.picture() else {
                self.noteFailed(key, mod: mod)
                return
            }
            // A yes taken back while it came: dropped.
            guard self.manager?.hasYes(mod, project: project) == true else { return }
            self.keep(key, picture, mod: mod, cost: decoded.cost)
        }
    }

    private func keep(_ key: String, _ picture: PartPicture, mod: String, cost: Int) {
        var order = pictureOrder[mod] ?? []
        order.removeAll { $0 == key }
        order.append(key)
        pictureCost[key] = cost
        // One pushed out waits as a failed one does, so a view with more pictures than are kept never fetches in a loop.
        func used() -> Int { order.reduce(0) { $0 + (pictureCost[$1] ?? 0) } }
        while order.count > 1, order.count > limits.picturesKept || used() > limits.pictureMemory {
            let old = order.removeFirst()
            pictures[old] = nil
            pictureCost[old] = nil
            noteFailed(old, mod: mod)
        }
        pictureOrder[mod] = order
        pictures[key] = picture
    }

    /// Remembers an address that failed (or was pushed out), so it waits `pictureRetry`; at most `failedKept` a mod.
    private func noteFailed(_ key: String, mod: String) {
        let prefix = mod + "\u{0}"
        let mine = pictureFailed.filter { $0.key.hasPrefix(prefix) }
        if mine.count >= limits.failedKept, let oldest = mine.min(by: { $0.value < $1.value }) { pictureFailed[oldest.key] = nil }
        pictureFailed[key] = now()
    }

    /// Every picture of the mod goes (its yes taken back, the mod gone).
    func dropPictures(of mod: String) {
        let prefix = mod + "\u{0}"
        for key in pictures.keys where key.hasPrefix(prefix) {
            pictures[key] = nil
            pictureCost[key] = nil
        }
        pictureOrder[mod] = nil
        pictureFailed = pictureFailed.filter { !$0.key.hasPrefix(prefix) }
    }

    /// A remote picture decoded off the main thread: a bounded still, or a small animated GIF's bytes (AppKit plays it).
    struct RemotePicture: @unchecked Sendable {
        var still: CGImage?
        var size: CGSize = .zero
        var gif: Data?
        /// An SVG, read by Coral's own reader (V1.4). Held as one picture, so a slow draw is remembered.
        var svg: PartSVGPicture?
        /// What it takes decoded, in bytes.
        var cost = 0

        @MainActor func picture() -> PartPicture? {
            if let svg { return PartPictures.vector(svg) }
            if let gif, let image = NSImage(data: gif), image.isValid { return PartPicture(image: image, animated: true) }
            if let still { return PartPicture(image: NSImage(cgImage: still, size: size)) }
            return nil
        }
    }

    /// The bytes as a picture a mod may show: PNG, JPEG, GIF or SVG by what the data says (never the address), its header no
    /// larger than `side` either way before any pixel is decoded, a still drawn from a copy at most
    /// `PartPictures.side` long; a GIF with more than one frame within `PartPictures`' limits plays, else its first frame.
    nonisolated static func decode(_ data: Data, side: Int) -> RemotePicture? {
        if PartSVG.sniff(data) {
            // The same trial a mod's own SVG gets (V1.6 security audit): read, then drawn once, timed, so the window
            // knows its cost before it draws it larger.
            guard case .success(let picture) = PartPictures.svg(data) else { return nil }
            // What it holds is its shapes, a few times its bytes; it is drawn at the size shown.
            return RemotePicture(svg: picture, cost: data.count * 16)
        }
        // The header as a mod's own picture's is read; a remote one may be larger, up to `side`, and a GIF too large to
        // play shows its first frame.
        // Not deeper than 8 bits a color: a 16-bit picture is decoded at twice the memory its pixels say.
        guard case .success(let header) = PartPictures.header(data), header.width <= side, header.height <= side, header.depth <= 8 else { return nil }
        let source = header.source, type = header.type, width = header.width, height = header.height, count = header.frames
        if count > 1, type == "com.compuserve.gif", count <= PartPictures.frames, max(width, height) <= PartPictures.animatedSide {
            return RemotePicture(gif: data, cost: width * height * 4 * count)
        }
        guard let still = PartPictures.still(source, width: width, height: height, side: PartPictures.side) else { return nil }
        return RemotePicture(still: still.image, size: still.size, cost: still.image.bytesPerRow * still.image.height)
    }
}
