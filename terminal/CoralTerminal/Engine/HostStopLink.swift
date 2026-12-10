import AppKit
import Foundation
import os
import ServiceManagement
import TerminalKit

/// T0.13: the app's one link to the agent's host for stops. While any window's session lives there (`PTYHostClient`
/// route `.xpc`), it follows stops (`Message.stopFollow`): when the user turns Coral Terminal off under Login Items,
/// launchd tells the host to stop, and the host asks here before it ends anything. The answer comes from `HostStop`,
/// the card's model. The link alone doesn't keep the host running, and it reconnects only while a session is there.
final class HostStopLink: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "host-stop")
    static let shared = HostStopLink()

    /// Everything below runs on `queue`.
    private let queue = DispatchQueue(label: "app.usecoral.Terminal.host-stop")
    private var connection: HostConnection?
    private var source: DispatchSourceRead?
    private var failures = 0

    /// Connects unless it is connected. From any window that took the agent's route.
    static func ensureRunning() {
        shared.queue.async { shared.connect() }
    }

    /// The user's answer, sent on the live connection. False when there is none to send it on.
    func answer(keep: Bool, switchedOff: Bool = true, done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let connection else { return done(false) }
            do {
                try connection.send(.stopAnswer(StopAnswer(keep: keep, switchedOff: switchedOff)))
                done(true)
            } catch {
                Self.log.error("Couldn't send the stop answer: \(String(describing: error), privacy: .public)")
                done(false)
            }
        }
    }

    private func connect() {
        guard connection == nil, let xpc = PTYHostClient.xpc else { return }
        do {
            let opened = try xpc.openStream(version: FrameType.stopFollow.sinceVersion, timeout: 2)
            try opened.send(.stopFollow)
            HostSocket.setNonBlocking(opened.fd)
            let source = DispatchSource.makeReadSource(fileDescriptor: opened.fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readAvailable() }
            source.setCancelHandler { opened.close() }
            connection = opened
            self.source = source
            failures = 0
            source.resume()
            Self.log.info("Following the session host's stops")
        } catch {
            Self.log.notice("Couldn't follow the session host's stops: \(String(describing: error), privacy: .public)")
            retry()
        }
    }

    private func readAvailable() {
        guard let connection else { return }
        let messages: [Message]?
        do { messages = try connection.readMessages() } catch { messages = nil }
        guard let messages else { return lost() }
        for message in messages {
            switch message {
            case .stopping(let notice):
                Self.log.notice("The session host was told to stop with \(notice.sessions) sessions")
                DispatchQueue.main.async { MainActor.assumeIsolated { HostStop.shared.noticed(notice) } }
            case .stopResult(let result):
                Self.log.notice("The session host stopped: \(result.kept.count) kept, \(result.ended.count) ended")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PTYHostClient.agentHostStopped(kept: result.kept)
                        HostStop.shared.finished(result)
                    }
                }
            case .error(let text):
                Self.log.error("The session host refused the stop link: \(text, privacy: .public)")
                return lost()
            default:
                break
            }
        }
    }

    /// The host is gone (it exited, idle or stopped). Tries again while a window's session is still there.
    private func lost() {
        source?.cancel()
        source = nil
        connection = nil
        // A new window checks the agent again rather than trust an answer from before.
        PTYHostClient.readiness.withLock { $0.forget() }
        DispatchQueue.main.async { MainActor.assumeIsolated { HostStop.shared.hostGone() } }
        retry()
    }

    /// 1 s, then up to 5 s apart; only while some window's session lives in the agent's host.
    private func retry() {
        failures += 1
        let delay = min(Double(failures), 5)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                guard PTYHostClient.hasXPCRoutes else { return }
                HostStopLink.ensureRunning()
            }
        }
    }
}

/// The Login Items card's model (T0.13, Figma "Login Items off · T0.13"): one for the app, shown in every window.
@MainActor
@Observable
final class HostStop {
    static let shared = HostStop()

    enum Phase: Equatable {
        /// T1: the sessions end at `deadline` unless the user keeps them; `total` is the whole window, in seconds.
        case warn(count: Int, deadline: Date, total: TimeInterval)
        /// T2: moving them to the socket host.
        case handingOver(count: Int)
        /// T3: they run in the socket host now, until the app quits.
        case handedOver(count: Int)
        /// T4: they ended (Stop now, no answer in time, or a failed move).
        case stopped(count: Int)
    }

    private(set) var phase: Phase?

    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "host-stop")
    /// How long after its notice the app waits for Login Items to read as turned off: the switch and the SIGTERM come
    /// together, and the status may lag.
    static let statusWait: TimeInterval = 1.5
    /// A move or a stop that hasn't reported this long after the deadline counts as stopped.
    static let resultGrace: TimeInterval = 4

    /// Bumped per notice, so a check or timer left over from an earlier one does nothing.
    @ObservationIgnored private var round = 0

    /// The host was told to stop. A switch-off in Login Items (`.requiresApproval`) shows T1; anything else (logout,
    /// shutdown) is answered "stop" at once, with no card, as before T0.13.
    func noticed(_ notice: StopNotice) {
        round += 1
        let this = round
        let deadline = Date().addingTimeInterval(TimeInterval(notice.seconds))
        Task { @MainActor in
            let start = Date()
            while !Self.switchedOff() {
                guard Date().timeIntervalSince(start) < Self.statusWait else {
                    Self.log.notice("The session host is stopping, not by Login Items; letting the sessions end")
                    return HostStopLink.shared.answer(keep: false, switchedOff: false) { _ in }
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard this == round else { return }
            phase = .warn(count: notice.sessions, deadline: deadline, total: TimeInterval(notice.seconds))
            // Backup for a window the user isn't looking at (Figma: the Dock bounces once).
            if !NSApp.isActive, !QuietRun.isOn { NSApp.requestUserAttention(.informationalRequest) }
            watchDeadline(deadline.addingTimeInterval(Self.resultGrace), round: this)
        }
    }

    /// "Keep them running" (⌘⏎): answers at once, so the host's window can't run out meanwhile, then starts the
    /// socket host, which the agent's host waits a moment for. One that doesn't start means the move fails, and the
    /// host's report says they stopped.
    func keep() {
        guard case .warn(let count, _, _) = phase else { return }
        phase = .handingOver(count: count)
        let this = round
        HostStopLink.shared.answer(keep: true) { sent in
            guard !sent else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard this == HostStop.shared.round else { return }
                    HostStop.shared.phase = .stopped(count: count)
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { _ = PTYHostClient.ensureSocketHost() }
    }

    /// "Stop now": no shortcut, so a stray key can't end agents.
    func stopNow() {
        guard case .warn(let count, _, _) = phase else { return }
        phase = .stopped(count: count)
        HostStopLink.shared.answer(keep: false) { _ in }
    }

    /// The host's report, right before it exits.
    func finished(_ result: StopResult) {
        guard phase != nil else { return }
        phase = result.kept.isEmpty ? .stopped(count: result.ended.count) : .handedOver(count: result.kept.count)
    }

    /// The link lost the host. While the card still waits on it, nothing more will come: the sessions ended.
    func hostGone() {
        switch phase {
        case .warn(let count, _, _), .handingOver(let count): phase = .stopped(count: count)
        default: break
        }
    }

    /// T3 or T4: nothing left to answer.
    var isDone: Bool {
        switch phase {
        case .handedOver, .stopped: true
        case .warn, .handingOver, nil: false
        }
    }

    /// Dismiss (⌘.) on T3 and T4.
    func dismiss() {
        phase = nil
    }

    private func watchDeadline(_ at: Date, round this: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at.timeIntervalSinceNow)) {
            MainActor.assumeIsolated {
                guard this == HostStop.shared.round else { return }
                HostStop.shared.hostGone()
            }
        }
    }

    /// The user turned the agent off under Login Items.
    private static func switchedOff() -> Bool {
        guard let agent = PTYHostClient.agent else { return false }
        return SMAppService.agent(plistName: agent.plistName).status == .requiresApproval
    }

    #if DEBUG
    /// Debug renders (`-SampleHostStop warn|handing|handed|stopped`): the card in one state, with no host behind it.
    func showSample(_ name: String) {
        switch name {
        case "warn": phase = .warn(count: 3, deadline: Date().addingTimeInterval(18), total: 20)
        case "handing": phase = .handingOver(count: 3)
        case "handed": phase = .handedOver(count: 3)
        case "stopped": phase = .stopped(count: 3)
        default: break
        }
    }
    #endif
}
