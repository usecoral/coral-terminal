import CoralKit
import CoralParts
import Foundation

private final class ResolverBox {
    let resolve: (String) -> String?
    let canonical: (String) -> String?
    init(_ resolve: @escaping (String) -> String?, canonical: @escaping (String) -> String?) {
        self.resolve = resolve
        self.canonical = canonical
    }
}

/// One Part running: a QuickJS runtime of its own (`qjs_engine.c`) with its modules, its local state and what its
/// last tree said about pointer events. Used from the runner's one queue only.
final class PartRuntime {
    struct Failure: Error {
        var status: RunnerReply.Status
        var message: String
        /// Where it was thrown: one of the Part's own files and the line.
        var file: String?
        var line: Int?
        var column: Int?
    }

    let id: String
    let entry: String
    let files: [String: String]
    /// The Part's local state as JSON (docs/36 §8.2): starts as its `state` export, replaced by what `onEvent` returns.
    private(set) var state = "null"
    /// Its `data` export as JSON: what it asks to read. Nil when it has none.
    private(set) var declaredData: String?
    /// Its `every` export as JSON: a view tick (P2.8). Nil when it has none.
    private(set) var declaredEvery: String?
    private(set) var handlesEvents = false
    /// Which of `marks` and `sends` it exports as functions (I3).
    private(set) var derives: [String] = []
    /// Whether it exports `__wake` (a herdr mod's entry, P8.9 S4): asked after each draw and event.
    private(set) var wakes = false
    /// Keys of the nodes in the last tree that asked for pointer events.
    private(set) var pointerNodes: Set<String> = []
    /// What it wrote with console.log during the last call.
    private(set) var log: String?
    private(set) var lastMs = 0.0
    /// The data of the last draw that ended well, without `state`: what `onEvent` gets as its fourth argument.
    private var lastData: String?

    private var part: OpaquePointer?
    private let box: ResolverBox

    /// A runtime with nothing loaded yet. Nil when the engine couldn't even start (no memory).
    init?(id: String, entry: String, files: [String: String], memory: Int = RunnerLimits.memoryBytes) {
        self.id = id
        self.entry = entry
        self.files = files
        box = ResolverBox({ name in
            guard HostModules.isModuleName(name) else { return nil }
            // A Part's own files and the blocks sent with it come first only outside `coral/`: nothing a Part sends
            // can stand in for one of Coral's modules.
            if name.hasPrefix("coral/") { return HostModules.module(name) }
            return files[name]
        }, canonical: { name in PartRuntime.canonical(name, files: files) })
        part = qpart_new(memory, { opaque, name in
            guard let opaque, let name else { return nil }
            let box = Unmanaged<ResolverBox>.fromOpaque(opaque).takeUnretainedValue()
            return box.resolve(String(cString: name)).flatMap { strdup($0) }
        }, { opaque, name in
            guard let opaque, let name else { return nil }
            let box = Unmanaged<ResolverBox>.fromOpaque(opaque).takeUnretainedValue()
            return box.canonical(String(cString: name)).flatMap { strdup($0) }
        }, Unmanaged.passUnretained(box).toOpaque())
        if part == nil { return nil }
    }

    deinit { qpart_free(part) }

    /// The file an import stands for (`PartModules.resolve`): itself when it was sent; else, for `lib/rows.js`, the
    /// same name in TypeScript (`lib/rows.ts`), as TypeScript's own imports are written; for a block of the person's
    /// own sent as `you/pr-card.tsx`, that. Nil keeps the name, which then resolves or is refused as it is. Never a
    /// `coral/` name: nothing a Part sends stands in for one of Coral's modules. Bare `coral` is the JSX runtime:
    /// Sucrase imports `createElement` from there for `<Row {...r} key={id} />`.
    static func canonical(_ name: String, files: [String: String]) -> String? {
        if name == "coral" { return HostModules.jsxRuntimeName }
        // herdr's modules by the bare names a herdr mod imports them by (P8.9, docs/36 §17.8).
        if let herdr = HerdrModules.bare[name] { return herdr }
        guard !name.hasPrefix("coral/"), files[name] == nil else { return nil }
        return PartModules.resolve(name) { files[$0] != nil }
    }

    var heapBytes: Int { qpart_memory(part) }

    private func failure(_ status: Int32) -> Failure {
        let message = String(cString: qpart_error(part))
        switch Int(status) {
        case QPART_TIMEOUT: return Failure(status: .timeout, message: "stopped: it ran past its time limit")
        case QPART_TRANSFORM_TIMEOUT: return Failure(status: .timeout, message: Self.transformTimeout)
        case QPART_MEMORY:
            // Sucrase's heap grows with the file it reads (vendor/SUCRASE.md): about 150 KB of TypeScript a file.
            return Failure(status: .memory, message: message.contains("TypeScript")
                ? "stopped: it reached its memory limit while its TypeScript was read; keep each file under about 150 KB"
                : "stopped: it reached its memory limit")
        case QPART_TOO_LARGE: return Failure(status: .tooLarge, message: message)
        case QPART_BAD_INPUT: return Failure(status: .refused, message: "the values sent to the mod are not JSON")
        default:
            let place = PartRuntime.place(stack: String(cString: qpart_error_stack(part)), id: id, files: files)
            return Failure(status: .exception, message: message, file: place?.file, line: place?.line, column: place?.column)
        }
    }

    /// The first frame of an error's stack that is in one of the Part's own files, as its author names the file:
    /// `view.js`, `lib/rows.js`, or `you/pr-card` for a block sent with it. A frame reads `at view (bread/view.js:12:5)`
    /// or, for code that didn't compile, `at bread/view.js:3:10`. The stack is the Part's to write (`err.stack = …`),
    /// so only a name that is one of the files sent counts, and the line is a number or nothing.
    static func place(stack: String, id: String, files: [String: String]) -> (file: String, line: Int, column: Int?)? {
        for frame in stack.split(separator: "\n").prefix(16) {
            var text = frame.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("at ") else { continue }
            text.removeFirst(3)
            if text.hasSuffix(")"), let open = text.lastIndex(of: "(") { text = String(text[text.index(after: open)...].dropLast()) }
            // name:line:column, read from the end: a name holds no colon, but nothing here leans on that.
            let words = text.split(separator: ":", omittingEmptySubsequences: false)
            guard words.count >= 3, let line = Int(words[words.count - 2]), line > 0, let column = Int(words[words.count - 1]) else { continue }
            let name = words.dropLast(2).joined(separator: ":")
            guard files[name] != nil else { continue }
            return (name.hasPrefix(id + "/") ? String(name.dropFirst(id.count + 1)) : name, line, column > 0 ? column : nil)
        }
        return nil
    }

    private func takeLog() {
        if let text = qpart_take_log(part) {
            log = String(cString: text)
            free(text)
        } else {
            log = nil
        }
    }

    /// What a read-ahead past its own clock says: the clock is for all of a mod's TypeScript together.
    static let transformTimeout = "stopped: it took too long to read all its TypeScript; make it smaller or write it as .js"

    /// The read-ahead alone (`RunnerRequest.transform`): what Sucrase makes of the files goes into the runner's cache
    /// for the load that follows. Nothing is loaded and none of the mod's code runs.
    func readAhead() throws(Failure) {
        let status = qpart_read_ahead(part, entry, RunnerLimits.transformBudgetMs)
        guard status == QPART_OK else { throw failure(status) }
    }

    /// Loads the entry and its imports and reads the `data` and `state` exports.
    func load() throws(Failure) {
        defer { takeLog() }
        let status = qpart_load(part, entry, files.keys.contains(where: PartModules.isTyped) ? 1 : 0, RunnerLimits.transformBudgetMs,
                                RunnerLimits.loadBudgetMs)
        guard status == QPART_OK else { throw failure(status) }
        guard qpart_has_function(part, "view") == 1 else {
            throw Failure(status: .exception, message: "\(entry) must export a function named view")
        }
        handlesEvents = qpart_has_function(part, "onEvent") == 1
        derives = Self.deriveNames.filter { qpart_has_function(part, $0) == 1 }
        wakes = qpart_has_function(part, "__wake") == 1
        declaredData = try export("data", limit: RunnerLimits.stateBytes)
        // A tick Coral can't read (too large, not data) is no reason to refuse the mod: the app says why in its log.
        do {
            declaredEvery = try export("every", limit: 256)
        } catch {
            declaredEvery = "\"(unreadable)\""
        }
        state = try export("state", limit: RunnerLimits.stateBytes) ?? "null"
    }

    /// Coral's own module alone (`HerdrReader`): loaded, and one of its functions called with `arguments` (JSON), on a
    /// clock and a stack of its own. Never a mod's.
    func runOwn(_ function: String, arguments: String, budgetMs: Double, stack: Int, limit: Int) throws(Failure) -> String {
        qpart_set_stack(part, stack)
        var status = qpart_load(part, entry, 0, 0, RunnerLimits.loadBudgetMs)
        guard status == QPART_OK else { throw failure(status) }
        var out: UnsafeMutablePointer<CChar>?
        status = qpart_call(part, function, arguments, budgetMs, limit, &out)
        defer { free(out) }
        guard status == QPART_OK, let out else { throw failure(status) }
        return String(cString: out)
    }

    /// An export as JSON, nil when there is none.
    private func export(_ name: String, limit: Int) throws(Failure) -> String? {
        var out: UnsafeMutablePointer<CChar>?
        let status = qpart_get(part, name, limit, &out)
        defer { free(out) }
        if status == QPART_MISSING { return nil }
        guard status == QPART_OK else { throw failure(status) }
        return out.map { String(cString: $0) }
    }

    /// `acts`: what coral/host may do in it (`QPART_ACTS_*`); `dataArgument`: which argument localStorage and
    /// `shared()` read, -1 for none.
    private func call(_ function: String, arguments: String, limit: Int, acts: Int32 = Int32(QPART_ACTS_NONE),
                      dataArgument: Int32 = -1) throws(Failure) -> String? {
        var out: UnsafeMutablePointer<CChar>?
        let start = DispatchTime.now().uptimeNanoseconds
        qpart_prepare_call(part, acts, dataArgument)
        let status = qpart_call(part, function, arguments, RunnerLimits.callBudgetMs, limit, &out)
        lastMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        defer { free(out) }
        takeLog()
        guard status == QPART_OK else { throw failure(status) }
        return out.map { String(cString: $0) }
    }

    /// `view({ …data, state })` as a checked tree, back as JSON. `data` is a JSON object.
    func render(data: String) throws(Failure) -> String {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else {
            throw Failure(status: .refused, message: "data must be a JSON object")
        }
        // The state goes in last, so a `state` in the data can't replace the Part's own.
        let body = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        let props = body.isEmpty ? "{\"state\":\(state)}" : "{\(body),\"state\":\(state)}"
        // view() only draws: an act in it throws (docs/39 section 1.1); localStorage reads `stored` from its props.
        guard let json = try call("view", arguments: "[\(props)]", limit: RunnerLimits.treeBytes, acts: Int32(QPART_ACTS_VIEW),
                                  dataArgument: 0) else {
            throw Failure(status: .exception, message: "view() returned nothing")
        }
        // Read as the host will read it: the limits apply here too, and what goes back is a tree and nothing else.
        let tree: PartNode
        do {
            tree = try PartTree.read(Data(json.utf8))
        } catch is PartTree.TooDeep {
            throw Failure(status: .tooLarge, message: "the tree is nested too deep")
        } catch is PartTree.TooLarge {
            throw Failure(status: .tooLarge, message: "the tree is too large")
        } catch {
            throw Failure(status: .exception, message: "view() must return a node made with coral/primitives or a block")
        }
        var asked: Set<String> = []
        PartRuntime.collectPointerNodes(tree, into: &asked)
        pointerNodes = asked
        guard let written = try? PartTree.write(tree) else { throw Failure(status: .exception, message: "the tree can't be written") }
        lastData = trimmed
        return String(decoding: written, as: UTF8.self)
    }

    /// The exports Coral calls with a project's data to mark tabs and offer sends (I3).
    static let deriveNames = ["marks", "sends"]
    /// What one of them may hand back, as JSON.
    static let deriveBytes = 256 * 1024

    /// `marks(data)` and `sends(data)`, each it exports, as JSON. Like `view()`, neither may act (an act throws); their
    /// data is their own argument, never the view's state.
    func derive(data: String) throws(Failure) -> (marks: String?, sends: String?) {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { throw Failure(status: .refused, message: "data must be a JSON object") }
        var out: [String: String] = [:]
        for name in derives {
            out[name] = try call(name, arguments: "[\(trimmed)]", limit: Self.deriveBytes, acts: Int32(QPART_ACTS_VIEW), dataArgument: 0) ?? "null"
        }
        return (out["marks"], out["sends"])
    }

    /// When its next timer is due, in ms (`__wake()`), after a draw or an event that ended well: nil for none. Its own
    /// call, which may do nothing (no act, no data); what it logs and its time join the call's before it.
    /// One that throws or runs past its budget is the call's failure: the mod's code can reach what it uses (review).
    func wake() throws(Failure) -> Double? {
        guard wakes else { return nil }
        let said = log, took = lastMs
        defer {
            let both = [said, log].compactMap { $0 }.joined()
            log = both.isEmpty ? nil : both
            lastMs += took
        }
        let answer = try call("__wake", arguments: "[]", limit: 64)
        guard let answer, let ms = Double(answer), ms.isFinite, ms >= 0 else { return nil }
        return ms
    }

    private static func collectPointerNodes(_ node: PartNode, into keys: inout Set<String>) {
        if let key = node.key, node["pointer"]?.bool == true { keys.insert(key) }
        for child in node.children { collectPointerNodes(child, into: &keys) }
    }

    /// `onEvent(name, payload, state, data)`; what it returns is the next state (nothing returned keeps it). `data` is
    /// the data `view()` last drew with, a JSON object, unless one is given; `{}` before any draw (docs/39 section 1.1). Returns the acts it queued
    /// through coral/host, a JSON array, or nil for none; a call that threw queued nothing.
    func event(_ name: String, payload: String, data: String? = nil) throws(Failure) -> String? {
        guard handlesEvents else { return nil }
        guard let nameJSON = String(data: RunnerCoding.encode(name), encoding: .utf8) else { return nil }
        let payload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        // What view() last drew with, unless the caller says otherwise (docs/39 section 1.1).
        let data = (data ?? lastData ?? "{}").trimmingCharacters(in: .whitespacesAndNewlines)
        guard data.hasPrefix("{"), data.hasSuffix("}") else { throw Failure(status: .refused, message: "data must be a JSON object") }
        let arguments = "[\(nameJSON),\(payload.isEmpty ? "null" : payload),\(state),\(data)]"
        // A call that throws drops its acts in the engine: nothing of them is copied here.
        if let next = try call("onEvent", arguments: arguments, limit: RunnerLimits.stateBytes, acts: Int32(QPART_ACTS_EVENT),
                               dataArgument: 3) { state = next }
        guard let effects = qpart_take_effects(part) else { return nil }
        defer { free(effects) }
        return String(cString: effects)
    }
}
