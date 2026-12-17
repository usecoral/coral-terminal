#if CORAL_MEMORY && MISSIONS
import CoralKit
import Darwin
import Foundation
import GRDB

/// Records deterministic, secret-redacted workstream summaries to `projects/<slug>/missions/<id>.md`
/// via `coral-memory ctl edit` when a Mission lands, stops with work/decisions, or closes (`MEM5.1`).
/// Powers lead recall ("You forgot this") through `coral-memory mcp` (`memory_search` and `memory_read`).
enum MissionMemoryRecorder {
    enum Outcome: String, Equatable, Sendable {
        case landed
        case closed
        case stopped
    }

    struct DecisionSummary: Equatable, Sendable {
        var id: String
        var kind: String
        var title: String
        var options: [String]
        var picked: [String]
        var state: String
        var answeredBy: String?
    }

    struct Snapshot: Equatable, Sendable {
        var mission: Mission
        var projectFolder: String
        var planMarkdown: String
        var steps: [MissionStep]
        var decisions: [DecisionSummary]
        var outcome: Outcome
        var recordedAt: Date
    }

    /// Captures everything needed to write `projects/<slug>/missions/<id>.md` synchronously from `database` and `files`,
    /// so closing a mission can remove `missions/<id>/plan.md` immediately afterwards without losing the summary.
    static func snapshot(
        missionID: String,
        outcome: Outcome,
        database: TerminalDatabase,
        files: MissionFiles,
        at time: Date = Date()
    ) -> Snapshot? {
        guard MissionFiles.isValidID(missionID) else { return nil }
        guard let fetched = try? database.writer.read({ db -> (Mission, String, [MissionStep], [DecisionSummary], String?)? in
            guard let missionRec = try MissionRecord.fetchOne(db, key: missionID) else { return nil }
            let mission = try Mission(missionRec)
            guard let projectFolder = try String.fetchOne(
                db,
                sql: "SELECT folder FROM project WHERE id = ?",
                arguments: [missionRec.projectID]
            ), !projectFolder.isEmpty else {
                return nil
            }
            let stepRecords = try MissionStepRecord
                .filter(Column("mission_id") == missionID)
                .order(Column("position").asc)
                .fetchAll(db)
            let steps = try stepRecords.map { try MissionStep($0) }

            let decisionRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, kind, title, options, picked, state, answered_by
                    FROM mission_decision
                    WHERE mission_id = ?
                    ORDER BY created ASC
                    """,
                arguments: [missionID]
            )
            let decisions = decisionRows.map { row -> DecisionSummary in
                let rawOptions: String = row["options"] ?? "[]"
                let rawPicked: String? = row["picked"]
                return DecisionSummary(
                    id: row["id"] ?? "",
                    kind: row["kind"] ?? "question",
                    title: row["title"] ?? "",
                    options: decodeStringList(rawOptions),
                    picked: rawPicked.map(decodeStringList) ?? [],
                    state: row["state"] ?? "open",
                    answeredBy: row["answered_by"]
                )
            }

            let sourcePlanPath = try String.fetchOne(
                db,
                sql: """
                    SELECT path FROM mission_source
                    WHERE mission_id = ? AND kind = 'planFile'
                    ORDER BY updated DESC LIMIT 1
                    """,
                arguments: [missionID]
            )
            return (mission, projectFolder, steps, decisions, sourcePlanPath)
        }) else {
            return nil
        }

        let (mission, projectFolder, steps, decisions, sourcePlanPath) = fetched
        var planText = ((try? files.readPlan(missionID)) ?? nil) ?? ""
        if planText.isEmpty, let sourcePlanPath, !sourcePlanPath.isEmpty {
            planText = readSafeRepoPlanFile(sourcePlanPath, insideProjectFolder: projectFolder) ?? ""
        }

        return Snapshot(
            mission: mission,
            projectFolder: projectFolder,
            planMarkdown: planText,
            steps: steps,
            decisions: decisions,
            outcome: outcome,
            recordedAt: time
        )
    }

    /// True if `projectPath` (canonicalized) is opted out in `excludedRoots`.
    static func isProjectExcluded(_ projectPath: String, excludedRoots: Set<String>) -> Bool {
        let canon = MemoryExtension.canonicalProjectPath(projectPath)
        guard !canon.isEmpty else { return true }
        for raw in excludedRoots {
            let ex = MemoryExtension.canonicalProjectPath(raw)
            guard !ex.isEmpty else { continue }
            if canon == ex || canon.hasPrefix(ex + "/") {
                return true
            }
        }
        return false
    }

    /// Writes `projects/<slug>/missions/<id>.md` via `coral-memory ctl edit` when Memory learning is enabled
    /// and the project is not opted out. Returns `true` when written.
    @discardableResult
    static func record(
        _ snapshot: Snapshot,
        root: URL = MemoryExtension.defaultRootURL(),
        binary: URL? = nil,
        state: MemoryExtension.State? = nil
    ) async -> Bool {
        guard MissionFiles.isValidID(snapshot.mission.id) else { return false }
        let activeState = state ?? MemoryExtension.readState(at: root)
        guard activeState.learns else { return false }
        let canonProject = MemoryExtension.canonicalProjectPath(snapshot.projectFolder)
        guard !canonProject.isEmpty,
              !isProjectExcluded(canonProject, excludedRoots: activeState.excludedProjects) else {
            return false
        }
        // Skip empty stopped missions where nothing ran, no plan was written, and no decision was asked.
        if snapshot.outcome == .stopped,
           snapshot.steps.isEmpty,
           snapshot.decisions.isEmpty,
           snapshot.planMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        let markdown = renderSummary(snapshot)
        let result = await MemoryExtension.runControl(
            [
                "edit",
                "--project-root", canonProject,
                "--file", "missions/\(snapshot.mission.id).md",
                "--redact",
                "--automated",
                "--message", "Record mission \(snapshot.mission.id) (\(snapshot.outcome.rawValue))",
                "--stdin",
            ],
            stdin: Data(markdown.utf8),
            root: root,
            binary: binary
        )
        if case .success(let data) = result {
            if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               (obj["skipped"] as? Bool) == true {
                return false
            }
            return true
        }
        return false
    }

    // MARK: - Pure Summary Formatter

    static func renderSummary(_ snapshot: Snapshot) -> String {
        let mission = snapshot.mission
        let title = cleanInline(mission.record.title, maxChars: 200)
        let day = isoDay(snapshot.recordedAt)
        let landedCommit = mission.record.landedCommit.map { cleanInline($0, maxChars: 64) } ?? ""
        let commitWord = landedCommit.isEmpty ? "none" : landedCommit

        var lines: [String] = []
        lines.append("# Mission \(mission.id) (\(day))")
        lines.append("")
        lines.append(
            "- Mission \(mission.id) (\(snapshot.outcome.rawValue) \(day), state: \(mission.state.rawValue), "
            + "shape: \(mission.record.shape), landed commit: \(commitWord)): \(title.isEmpty ? mission.id : title)"
        )

        let extracted = extractPlanHighlightsAndFollowUps(from: snapshot.planMarkdown)
        if !extracted.highlights.isEmpty {
            lines.append("")
            lines.append("## Objective")
            for item in extracted.highlights {
                lines.append("- Objective: \(item)")
            }
        }

        let meaningfulDecisions = snapshot.decisions.filter { $0.kind != "land" }
        if !meaningfulDecisions.isEmpty {
            lines.append("")
            lines.append("## Decisions")
            for d in meaningfulDecisions {
                let q = cleanInline(d.title, maxChars: 220)
                guard !q.isEmpty else { continue }
                let options = d.options.map { cleanInline($0, maxChars: 100) }.filter { !$0.isEmpty }
                let picked = d.picked.map { cleanInline($0, maxChars: 100) }.filter { !$0.isEmpty }
                if d.state == "answered", !picked.isEmpty {
                    let pickedSet = Set(picked.map { $0.lowercased() })
                    let rejected = options.filter { !pickedSet.contains($0.lowercased()) }
                    if rejected.isEmpty {
                        lines.append("- Decision on \"\(q)\": chose \(picked.joined(separator: ", ")).")
                    } else {
                        lines.append(
                            "- Decision on \"\(q)\": chose \(picked.joined(separator: ", ")); "
                            + "rejected \(rejected.joined(separator: ", "))."
                        )
                    }
                } else {
                    let optSummary = options.isEmpty ? "" : " (options: \(options.joined(separator: ", ")))"
                    lines.append("- Unanswered decision (\(cleanInline(d.state, maxChars: 24))): \"\(q)\"\(optSummary).")
                }
            }
        }

        var openFollowUps: [String] = []
        if !snapshot.steps.isEmpty {
            lines.append("")
            lines.append("## Steps")
            for step in snapshot.steps {
                let key = cleanInline(MissionTools.key(of: step, mission: mission.id), maxChars: 32)
                let stepTitle = cleanInline(step.record.title, maxChars: 180)
                let scope = step.record.scope
                    .map { cleanInline($0, maxChars: 80) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                let scopePart = scope.isEmpty ? "" : ", scope: \(scope)"
                let branchPart = step.record.branch.map { ", branch: \(cleanInline($0, maxChars: 80))" } ?? ""
                let commit = step.record.headCommit.map { cleanInline($0, maxChars: 64) } ?? landedCommit
                let commitPart = commit.isEmpty ? "" : ", commit: \(commit)"

                if step.state == .done {
                    lines.append("- Completed step [\(key)] \(stepTitle) (done\(scopePart)\(branchPart)\(commitPart)).")
                } else {
                    lines.append("- Unfinished step [\(key)] \(stepTitle) (\(step.state.rawValue)\(scopePart)\(branchPart)).")
                    openFollowUps.append("Unfinished step [\(key)] (\(step.state.rawValue)): \(stepTitle)\(scopePart)")
                }
            }
        }

        for d in meaningfulDecisions where d.state != "answered" {
            let q = cleanInline(d.title, maxChars: 200)
            if !q.isEmpty {
                openFollowUps.append("Unanswered question (\(cleanInline(d.state, maxChars: 24))): \(q)")
            }
        }
        for item in extracted.followUps {
            if !openFollowUps.contains(item) {
                openFollowUps.append(item)
            }
        }

        if !openFollowUps.isEmpty {
            lines.append("")
            lines.append("## Open follow-ups")
            for item in openFollowUps.prefix(16) {
                lines.append("- Open follow-up: \(item)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Helpers

    private static func extractPlanHighlightsAndFollowUps(from rawPlan: String) -> (highlights: [String], followUps: [String]) {
        guard !rawPlan.isEmpty else { return ([], []) }
        var highlights: [String] = []
        var followUps: [String] = []
        var inFollowUpSection = false
        var inCodeFence = false

        for rawLine in rawPlan.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence || trimmed.isEmpty { continue }

            if trimmed.hasPrefix("#") {
                let heading = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased()
                inFollowUpSection = heading == "open"
                    || heading == "left"
                    || heading.hasPrefix("open ")
                    || heading.contains("follow-up")
                    || heading.contains("follow up")
                    || heading.contains("later")
                    || heading.contains("deferred")
                    || heading.contains("todo")
                    || heading.contains("to do")
                    || heading.contains("remaining")
                    || heading.contains("what's left")
                continue
            }

            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                let item = cleanInline(String(trimmed.dropFirst(6)), maxChars: 220)
                if !item.isEmpty {
                    followUps.append(item)
                }
                continue
            }
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                continue
            }

            var body = trimmed
            if body.hasPrefix("- ") || body.hasPrefix("* ") {
                body = String(body.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            let lower = body.lowercased()
            if lower.hasPrefix("follow-up:") || lower.hasPrefix("follow up:") || lower.hasPrefix("todo:") || lower.hasPrefix("deferred:") {
                let afterColon = body.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? body
                let clean = cleanInline(afterColon, maxChars: 220)
                if !clean.isEmpty {
                    followUps.append(clean)
                }
                continue
            }

            let clean = cleanInline(body, maxChars: 220)
            guard !clean.isEmpty else { continue }
            if inFollowUpSection {
                if followUps.count < 12 {
                    followUps.append(clean)
                }
            } else if highlights.count < 5 {
                highlights.append(clean)
            }
        }
        return (highlights, followUps)
    }

    private static func cleanInline(_ raw: String, maxChars: Int) -> String {
        let preRedacted = SecretRedact.redact(raw)
        let scrubbed = MissionTools.withoutSecrets(preRedacted)
            .replacingOccurrences(of: "<!--", with: "")
            .replacingOccurrences(of: "-->", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard scrubbed.count > maxChars else { return scrubbed }
        return String(scrubbed.prefix(maxChars)).trimmingCharacters(in: .whitespaces) + "..."
    }

    private static func decodeStringList(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8) else { return [] }
        if let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] {
            return arr
        }
        if let single = (try? JSONSerialization.jsonObject(with: data)) as? String {
            return [single]
        }
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "[]" ? [] : [trimmed]
    }

    private static func isoDay(_ date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(secondsFromGMT: 0) ?? .gmt, from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    /// Reads a plan-run mission's markdown file only if it resolves strictly inside `projectFolder` itself
    /// (traversing intermediate directories via `openat(..., O_NOFOLLOW)`), is a single-linked regular file
    /// owned by the current user, and is at most `128 KB`.
    private static func readSafeRepoPlanFile(_ rawPath: String, insideProjectFolder projectFolder: String) -> String? {
        let trimmedRawPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFolder = projectFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRawPath.isEmpty,
              !trimmedFolder.isEmpty,
              !trimmedRawPath.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }),
              !trimmedFolder.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            return nil
        }

        let expandedFolder = (trimmedFolder as NSString).expandingTildeInPath
        guard expandedFolder.hasPrefix("/") else { return nil }
        var rawFolderClean = expandedFolder
        while rawFolderClean.count > 1, rawFolderClean.hasSuffix("/") {
            rawFolderClean.removeLast()
        }
        var canonFolder = URL(fileURLWithPath: rawFolderClean).resolvingSymlinksInPath().standardizedFileURL.path
        while canonFolder.count > 1, canonFolder.hasSuffix("/") {
            canonFolder.removeLast()
        }
        guard canonFolder.hasPrefix("/") else { return nil }

        let relPath: String
        if trimmedRawPath.hasPrefix("/") || trimmedRawPath.hasPrefix("~") {
            let expandedPath = (trimmedRawPath as NSString).expandingTildeInPath
            if expandedPath.hasPrefix(canonFolder + "/") {
                relPath = String(expandedPath.dropFirst(canonFolder.count + 1))
            } else if expandedPath.hasPrefix(rawFolderClean + "/") {
                relPath = String(expandedPath.dropFirst(rawFolderClean.count + 1))
            } else {
                return nil
            }
        } else {
            relPath = trimmedRawPath
        }

        let parts = relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return nil }
        for comp in parts {
            if comp.isEmpty || comp == "." || comp == ".." || comp == ".git" {
                return nil
            }
        }

        let euid = geteuid()
        var curFD = Darwin.open(canonFolder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard curFD >= 0 else { return nil }
        var dirStat = stat()
        guard fstat(curFD, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == euid else {
            Darwin.close(curFD)
            return nil
        }

        for dirComp in parts.dropLast() {
            let nextFD = openat(curFD, dirComp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            Darwin.close(curFD)
            guard nextFD >= 0 else { return nil }
            var subStat = stat()
            guard fstat(nextFD, &subStat) == 0,
                  (subStat.st_mode & S_IFMT) == S_IFDIR,
                  subStat.st_uid == euid else {
                Darwin.close(nextFD)
                return nil
            }
            curFD = nextFD
        }

        let leaf = parts[parts.count - 1]
        let fd = openat(curFD, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        Darwin.close(curFD)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        let maxBytes = 128 * 1024
        var st = stat()
        guard fstat(fd, &st) == 0,
              st.st_uid == euid,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_nlink == 1,
              st.st_size >= 0,
              st.st_size <= maxBytes else {
            return nil
        }
        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                data.append(buf, count: n)
                if data.count > maxBytes {
                    return nil
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return String(data: data, encoding: .utf8)
    }
}
#endif
