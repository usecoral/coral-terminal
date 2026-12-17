#if MISSIONS
import CoralUsage
import Foundation
import GRDB

// MS3.7: each mission's spend meters (`mission_spend`, MissionSchema.swift) and the budget pause, Add and resume.

struct MissionSpendRecord: StoreRecord {
    static let databaseTableName = "mission_spend"

    var missionID: String
    var vendor: String
    var baseline: Int
    var last: Int
    var carried: Int
    var resetsAt: Date?

    enum CodingKeys: String, CodingKey {
        case vendor, baseline, last, carried
        case missionID = "mission_id", resetsAt = "resets_at"
    }

    var meter: MissionSpend.Meter {
        var m = MissionSpend.Meter(vendor: vendor, used: last, resetsAt: resetsAt)
        m.baseline = baseline
        m.carried = carried
        return m
    }

    init(mission: String, _ meter: MissionSpend.Meter) {
        missionID = mission
        vendor = meter.vendor
        baseline = meter.baseline
        last = meter.last
        carried = meter.carried
        resetsAt = meter.resetsAt
    }
}

extension TerminalDatabase {
    /// The states whose spend Coral meters: a step has started and the mission isn't over.
    nonisolated static let metering: Set<MissionState> = [.running, .reviewing, .paused]

    /// Each mission's meters, by mission id.
    func spendMeters() throws -> [String: [MissionSpend.Meter]] {
        try writer.read { db in
            Dictionary(grouping: try MissionSpendRecord.fetchAll(db), by: \.missionID).mapValues { $0.map(\.meter) }
        }
    }

    /// A usage read: every metered mission's meters move on, and a running mission with a vendor past its limit (and a
    /// step still to do on it) pauses, journaled. `starting` (a mission about to start its first step) is metered from
    /// now too. Returns the missions this read paused.
    @discardableResult
    func readSpend(_ tools: [ToolUsage], starting: String? = nil, at time: Date) throws -> [String] {
        try writer.write { db in
            var paused: [String] = []
            for record in try MissionRecord.fetchAll(db) {
                let mission = try Mission(record)
                guard Self.metering.contains(mission.state) || mission.id == starting else { continue }
                let old = try MissionSpendRecord.filter(Column("mission_id") == mission.id).fetchAll(db).map(\.meter)
                let meters = MissionSpend.read(old, tools: tools, now: time)
                for meter in meters { try MissionSpendRecord(mission: mission.id, meter).save(db) }
                guard let limit = record.spendLimit, [.running, .reviewing].contains(mission.state) else { continue }
                let steps = try MissionStepRecord.filter(Column("mission_id") == mission.id).fetchAll(db).map { try MissionStep($0) }
                guard !MissionSpend.pausing(meters, limit: limit, mission: mission, steps: steps).isEmpty else { continue }
                var next = record
                next.state = try mission.state.moved(to: .paused).rawValue
                next.updated = time
                try next.update(db)
                _ = try Self.writeAct(db, .pause(reason: .budget, percent: limit), mission: mission.id, at: time,
                                      eventID: "pause:\(mission.id):\(time.timeIntervalSince1970)")
                paused.append(mission.id)
            }
            return paused
        }
    }

    /// Add on the budget card: the mission's limit goes up by `percent`; a paused mission with room again resumes.
    /// Returns its state after.
    @discardableResult
    func addSpend(_ id: String, percent: Int, at time: Date) throws -> MissionState {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let mission = try Mission(record)
            record.spendLimit = (record.spendLimit ?? MissionLimits.defaultSpend) + percent
            record.updated = time
            let meters = try MissionSpendRecord.filter(Column("mission_id") == id).fetchAll(db).map(\.meter)
            let steps = try MissionStepRecord.filter(Column("mission_id") == id).fetchAll(db).map { try MissionStep($0) }
            if mission.state == .paused,
               MissionSpend.pausing(meters, limit: record.spendLimit!, mission: mission, steps: steps).isEmpty {
                record.state = try mission.state.moved(to: .running).rawValue
                try record.update(db)
                _ = try Self.writeAct(db, .resume(to: .running), mission: id, at: time,
                                      eventID: "resume:\(id):\(time.timeIntervalSince1970)")
                return .running
            }
            try record.update(db)
            return mission.state
        }
    }

    /// Finish with another vendor: a budget-paused mission runs again so Edit's Apply can move its steps (the caller
    /// applies the edit right after). Journaled as a resume.
    /// Finish with didn't apply: the mission resumed for it is paused at its limit again, journaled.
    func repauseForBudget(_ id: String, at time: Date) throws {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let mission = try Mission(record)
            guard mission.state == .running, let limit = record.spendLimit else { return }
            record.state = try mission.state.moved(to: .paused).rawValue
            record.updated = time
            try record.update(db)
            _ = try Self.writeAct(db, .pause(reason: .budget, percent: limit), mission: id, at: time,
                                  eventID: "pause:\(id):\(time.timeIntervalSince1970)")
        }
    }

    func resumeFromBudget(_ id: String, at time: Date) throws {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let mission = try Mission(record)
            guard mission.state == .paused else { return }
            record.state = try mission.state.moved(to: .running).rawValue
            record.updated = time
            try record.update(db)
            _ = try Self.writeAct(db, .resume(to: .running), mission: id, at: time,
                                  eventID: "resume:\(id):\(time.timeIntervalSince1970)")
        }
    }
}
#endif
