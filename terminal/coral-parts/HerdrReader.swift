import Foundation

/// Reads a herdr mod's code for what it would run (P8.9 S5, docs/36 §17.8): Coral's `herdr-reader.js` on acorn
/// (vendor/ACORN.md), in a QuickJS runtime of its own that is thrown away. The mod's files go in as JSON text; none of
/// its code is loaded or run, and the runtime holds no mod. What comes back is only what the code says: the app's
/// `HerdrPowers` decides, and the broker's match at run time is the guard.
enum HerdrReader {
    private static let name = "coral-reader"

    static func read(_ files: [String: String], entry: String) -> RunnerReply {
        guard files[entry] != nil, files.count <= RunnerLimits.files,
              files.values.reduce(0, { $0 + $1.utf8.count }) <= RunnerLimits.sourceBytes else {
            return RunnerReply(.tooLarge, error: "a mod is at most \(RunnerLimits.files) files and \(RunnerLimits.sourceBytes / 1024) KB")
        }
        guard let reader = source("herdr-reader"), let acorn = source("acorn") else {
            return RunnerReply(.unavailable, error: "this runner has no reader")
        }
        nonisolated(unsafe) var reply = RunnerReply(.memory, error: "the runner couldn't start a thread to read it")
        let done = DispatchSemaphore(value: 0)
        // acorn goes as deep as the code nests: a thread with a stack to match.
        let thread = Thread {
            reply = run(files, entry: entry, modules: ["\(name)/reader.js": reader, "\(name)/acorn.js": acorn])
            done.signal()
        }
        thread.stackSize = RunnerLimits.readStackBytes + 1024 * 1024
        thread.start()
        done.wait()
        return reply
    }

    private static func run(_ files: [String: String], entry: String, modules: [String: String]) -> RunnerReply {
        guard let runtime = PartRuntime(id: name, entry: "\(name)/reader.js", files: modules, memory: RunnerLimits.readMemoryBytes),
              let arguments = try? JSONEncoder().encode([ReadArgument.files(files), .entry(entry)]) else {
            return RunnerReply(.memory, error: "the engine could not start")
        }
        do {
            var reply = RunnerReply(.ok)
            reply.read = try runtime.runOwn("read", arguments: String(decoding: arguments, as: UTF8.self), budgetMs: RunnerLimits.readBudgetMs,
                                            stack: RunnerLimits.readStackBytes, limit: RunnerLimits.readBytes)
            return reply
        } catch {
            return RunnerReply(error.status, error: error.message)
        }
    }

    private enum ReadArgument: Encodable {
        case files([String: String]), entry(String)

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .files(let files): try c.encode(files)
            case .entry(let entry): try c.encode(entry)
            }
        }
    }

    private static func source(_ resource: String) -> String? {
        Bundle.main.url(forResource: resource, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}
