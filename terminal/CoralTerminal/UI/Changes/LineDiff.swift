import Foundation

/// A line diff of two texts as the changes view reads it: hunks with `context` unchanged lines around each change,
/// the unchanged lines between two hunks as a folded gap, real old and new line numbers, a "Line 42 · function
/// search()" header, and the changed characters of a line that was edited in place. Pure.
enum LineDiff {
    /// Unchanged lines kept around a change.
    static let context = 3
    /// Past this many lines on either side the diff isn't worked out: callers show what the agent sent instead.
    static let maxLines = 20_000
    /// The most lines on either side of the changed middle (shared first and last lines left out) the diff takes
    /// on: its cost grows with the middle times the changes, and a whole file rewritten would hold up the card.
    static let maxMiddle = 3_000

    /// The segments that turn `old` into `new`; empty when they are the same. Nil past `maxLines` or `maxMiddle`.
    static func segments(old: [String], new: [String]) -> [FileSegment]? {
        guard old.count <= maxLines, new.count <= maxLines else { return nil }
        guard let ops = script(old: old, new: new) else { return nil }
        return segments(ops: ops, old: old)
    }

    /// The segments of a whole file already walked line by line (`ops`: every line, as git's diff with all of the
    /// file as context gives it), `old` its old lines for the headers.
    static func segments(ops: [DiffLine], old: [String]) -> [FileSegment] {
        let changed = ops.indices.filter { ops[$0].kind != .context }
        guard let first = changed.first else { return [] }
        // Each hunk's op range: changes closer than two contexts apart join.
        var ranges: [ClosedRange<Int>] = []
        var start = max(0, first - context)
        var end = min(ops.count - 1, first + context)
        for i in changed.dropFirst() {
            if i - context <= end + 1 {
                end = min(ops.count - 1, i + context)
            } else {
                ranges.append(start...end)
                start = i - context
                end = min(ops.count - 1, i + context)
            }
        }
        ranges.append(start...end)
        var segments: [FileSegment] = []
        for (n, range) in ranges.enumerated() {
            if n > 0 {
                let gap = Array(ops[(ranges[n - 1].upperBound + 1)..<range.lowerBound])
                if !gap.isEmpty { segments.append(.gap(gap)) }
            }
            let lines = highlighted(Array(ops[range]))
            segments.append(.hunk(Hunk(header: header(lines, old: old), lines: lines)))
        }
        return segments
    }

    /// Every line of `text` as added (a new file), numbered from 1.
    static func added(_ lines: [String]) -> [FileSegment] {
        guard !lines.isEmpty else { return [] }
        let rows = lines.enumerated().map { DiffLine(kind: .added, old: nil, new: $0 + 1, text: $1) }
        return [.hunk(Hunk(header: "Line 1", lines: rows))]
    }

    /// Every line of `text` as removed (a deleted file), numbered from 1.
    static func removed(_ lines: [String]) -> [FileSegment] {
        guard !lines.isEmpty else { return [] }
        let rows = lines.enumerated().map { DiffLine(kind: .removed, old: $0 + 1, new: nil, text: $1) }
        return [.hunk(Hunk(header: "Line 1", lines: rows))]
    }

    /// `text` split into lines, without the empty one after a final newline; "\r\n" counts as one break.
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        // "\r\n" is one Character in Swift, so it is a break of its own here.
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    // MARK: The edit script

    /// Old and new walked together: removals before additions at the same place, numbers counted as they go. The
    /// shared first and last lines are set aside before the diff runs; nil when the middle left is past `maxMiddle`.
    static func script(old: [String], new: [String]) -> [DiffLine]? {
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            tail += 1
        }
        let oldMiddle = old[head..<(old.count - tail)], newMiddle = new[head..<(new.count - tail)]
        guard oldMiddle.count <= maxMiddle, newMiddle.count <= maxMiddle else { return nil }
        var removedAt = Set<Int>()
        var insertedAt = Set<Int>()
        for change in Array(newMiddle).difference(from: Array(oldMiddle)) {
            switch change {
            case .remove(let offset, _, _): removedAt.insert(head + offset)
            case .insert(let offset, _, _): insertedAt.insert(head + offset)
            }
        }
        var out: [DiffLine] = []
        out.reserveCapacity(max(old.count, new.count) + removedAt.count)
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if i < old.count, removedAt.contains(i) {
                out.append(DiffLine(kind: .removed, old: i + 1, new: nil, text: old[i]))
                i += 1
            } else if j < new.count, insertedAt.contains(j) {
                out.append(DiffLine(kind: .added, old: nil, new: j + 1, text: new[j]))
                j += 1
            } else if i < old.count, j < new.count {
                out.append(DiffLine(kind: .context, old: i + 1, new: j + 1, text: old[i]))
                i += 1
                j += 1
            } else {
                // Unreachable for a consistent difference; never loop forever on one that isn't.
                break
            }
        }
        return out
    }

    // MARK: Headers

    /// "Line 42 · function search()": where the hunk's first change lands in the new file (the old file's place
    /// for a hunk that only removes), and the nearest line above it that starts a declaration, as git finds one.
    static func header(_ lines: [DiffLine], old: [String]) -> String {
        let firstChange = lines.first { $0.kind != .context }
        let number = lines.first?.new ?? firstChange?.old ?? lines.first?.old ?? 1
        var place = "Line \(number)"
        if let top = lines.first?.old ?? firstChange?.old, let name = enclosing(before: top, in: old) {
            place += " \u{00B7} " + name
        }
        return place
    }

    /// Words a declaration line may start with that say nothing about what it is.
    private static let modifiers: Set<String> = [
        "export", "default", "async", "public", "private", "protected", "internal", "fileprivate", "open", "static",
        "final", "override", "pub", "abstract", "mutating", "nonisolated", "@MainActor",
    ]

    /// The declaration above old line `line` (1-based, not included): the nearest line starting with a letter, "_"
    /// or "$" (git's default rule), its modifiers dropped and cut after its parameter list, at most 60 characters.
    static func enclosing(before line: Int, in old: [String]) -> String? {
        var i = min(line - 1, old.count) - 1
        while i >= 0 {
            let text = old[i]
            if let c = text.first, c.isLetter || c == "_" || c == "$" {
                var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                while let w = words.first, modifiers.contains(w), words.count > 1 { words.removeFirst() }
                var name = words.joined(separator: " ")
                if let open = name.firstIndex(of: "(") {
                    name = String(name[..<open]) + "()"
                } else {
                    name = name.trimmingCharacters(in: CharacterSet(charactersIn: " {:"))
                }
                guard !name.isEmpty else { return nil }
                return name.count > 60 ? String(name.prefix(60)) + "\u{2026}" : name
            }
            i -= 1
        }
        return nil
    }

    // MARK: Changed characters

    /// Within each run of removed lines followed by as many added ones, the characters that differ between each
    /// pair (shared start and end left plain). A line rewritten whole gets no highlight: the tint says enough.
    static func highlighted(_ lines: [DiffLine]) -> [DiffLine] {
        var out = lines
        var i = 0
        while i < out.count {
            guard out[i].kind == .removed else {
                i += 1
                continue
            }
            var r = i
            while r < out.count, out[r].kind == .removed { r += 1 }
            var a = r
            while a < out.count, out[a].kind == .added { a += 1 }
            if r - i == a - r {
                for k in 0..<(r - i) {
                    let (old, new) = changedRanges(out[i + k].text, out[r + k].text)
                    out[i + k].changed = old
                    out[r + k].changed = new
                }
            }
            i = max(a, i + 1)
        }
        return out
    }

    /// The differing middle of two lines, as character ranges in each; empty when one line is all of it.
    static func changedRanges(_ a: String, _ b: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        let x = Array(a), y = Array(b)
        var head = 0
        while head < x.count, head < y.count, x[head] == y[head] { head += 1 }
        var tail = 0
        while tail < x.count - head, tail < y.count - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
        guard head + tail > 0 else { return ([], []) }
        let old = head < x.count - tail ? [head..<(x.count - tail)] : []
        let new = head < y.count - tail ? [head..<(y.count - tail)] : []
        return (old, new)
    }
}
