#if MISSIONS
import Foundation

// Missions' model (missions-plan.md MS1.2): typed missions, steps and board cards over the MS1.1 records, and their
// state machines. Pure: every move is checked here, and the store (MissionStore.swift) refuses any move these refuse,
// in the same transaction that writes it.

/// Where a mission is.
enum MissionState: String, CaseIterable, Codable, Sendable {
    /// The lead is reading the ask and the code and proposing the plan.
    case shaping
    case running
    /// At the budget, or paused by the person: no new starts; turns under way may finish.
    case paused
    /// The steps' work is in; the other vendor is reviewing.
    case reviewing
    /// Reviewed and waiting for the person's Land.
    case ready
    /// Coral holds the landing lock and is landing.
    case landing
    /// On the target. The only final state; Close mission tidies up without changing it.
    case landed
    /// The person pressed Stop, or a landing stopped at its first failure (M4.2). Not final: a send-back runs it
    /// again, and a fixed branch is ready to land again.
    case stopped
    /// Coral quit or crashed with work in flight (MS1.4). Resume puts it back where it was, never into Landing or
    /// Landed: a cut-off landing resumes to Ready, and only the person's Land click starts one (MS5 confirms one that
    /// had already finished through its own ancestry check, from Ready).
    case interrupted

    /// Every move a mission may make, from each state. Anything else is refused.
    static let moves: [MissionState: Set<MissionState>] = [
        .shaping: [.running, .stopped, .interrupted],
        .running: [.paused, .reviewing, .ready, .stopped, .interrupted],
        .paused: [.running, .stopped, .interrupted],
        .reviewing: [.running, .paused, .ready, .stopped, .interrupted],
        .ready: [.landing, .running, .stopped],
        .landing: [.landed, .stopped, .interrupted],
        .landed: [],
        .stopped: [.running, .ready],
        .interrupted: [.shaping, .running, .paused, .reviewing, .ready, .stopped],
    ]

    func canMove(to next: MissionState) -> Bool { Self.moves[self]?.contains(next) ?? false }

    /// The next state, or `MissionError.illegalMove`.
    func moved(to next: MissionState) throws(MissionError) -> MissionState {
        guard canMove(to: next) else { throw .illegalMove(from: rawValue, to: next.rawValue) }
        return next
    }

    var isFinal: Bool { Self.moves[self]?.isEmpty ?? true }

    /// States in which the mission has a lead at work: its lead file holds the lead's edits, and its tab may not start
    /// another mission. Stopped or interrupted, the lead is free again until the person resumes it (the MS2 review).
    static let led: Set<MissionState> = [.shaping, .running, .paused, .reviewing, .ready, .landing]
}

/// Where a step is.
enum StepState: String, CaseIterable, Codable, Sendable {
    case queued
    case running
    /// Its agent asked the person something (a permission, a question).
    case needsYou
    /// Its turn is done and the other vendor is reviewing it.
    case review
    case done
    case failed

    /// Every move a step may make. `queued` again is a restart (an edit that touches it, or Resume after a crash);
    /// `running` again from `done` is a send-back.
    static let moves: [StepState: Set<StepState>] = [
        .queued: [.running, .failed],
        .running: [.needsYou, .review, .done, .failed, .queued],
        .needsYou: [.running, .failed, .queued],
        .review: [.running, .done, .needsYou, .failed, .queued],
        .done: [.running, .queued],
        .failed: [.queued, .running],
    ]

    func canMove(to next: StepState) -> Bool { Self.moves[self]?.contains(next) ?? false }

    func moved(to next: StepState) throws(MissionError) -> StepState {
        guard canMove(to: next) else { throw .illegalMove(from: rawValue, to: next.rawValue) }
        return next
    }
}

/// A card's lane on the project's board (M8). The lane is the control: To do is the person's yes.
enum CardLane: String, CaseIterable, Codable, Sendable {
    case backlog, todo, now, review, done

    enum Mover: String, Sendable { case person, coral }

    /// Who may move a card where. The person parks and says yes; Coral picks up, reviews, sends back and lands.
    /// Nobody but Coral's landing puts a card in Done, and Coral never takes a card out of Backlog on its own.
    static let moves: [Mover: [CardLane: Set<CardLane>]] = [
        .person: [
            .backlog: [.todo],
            .todo: [.backlog],
            .now: [.backlog],
            .review: [.backlog],
            .done: [],
        ],
        .coral: [
            .backlog: [],
            .todo: [.now],
            .now: [.review, .done, .todo],
            .review: [.now, .done],
            .done: [],
        ],
    ]

    func canMove(to next: CardLane, by mover: Mover) -> Bool { Self.moves[mover]?[self]?.contains(next) ?? false }

    func moved(to next: CardLane, by mover: Mover) throws(MissionError) -> CardLane {
        guard canMove(to: next, by: mover) else { throw .illegalMove(from: rawValue, to: next.rawValue) }
        return next
    }
}

/// How a mission came to be.
enum MissionShape: String, CaseIterable, Codable, Sendable {
    /// A one-line ask Coral split across agents.
    case split
    /// Run the plan: the person's own plan file, chunk by chunk.
    case plan
}

/// Where a card came from.
enum CardOrigin: String, CaseIterable, Codable, Sendable {
    case person, agent, github, linear, jira
}

enum MissionError: Error, Equatable {
    case illegalMove(from: String, to: String)
    /// A row holds a word this version doesn't know (written by a newer Coral, or edited by hand).
    case unknown(field: String, value: String)
    case notFound(String)
}

private func typed<T: RawRepresentable>(_ raw: String, _ field: String) throws(MissionError) -> T where T.RawValue == String {
    guard let value = T(rawValue: raw) else { throw .unknown(field: field, value: raw) }
    return value
}

/// A mission, typed.
struct Mission: Equatable, Sendable {
    var record: MissionRecord
    var state: MissionState
    var shape: MissionShape

    init(_ record: MissionRecord) throws(MissionError) {
        self.record = record
        state = try typed(record.state, "mission.state")
        shape = try typed(record.shape, "mission.shape")
    }

    var id: String { record.id }
}

/// A step, typed.
struct MissionStep: Equatable, Sendable {
    var record: MissionStepRecord
    var state: StepState

    init(_ record: MissionStepRecord) throws(MissionError) {
        self.record = record
        state = try typed(record.state, "mission_step.state")
    }

    var id: String { record.id }
}

/// A board card, typed.
struct MissionCard: Equatable, Sendable {
    var record: MissionCardRecord
    var lane: CardLane
    var origin: CardOrigin

    init(_ record: MissionCardRecord) throws(MissionError) {
        self.record = record
        lane = try typed(record.lane, "mission_card.lane")
        origin = try typed(record.origin, "mission_card.origin")
    }

    var id: String { record.id }
}
extension Mission {
    /// How many of its steps may work at a time: the shaper's answer, never past the person's limit, at least one.
    var atOnce: Int { max(1, min(record.atOnce, record.maxAgents)) }
    /// The mode it started with (Settings › Missions › On its own, MS3.6); an unknown word reads as Smart.
    var mode: MissionMode { MissionMode(rawValue: record.mode) ?? .smart }
    /// Ask first and the person hasn't pressed Start: Coral saved the plan and starts nothing (M1.5).
    var waitsForStart: Bool { mode == .askFirst && record.personStart == nil && state == .shaping }
}

extension MissionRecord {
    /// Keeps the shaper's answer (MS3.1); nil leaves the record as it was.
    mutating func shaped(_ shape: MissionShaper.Shape?) {
        switch shape {
        case nil: return
        case .one(let reason):
            shapeReason = reason.words
            atOnce = 1
        case .split(let n, _, _):
            shapeReason = nil
            atOnce = n
        }
    }
}
#endif
