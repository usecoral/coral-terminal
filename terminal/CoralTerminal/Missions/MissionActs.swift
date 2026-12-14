#if MISSIONS
import Foundation

// Coral's acts on a mission, as the journal keeps them (missions-plan.md MS1.3). Each act is one `agent_event` with the
// mission's id. Its detail is built only from ids, Coral's own words (the enums below), counts and times, so no task,
// plan, brief, message, review note or answer can reach the journal: the types have nowhere to put one.

enum MissionAct: Equatable, Sendable {
    /// Coral split an ask (or took a plan) into steps.
    case split(steps: Int, agents: Int, shape: MissionShape)
    /// A step's agent started in its tab and worktree.
    case stepStart(step: String, agent: String, model: String?, tab: String?)
    /// A review of a step: started, or its outcome.
    case review(step: String, reviewer: String, round: Int, outcome: ReviewOutcome)
    /// An ask for the person (MS1.1 `mission_decision`): opened, or answered with how many options were picked.
    case decision(id: String, kind: DecisionKind, event: DecisionEvent, options: Int, picked: Int, by: Answerer?)
    /// The landing lock on a target, in a repo.
    case lock(target: String, event: LockEvent, repo: String? = nil)
    /// The person's check command on a rebased tip.
    case check(step: String, passed: Bool, seconds: Double)
    /// A landing's outcome for one step.
    case land(step: String, outcome: LandOutcome, commit: String?)
    /// The mission paused, and why.
    case pause(reason: PauseReason, percent: Int?)
    /// Coral found the mission's work cut off at launch (MS1.4): from which state, how many steps went back to wait.
    case interrupt(from: MissionState, stepsRequeued: Int)
    /// The person pressed Resume on an Interrupted mission.
    case resume(to: MissionState)
    /// The person pressed Stop (⌘.): from which state, how many steps at work went back to wait.
    case stop(from: MissionState, stepsRequeued: Int)
    /// The person edited the running plan (MS3.3): its new version, and how many steps changed, came, went and restarted.
    case edit(version: Int, changed: Int, added: Int, removed: Int, restarted: Int)

    enum ReviewOutcome: String, Codable, Sendable { case started, approved, changesAsked, gaveUp }
    enum DecisionKind: String, Codable, Sendable { case question, land, budget, crossVendor, destructive }
    enum DecisionEvent: String, Codable, Sendable { case asked, answered, withdrawn, expired }
    enum Answerer: String, Codable, Sendable { case person, phone, suggested }
    enum LockEvent: String, Codable, Sendable { case taken, released, recovered }
    enum LandOutcome: String, Codable, Sendable { case landed, conflict, checkFailed, targetMoved, sentBack }
    enum PauseReason: String, Codable, Sendable { case budget, person }

    var kind: AgentEventKind {
        switch self {
        case .split: .missionSplit
        case .stepStart: .missionStepStart
        case .review: .missionReview
        case .decision: .missionDecision
        case .lock: .missionLock
        case .check: .missionCheck
        case .land: .missionLand
        case .pause: .missionPause
        case .interrupt: .missionInterrupt
        case .resume: .missionResume
        case .stop: .missionStop
        case .edit: .missionEdit
        }
    }

    /// The event's detail: JSON with sorted keys, from the fields above only.
    var detail: String {
        var d: [String: Detail] = [:]
        switch self {
        case let .split(steps, agents, shape):
            d = ["steps": .int(steps), "agents": .int(agents), "shape": .word(shape.rawValue)]
        case let .stepStart(step, agent, model, tab):
            d = ["step": .id(step), "agent": .word(agent)]
            if let model { d["model"] = .word(model) }
            if let tab { d["tab"] = .id(tab) }
        case let .review(step, reviewer, round, outcome):
            d = ["step": .id(step), "reviewer": .word(reviewer), "round": .int(round), "outcome": .word(outcome.rawValue)]
        case let .decision(id, kind, event, options, picked, by):
            d = ["decision": .id(id), "kind": .word(kind.rawValue), "event": .word(event.rawValue),
                 "options": .int(options), "picked": .int(picked)]
            if let by { d["by"] = .word(by.rawValue) }
        case let .lock(target, event, repo):
            d = ["target": .id(target), "event": .word(event.rawValue)]
            if let repo { d["repo"] = .id(repo) }
        case let .check(step, passed, seconds):
            d = ["step": .id(step), "passed": .bool(passed), "seconds": .number((seconds * 10).rounded() / 10)]
        case let .land(step, outcome, commit):
            d = ["step": .id(step), "outcome": .word(outcome.rawValue)]
            if let commit { d["commit"] = .id(commit) }
        case let .pause(reason, percent):
            d = ["reason": .word(reason.rawValue)]
            if let percent { d["percent"] = .int(percent) }
        case let .interrupt(from, stepsRequeued):
            d = ["from": .word(from.rawValue), "stepsRequeued": .int(stepsRequeued)]
        case let .resume(to):
            d = ["to": .word(to.rawValue)]
        case let .stop(from, stepsRequeued):
            d = ["from": .word(from.rawValue), "stepsRequeued": .int(stepsRequeued)]
        case let .edit(version, changed, added, removed, restarted):
            d = ["version": .int(version), "changed": .int(changed), "added": .int(added), "removed": .int(removed),
                 "restarted": .int(restarted)]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(d), as: UTF8.self)) ?? "{}"
    }

    /// A detail value. Ids and words are cut to what an id, a ref or an agent's model name needs and to the
    /// characters those use, so even a caller passing text by mistake can't write a sentence into the journal.
    private enum Detail: Encodable {
        case id(String), word(String), int(Int), number(Double), bool(Bool)

        static func token(_ raw: String) -> String {
            String(raw.unicodeScalars.filter {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-/:#@".unicodeScalars.contains($0))
            }.prefix(80).map(Character.init))
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .id(let s), .word(let s): try c.encode(Self.token(s))
            case .int(let i): try c.encode(i)
            // A duration that came out infinite or NaN is written as unknown, so the rest of the event survives.
            case .number(let n): if n.isFinite { try c.encode(n) } else { try c.encodeNil() }
            case .bool(let b): try c.encode(b)
            }
        }
    }
}

/// One line of a mission's activity log.
struct MissionActivity: Equatable, Sendable {
    var seq: Int64
    var time: Date
    var kind: AgentEventKind
    var detail: String
}
#endif
