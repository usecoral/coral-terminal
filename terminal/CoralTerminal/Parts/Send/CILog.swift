import Foundation

/// Coral's excerpt of a failed CI job's log (I3; the research note's "log-trim rule"), from what the mod's `$job` entry
/// fetched, never from text the mod wrote: gh's job and step columns and timestamps go, colours too (escape bytes and
/// their `^[[…m` spelling); the step that failed is named from the last `##[group]Run ` before the first `##[error]`;
/// what is kept is every line that says what failed with five around it, and the last 40, at most 150 lines, repeats
/// dropped. Coral then keeps its last 8 KB and masks secrets (`ModSends`).
enum CILog {
    static let maxLines = 150
    static let around = 5
    static let tail = 40
    nonisolated(unsafe) static let failure = /FAIL|●|✕|Error|error:|error\[E|panicked|Traceback|AssertionError|expected|##\[error\]/

    static func excerpt(_ raw: String) -> (log: String, step: String?) {
        guard !raw.isEmpty else { return ("", nil) }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let columns = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            var body = columns.count == 3 ? String(columns[2]) : String(line)
            if let stamp = body.prefixMatch(of: /\d{4}-\d\d-\d\dT[\d:.]+Z ?/) { body.removeSubrange(stamp.range) }
            body = body.replacing(/\x{1B}\[[0-9;]*m/, with: "").replacing(/\^\[\[[0-9;]*m/, with: "")
            return body
        }
        let firstError = lines.firstIndex { $0.contains("##[error]") } ?? lines.count
        var step: String?
        for line in lines[..<firstError].reversed() where line.hasPrefix("##[group]Run ") {
            let name = line.dropFirst("##[group]Run ".count).trimmingCharacters(in: .whitespaces)
            step = name.isEmpty ? nil : String(name.prefix(80))
            break
        }
        var keep = Set<Int>()
        for (index, line) in lines.enumerated() where line.contains(failure) {
            for near in max(0, index - around)...min(lines.count - 1, index + around) { keep.insert(near) }
        }
        for index in max(0, lines.count - tail)..<lines.count { keep.insert(index) }
        var kept: [String] = []
        var last = ""
        for index in keep.sorted() {
            let line = lines[index]
            guard line != last, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            last = line
            kept.append(line)
        }
        return (kept.suffix(maxLines).joined(separator: "\n"), step)
    }
}
