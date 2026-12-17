#if MISSIONS
import Foundation
import TerminalKit

// Undo split (missions-plan.md MS3.8, Figma M1.6; the person's decisions of 2026-12-17): a running split becomes one
// agent. Coral stops the other steps and makes no git change of its own: the first step's agent restarts in its own tab
// and worktree with the whole plan, and its brief names the other steps' branches and worktrees so it gathers their
// work (split folders never overlap, so their merges are clean). It goes through Edit's Apply as a one-step version, so
// the card keeps the version before and Undo changes brings the split back. Pure: what to do; AgentActs.undoSplit acts.

enum MissionUndoSplit {
    /// Whether the card offers Undo split: a split that runs (or may run) and isn't waiting for the person's Start.
    static func can(_ mission: Mission, steps all: [MissionStep]) -> Bool {
        guard MissionEdit.editable.contains(mission.state), mission.record.shapeReason == nil, !mission.waitsForStart else {
            return false
        }
        return all.filter { $0.record.missionID == mission.id }.count > 1
    }

    /// The step that takes the whole plan: the first that has an agent, else the first.
    static func keeper(_ mission: Mission, steps all: [MissionStep]) -> MissionStep? {
        let steps = all.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        return steps.first { $0.record.tabID != nil } ?? steps.first
    }

    enum Refusal: Error, Equatable {
        case notASplit
        /// The steps' folders together are more than one step may hold.
        case tooManyFolders(Int)

        var words: String {
            switch self {
            case .notASplit: "This mission isn't a split"
            case .tooManyFolders(let n): "The steps hold \(n) folders; one step can hold \(FaceMission.maxScope). Use Edit."
            }
        }
    }

    /// The one-step version: the keeper with the mission's title and every step's folders, waiting for nothing.
    static func draft(_ mission: Mission, steps all: [MissionStep]) -> Result<MissionEdit.Draft, Refusal> {
        guard can(mission, steps: all), let keeper = keeper(mission, steps: all) else { return .failure(.notASplit) }
        var draft = MissionEdit.draft(mission: mission, steps: all)
        let folders = MissionTaste.folders(all.filter { $0.record.missionID == mission.id }.map(\.record.scope))
        guard folders.count <= FaceMission.maxScope else { return .failure(.tooManyFolders(folders.count)) }
        guard var step = draft.steps.first(where: { $0.id == keeper.id }) else { return .failure(.notASplit) }
        step.title = mission.record.title
        step.folders = folders.map { $0 == "." ? "." : $0 + "/" }.joined(separator: ", ")
        step.waitsFor = nil
        draft.steps = [step]
        return .success(draft)
    }

    /// The taste note this undo keeps: the split's folders in its project.
    static func note(_ mission: Mission, steps all: [MissionStep]) -> MissionTaste.Note {
        MissionTaste.Note(kind: .undoSplit, project: mission.record.projectID,
                          folders: MissionTaste.folders(all.filter { $0.record.missionID == mission.id }.map(\.record.scope)))
    }

    // MARK: Words

    /// Where the keeper's own words end and Coral's part about the others begins: Undo changes cuts here.
    static let othersMarker = "\n\n---\nAfter the person's Undo split, the other steps are yours too:\n"

    /// The keeper's brief words after the undo: its own, then each other step (title, folders, branch, worktree, the
    /// lead's words for it) and how to gather its work. Kept in its brief so a restart or compaction keeps it.
    static func briefWords(own: String?, others: [(step: MissionStep, words: String?)]) -> String {
        var lines: [String] = []
        for (step, words) in others {
            var where_ = [String]()
            if let branch = step.record.branch { where_.append("branch \(branch)") }
            if let worktree = step.record.worktree { where_.append("worktree \(worktree)") }
            lines.append("- \(step.record.title) (\(step.record.scope.joined(separator: ", ")))"
                         + (where_.isEmpty ? ": not started, nothing to gather" : ": " + where_.joined(separator: ", ")))
            if let words = words?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
                lines.append(words.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n"))
            }
        }
        lines += [
            "",
            "Gather their work into this worktree first: merge each branch above (git merge <branch>), and copy over any "
                + "files they changed and didn't commit (git -C <worktree> status shows them). Their folders don't overlap "
                + "yours, so the merges should be clean. Merging these branches here is the one merge you may do.",
            "Then do what is left of the whole plan.",
        ]
        return (own?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") + othersMarker + lines.joined(separator: "\n")
    }

    /// The keeper's own words back, after Undo changes brings the split back.
    static func ownWords(_ words: String) -> String? {
        guard let range = words.range(of: othersMarker) else { return words }
        let own = String(words[..<range.lowerBound])
        return own.isEmpty ? nil : own
    }

    /// What the keeper hears before its brief, in the same tab.
    static func restartNote(others: Int) -> String {
        [
            "The person pressed Undo split in Coral: this mission now runs as one agent, you.",
            "Your turn was stopped for the change. Your work so far is still in this worktree.",
            "The other \(others == 1 ? "step was" : "\(others) steps were") stopped; their work is on their branches. "
                + "Your brief below says where, and how to bring it in.",
        ].joined(separator: "\n")
    }

    /// What the lead hears.
    static func leadNote(keeper key: String, started: Bool) -> String {
        "The person pressed Undo split in Coral: the mission is one step now, \(key), with the whole plan and every folder. "
            + "Coral stopped the other steps; their branches stay, and \(key) gathers their work. "
            + (started ? "Coral restarted \(key)'s agent; don't start it again or message the stopped steps. "
                       : "Start \(key) when it may start; don't start the stopped steps. ")
            + "Read mission_status for the plan as it is now."
    }

    /// The card's line under "One agent now" (M1.6).
    static func cardLine(keeper: String, others: [String]) -> String {
        "\(keeper) took the whole plan and gathers the work of \(MissionLiveContent.list(others))"
    }

    /// How many may work at once after Undo changes brings the split back: the steps nothing waits for, at most the
    /// person's limit.
    static func atOnce(_ steps: [MissionShaper.Step], maxAgents: Int) -> Int {
        let waitedOn = Set(steps.compactMap(\.waitsFor))
        return max(1, min(steps.filter { !waitedOn.contains($0.key) }.count, maxAgents))
    }
}
#endif

#if MISSIONS
import GRDB

extension MissionUndoSplit {
    /// The shaper's line kept on a mission after Undo split: it runs as one agent because the person said so.
    static let reason = "You undid the split: one agent"
}

extension TerminalDatabase {
    /// A mission's shape after Undo split (one agent, why) or after Undo changes brings the split back (nil, `atOnce`).
    func reshape(_ mission: String, reason: String?, atOnce: Int, at time: Date) throws {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: mission) else { throw MissionError.notFound(mission) }
            record.shapeReason = reason
            record.atOnce = atOnce
            record.updated = time
            try record.update(db)
        }
    }
}
#endif
