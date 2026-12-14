#if MISSIONS
import Foundation
import GRDB

// Crash recovery for missions (missions-plan.md MS1.4). At launch, after the window has reattached to the host's
// sessions, Coral knows which tabs still run an agent (agents live in the host, so most outlive an app restart) and
// which landing locks it holds (none, in a fresh process). From that and the store, `MissionRecovery.plan` decides,
// purely; `TerminalDatabase.recoverMissions` applies the plan in one transaction, through the same checked moves as
// everything else, and journals each act.

struct LockKey: Hashable, Sendable {
    var repo: String
    var target: String
}

enum MissionRecovery {
    struct Plan: Equatable, Sendable {
        /// Steps whose agent is gone: back to queued, so Resume starts them again.
        var requeue: [String] = []
        /// Missions whose work was cut off: Interrupted, with where Resume takes them and how many steps went back.
        var interrupt: [Interrupt] = []
        /// Landing records nobody holds: released and logged.
        var release: [MissionLockRecord] = []

        struct Interrupt: Equatable, Sendable {
            var mission: String
            var from: MissionState
            var resume: MissionState
            var stepsRequeued: Int
        }

        var isEmpty: Bool { requeue.isEmpty && interrupt.isEmpty && release.isEmpty }
    }

    /// Step states with an agent at work in its tab. A step in `review` is the reviewer's, whose tab isn't recorded
    /// until review dispatch (MS4.1), which adds it here.
    static let atWork: Set<StepState> = [.running, .needsYou]

    static func plan(missions: [Mission], steps: [MissionStep], locks: [MissionLockRecord],
                     liveTabs: Set<String>, heldLocks: Set<LockKey>) -> Plan {
        var plan = Plan()
        func live(_ tab: String?) -> Bool { tab.map(liveTabs.contains) ?? false }
        var requeued: [String: Int] = [:]
        for step in steps where atWork.contains(step.state) && !live(step.record.tabID) {
            plan.requeue.append(step.id)
            requeued[step.record.missionID, default: 0] += 1
        }
        let held = Set(locks.filter { heldLocks.contains(LockKey(repo: $0.repo, target: $0.target)) }.map(\.missionID))
        for mission in missions {
            let count = requeued[mission.id] ?? 0
            // A lead that was recorded and is gone. A mission with none recorded (a plan run) has no lead to lose.
            let leadGone = mission.record.leadTab != nil && !live(mission.record.leadTab)
            let resume: MissionState? = switch mission.state {
            // The lead was still planning: it starts again from the ask (shaping always has a lead).
            case .shaping: !live(mission.record.leadTab) ? .shaping : nil
            // Work under way lost an agent, or the lead that coordinates it.
            case .running, .reviewing: count > 0 || leadGone ? mission.state : nil
            // A landing without its lock was cut off; the person lands again (MS5 checks what already landed).
            case .landing: held.contains(mission.id) ? nil : .ready
            // Nothing of Coral's in flight: lost agents' steps wait again, the mission stays as it is.
            case .paused, .ready, .landed, .stopped, .interrupted: nil
            }
            if let resume, mission.state.canMove(to: .interrupted) {
                plan.interrupt.append(.init(mission: mission.id, from: mission.state, resume: resume, stepsRequeued: count))
            }
        }
        plan.release = locks.filter { !heldLocks.contains(LockKey(repo: $0.repo, target: $0.target)) }
        plan.requeue.sort()
        plan.interrupt.sort { $0.mission < $1.mission }
        return plan
    }
}

extension TerminalDatabase {
    /// Recovers every mission at launch: reads, plans and applies in one transaction. Returns what it did.
    @discardableResult
    func recoverMissions(liveTabs: Set<String>, heldLocks: Set<LockKey> = [], at time: Date = Date()) throws -> MissionRecovery.Plan {
        try writer.write { db in
            let missions = try MissionRecord.filter(Column("state") != MissionState.landed.rawValue).fetchAll(db)
                .compactMap { try? Mission($0) }
            let steps = try MissionStepRecord
                .filter(MissionRecovery.atWork.map(\.rawValue).contains(Column("state"))).fetchAll(db)
                .compactMap { try? MissionStep($0) }
            let locks = try MissionLockRecord.fetchAll(db)
            let plan = MissionRecovery.plan(missions: missions, steps: steps, locks: locks,
                                            liveTabs: liveTabs, heldLocks: heldLocks)
            for id in plan.requeue {
                guard var record = try MissionStepRecord.fetchOne(db, key: id) else { continue }
                record.state = try MissionStep(record).state.moved(to: .queued).rawValue
                record.updated = time
                record.ended = nil
                try record.update(db)
                try db.execute(sql: "UPDATE mission SET updated = ? WHERE id = ?",
                               arguments: [time.timeIntervalSince1970, record.missionID])
            }
            for cut in plan.interrupt {
                guard var record = try MissionRecord.fetchOne(db, key: cut.mission) else { continue }
                record.state = try Mission(record).state.moved(to: .interrupted).rawValue
                record.resumeState = cut.resume.rawValue
                record.updated = time
                try record.update(db)
                try Self.writeAct(db, .interrupt(from: cut.from, stepsRequeued: cut.stepsRequeued), mission: cut.mission,
                                  at: time, eventID: "interrupt:\(cut.mission):\(time.timeIntervalSince1970)")
            }
            for lock in plan.release {
                try lock.delete(db)
                try Self.writeAct(db, .lock(target: lock.target, event: .recovered, repo: lock.repo), mission: lock.missionID,
                                  at: time, eventID: "lock-recovered:\(lock.missionID):\(lock.repo):\(lock.target):\(time.timeIntervalSince1970)")
            }
            return plan
        }
    }

    /// Resume (the Interrupted card's button): back to where the mission was cut off.
    @discardableResult
    func resumeMission(_ id: String, at time: Date = Date()) throws -> Mission {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let mission = try Mission(record)
            guard mission.state == .interrupted else {
                throw MissionError.illegalMove(from: mission.state.rawValue, to: record.resumeState ?? "running")
            }
            let target: MissionState = try record.resumeState.map {
                guard let s = MissionState(rawValue: $0) else { throw MissionError.unknown(field: "mission.resume_state", value: $0) }
                return s
            } ?? .running
            record.state = try mission.state.moved(to: target).rawValue
            record.resumeState = nil
            record.updated = time
            try record.update(db)
            try Self.writeAct(db, .resume(to: target), mission: id, at: time, eventID: "resume:\(id):\(time.timeIntervalSince1970)")
            return try Mission(record)
        }
    }

    /// Stop (⌘.) on the mission's card: the person's only hard interrupt. In one transaction the mission moves to
    /// Stopped and every step at work (running, needs you, in review) goes back to queued, so Resume starts it again;
    /// journaled. Returns the tabs those steps ran in, for the caller to stop their agents after the write.
    func stopMission(_ id: String, at time: Date = Date()) throws -> (mission: Mission, tabs: [String]) {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let from = try Mission(record).state
            record.state = try from.moved(to: .stopped).rawValue
            record.updated = time
            let steps = try MissionStepRecord.filter(Column("mission_id") == id)
                .filter(MissionTools.busy.map(\.rawValue).contains(Column("state"))).order(Column("position")).fetchAll(db)
            var tabs: [String] = []
            for var step in steps {
                step.state = try MissionStep(step).state.moved(to: .queued).rawValue
                step.updated = time
                step.ended = nil
                try step.update(db)
                if let tab = step.tabID { tabs.append(tab) }
            }
            try record.update(db)
            try Self.writeAct(db, .stop(from: from, stepsRequeued: steps.count), mission: id, at: time,
                              eventID: "stop:\(id):\(time.timeIntervalSince1970)")
            return (try Mission(record), tabs)
        }
    }
}
#endif
