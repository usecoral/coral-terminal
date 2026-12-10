import Foundation

/// herdr's timers in Coral (P8.9 S4, docs/36 §17.8). A herdr mod's entry keeps its own timers, sleeps and tasks
/// (`coral/herdr/clock` in the runner); after each draw and event the runner says when the next one is due
/// (`RunnerReply.wake`), and this sends the copy `herdr.wake` then: no sooner than `floor` after its last wake, and only
/// while it may run on its own (on screen, its gate open, the Mac awake). Hidden, its timers wait and run once when it
/// shows again (herdr's keep running; Coral's stop). A copy with nothing due has no clock, so an idle mod adds no wakeups.
///
/// Before a copy's first draw it is sent `herdr.start`, so herdr's `init` runs in an event: its writes are real and its
/// commands are a timer's (`ModExec`), never a press's.
@MainActor
final class HerdrClock {
    /// The soonest one wake follows another (herdr's mods ask from 16 ms up; Coral draws a copy at most 30 times a second).
    static let floor: Duration = .milliseconds(50)
    /// The longest a reply may ask to wait in one go; past it, the copy is asked again then.
    static let longest = 86_400_000.0
    /// Coral's own events: no view may send them (`PartsManager.isEventName`).
    nonisolated static let wakeEvent = "herdr.wake"
    nonisolated static let startEvent = "herdr.start"
    nonisolated static func isOwnEvent(_ name: String) -> Bool { name.hasPrefix("herdr.") }

    private var due: [String: ContinuousClock.Instant] = [:]
    private var woke: [String: ContinuousClock.Instant] = [:]
    /// The least time between two wakes of each copy: the floor, or 4 times what its last call took, so a copy whose
    /// calls are costly can't hold the runner (a review found one at the floor could take it 200 ms in every 50).
    private var gap: [String: Duration] = [:]
    private var clocks: [String: Task<Void, Never>] = [:]
    private var started: Set<String> = []

    /// Whether a copy may be woken now. Asked again when its time comes.
    var mayRun: @MainActor (String) -> Bool = { _ in false }
    /// Whether a copy has events waiting: its wake waits for their replies, which say when it is due again.
    var busy: @MainActor (String) -> Bool = { _ in false }
    /// Sends the copy `herdr.wake`, with no activation.
    var fire: @MainActor (String) -> Void = { _ in }

    /// What a reply said: the copy's next timer in `ms`, or none; `took`: how long the copy's code ran for it, in ms.
    func said(_ copy: String, wake ms: Double?, took: Double = 0) {
        stop(copy)
        let cost = took.isFinite && took > 0 ? Duration.milliseconds(min(took, 1000) * 4) : .zero
        gap[copy] = max(Self.floor, cost)
        guard let ms, ms.isFinite, ms >= 0 else {
            due[copy] = nil
            return
        }
        due[copy] = .now + .milliseconds(min(ms, Self.longest))
        sync(copy)
    }

    /// What may run changed (shown, hidden, a yes, sleep): each copy's clock starts or stops.
    func sync() {
        for copy in Set(due.keys).union(clocks.keys) { sync(copy) }
    }

    private func sync(_ copy: String) {
        guard let at = due[copy], mayRun(copy) else { return stop(copy) }
        guard clocks[copy] == nil else { return }
        let when = woke[copy].map { max(at, $0 + (gap[copy] ?? Self.floor)) } ?? at
        clocks[copy] = Task { [weak self] in
            try? await Task.sleep(until: when, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.clocks[copy] = nil
            guard self.due[copy] != nil, self.mayRun(copy) else { return }
            self.woke[copy] = .now
            // One event in line at a time: tried again a floor later (a reply meanwhile says when, anew).
            guard !self.busy(copy) else { return self.sync(copy) }
            // Kept until the wake's reply says when anew: a wake that never came back is sent again a gap later.
            self.fire(copy)
            self.sync(copy)
        }
    }

    private func stop(_ copy: String) { clocks.removeValue(forKey: copy)?.cancel() }

    /// Whether the copy is still to be sent `herdr.start`; true once, until it starts over.
    func needsStart(_ copy: String) -> Bool { started.insert(copy).inserted }

    /// The copy's runtime started over or went: its timers went with it.
    func forget(_ copy: String) {
        stop(copy)
        due[copy] = nil
        woke[copy] = nil
        gap[copy] = nil
        started.remove(copy)
    }

    func forget(where gone: (String) -> Bool) {
        for copy in Set(due.keys).union(clocks.keys).union(started) where gone(copy) { forget(copy) }
    }

    func stopAll() {
        for task in clocks.values { task.cancel() }
        clocks = [:]
    }

    /// For tests: whether a copy's clock runs, and when its next timer is due.
    func ticking(_ copy: String) -> Bool { clocks[copy] != nil }
    func isDue(_ copy: String) -> Bool { due[copy] != nil }
}
