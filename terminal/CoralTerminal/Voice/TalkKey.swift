import AppKit

/// "Right Option held on its own": pure state, fed by `TalkKeyMonitor`. A copy of Coral HQ's (app/Coral/Voice/
/// TalkKey.swift), so the key feels the same in both apps; kept apart because the apps are separate targets. Unlike
/// the island, a click never cancels here: the person may click around their own window while they talk.
struct TalkKeyDetector: Equatable {
    enum Output: Equatable { case none, arm, begin, end, cancel }
    /// How long Right Option must be held alone before talking starts.
    static let holdDelay: TimeInterval = 0.3
    /// Device-dependent modifier bits (NX_DEVICELALTKEYMASK / NX_DEVICERALTKEYMASK).
    static let leftOptionBit: UInt = 0x20
    static let rightOptionBit: UInt = 0x40

    private(set) var state: State = .idle
    enum State: Equatable { case idle, pending(since: Date), active, spoiled }

    mutating func flagsChanged(_ flags: NSEvent.ModifierFlags, at date: Date) -> Output {
        let right = flags.rawValue & Self.rightOptionBit != 0
        let left = flags.rawValue & Self.leftOptionBit != 0
        let others = !flags.intersection([.command, .control, .shift, .function]).isEmpty
        let alone = right && !left && !others

        switch state {
        case .idle:
            guard alone else { return .none }
            state = .pending(since: date)
            return .arm
        case .pending:
            if !right {
                state = .idle
            } else if !alone {
                state = .spoiled
            }
            return .none
        case .active:
            guard !right else { return .none }
            state = .idle
            return .end
        case .spoiled:
            if !right && !left && !others { state = .idle }
            return .none
        }
    }

    /// Any key pressed while armed or talking: a shortcut with ⌥, or typing, so not a talk (Esc lands here too).
    mutating func keyDown() -> Output {
        switch state {
        case .pending:
            state = .spoiled
            return .none
        case .active:
            state = .spoiled
            return .cancel
        case .idle, .spoiled:
            return .none
        }
    }

    mutating func timerFired(at date: Date) -> Output {
        // 10 ms early is fine (timers drift), plus a hair for `Date`'s floating-point precision.
        guard case .pending(let since) = state,
              date.timeIntervalSince(since) >= Self.holdDelay - 0.01 - 1e-6 else { return .none }
        state = .active
        return .begin
    }

    /// Talking ended from inside Coral (an error, a click on the mic): wait for the key to be released before arming
    /// again.
    mutating func reset() {
        switch state {
        case .active, .pending: state = .spoiled
        case .idle, .spoiled: break
        }
    }
}

/// Hears the talk key while Coral Terminal is the front app. Local monitors only: Coral Terminal is in front when it
/// matters, so no Accessibility permission is needed and nothing typed in other apps is ever seen.
@MainActor
final class TalkKeyMonitor {
    /// Whether a hold may start now (the setting is on, a window is in front). Asked when the key goes down.
    var canArm: () -> Bool = { false }
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    var onCancel: () -> Void = {}
    /// A key went down while a talk goes on or words are held: true takes the key (`VoiceTalk.keyAction`).
    var onKey: (_ keyCode: UInt16, _ mods: NSEvent.ModifierFlags) -> Bool = { _, _ in false }

    private var detector = TalkKeyDetector()
    private var monitor: Any?
    private var holdTimer: Task<Void, Never>?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let type = event.type, flags = event.modifierFlags, code = event.keyCode
            let take = MainActor.assumeIsolated { self?.handle(type, flags, code) ?? false }
            return take ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        reset()
    }

    /// Back to idle at once, as if no key were down: Coral went to the back or came forward, and a key let go
    /// meanwhile was never seen.
    func clear() {
        holdTimer?.cancel()
        holdTimer = nil
        detector = TalkKeyDetector()
    }

    /// Talking ended from inside Coral: ignore the rest of this hold.
    func reset() {
        holdTimer?.cancel()
        holdTimer = nil
        detector.reset()
    }

    /// True when the event is taken (never shown to the window).
    private func handle(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, _ code: UInt16) -> Bool {
        switch type {
        case .flagsChanged:
            act(on: detector.flagsChanged(flags, at: Date()))
            return false
        case .keyDown:
            let wasActive = detector.state == .active
            // Esc while holding cancels and is taken, so it never also closes something behind the talk.
            if onKey(code, flags.intersection(.deviceIndependentFlagsMask)) {
                if wasActive { detector.reset() }
                return true
            }
            act(on: detector.keyDown())
            return false
        default:
            return false
        }
    }

    private func act(on output: TalkKeyDetector.Output) {
        switch output {
        case .none:
            break
        case .arm:
            guard canArm() else {
                detector.reset()
                return
            }
            holdTimer?.cancel()
            holdTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(TalkKeyDetector.holdDelay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.act(on: self.detector.timerFired(at: Date()))
            }
        case .begin:
            onBegin()
        case .end:
            onEnd()
        case .cancel:
            onCancel()
        }
    }
}
