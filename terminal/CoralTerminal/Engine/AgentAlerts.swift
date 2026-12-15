import AppKit
import Foundation
import Observation
import os
import TerminalKit
import UserNotifications

/// What one alert says.
struct AgentAlertContent: Equatable, Sendable {
    var title: String
    var subtitle: String
    var body: String
    var tab: String
    /// Needs you plays the chosen system sound; finished is silent.
    var playsSound: Bool
}

/// T3.1 alerts: a macOS notification when an agent needs you or finished, the Dock badge, and the journal writes.
/// The decision is a pure function; the posting, the clock-free "is the app active" and the database are injected
/// so tests never post a real notification.
@MainActor
final class AgentAlerts: NSObject, UNUserNotificationCenterDelegate {
    enum Kind: Sendable { case needsYou, finished }

    static let shared = AgentAlerts()
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "alerts")

    var settings: TerminalSettings = .shared
    var database: TerminalDatabase? { databaseOverride ?? settings.database }
    var databaseOverride: TerminalDatabase?
    var isAppActive: () -> Bool = { NSApp.isActive }
    /// Shows the alert. The default asks macOS for permission at the first alert, then posts.
    lazy var poster: (AgentAlertContent) -> Void = { [weak self] content in self?.postToMacOS(content) }
    /// Plays a system sound by name.
    var playSound: (String) -> Void = { NSSound(named: $0)?.play() }
    var now: () -> ContinuousClock.Instant = { .now }
    /// A quiet Debug run (`QuietRun`): no alert and no sound. A click on one the person has is still theirs.
    var quiet: () -> Bool = { QuietRun.isOn }
    /// At most one needs-you alert per tab this often: an agent that asks again and again (or a hook that says so)
    /// alerts once, and the tab and the Dock badge show the rest.
    static let needsYouGap: Duration = .seconds(10)
    private var lastNeedsYou: [String: ContinuousClock.Instant] = [:]

    private var badgeObservationOn = false

    // MARK: Decision

    /// Whether to alert: the kind's setting must be on, and with "only when away" nothing while the app is active.
    /// Coral Island being open changes nothing: until its link (T7.1) says it told you, a second alert beats none.
    nonisolated static func alert(kind: Kind, settings: (needsYou: Bool, finished: Bool, onlyWhenAway: Bool),
                                  appActive: Bool) -> Bool {
        switch kind {
        case .needsYou: guard settings.needsYou else { return false }
        case .finished: guard settings.finished else { return false }
        }
        return !(settings.onlyWhenAway && appActive)
    }

    // MARK: Events

    /// How long a needs-you alert waits: the host sends the state just before the ask it holds, so the alert can
    /// name what the card asks.
    static let needsYouDelay: Duration = .milliseconds(300)

    /// An agent state arrived for `tab`. One alert per needs-you state, whether a card shows or the agent asks on
    /// its own screen.
    func agentState(_ event: AgentStateEvent, tab: String, model: any WorkspaceReading) {
        switch event.state {
        case .needsYou:
            let key = "needs:\(event.session.uuidString)·\(event.seq)"
            Task { @MainActor [weak self, weak model] in
                try? await Task.sleep(for: Self.needsYouDelay)
                guard let self, let model else { return }
                self.consider(.needsYou, key: key, tab: tab, model: model)
            }
        case .done:
            consider(.finished, key: "done:\(event.session.uuidString)·\(event.seq)", tab: tab, model: model)
        case .working, .idle, .gone:
            break
        }
    }

    /// Every state event goes to the journal. A failure is logged, never shown.
    func journal(_ event: AgentStateEvent, tab: String) {
        let record = AgentEventRecord(
            eventID: "\(event.session.uuidString)·\(event.seq)", kind: .stateChanged, time: Date(),
            agent: Self.agentKind(event.agent).rawValue, sessionID: event.session.uuidString, tabID: tab,
            subagent: false, pendingWork: event.state == .working, detail: Self.name(of: event.state))
        do { try database?.append(record) } catch { Self.log.error("journal write failed: \(error.localizedDescription)") }
    }

    /// An event from raw values, for tests: the test target compiles its own copy of TerminalKit's types, so a test
    /// can't name this module's `AgentStateEvent`.
    static func event(seq: UInt64, session: UUID, state: UInt8, agent: UInt8) -> AgentStateEvent? {
        guard let state = AgentHookState(rawValue: state), let agent = HookAgent(rawValue: agent) else { return nil }
        return AgentStateEvent(seq: seq, session: session, state: state, agent: agent)
    }

    nonisolated static func agentKind(_ agent: HookAgent) -> AgentKind {
        switch agent {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .openCode: .openCode
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .pi: .pi
        case .other: .shell
        }
    }

    nonisolated static func name(of state: AgentHookState) -> String {
        switch state {
        case .working: "working"
        case .needsYou: "needsYou"
        case .done: "done"
        case .idle: "idle"
        case .gone: "gone"
        }
    }

    /// Builds the alert, claims its receipt, then posts. Nothing happens when the settings say no or the key was used.
    func consider(_ kind: Kind, key: String, tab: String, model: any WorkspaceReading) {
        guard !quiet() else { return }
        guard Self.alert(kind: kind,
                         settings: (settings.notifyNeedsYou, settings.notifyFinished, settings.notifyOnlyWhenAway),
                         appActive: isAppActive()),
              let item = model.tabs.first(where: { $0.id == tab }) else { return }
        do {
            guard try database?.reserveNotification(key) == true else { return }
        } catch {
            Self.log.error("receipt failed: \(error.localizedDescription)")
            return
        }
        if kind == .needsYou {
            let at = now()
            if let last = lastNeedsYou[tab], at - last < Self.needsYouGap { return }
            lastNeedsYou[tab] = at
        }
        let name = item.isAgent ? item.agentName : "Agent"
        let card = model.showsHeldAsk(on: tab) ? model.asks[tab]?.content.summary : nil
        poster(AgentAlertContent(
            title: kind == .needsYou ? "\(name) needs you" : "\(name) finished",
            subtitle: model.projects.first { $0.id == item.projectID }?.name ?? "",
            body: kind == .needsYou ? (card ?? item.title) : item.title,
            tab: tab,
            playsSound: kind == .needsYou))
    }

    // MARK: macOS

    private func postToMacOS(_ content: AgentAlertContent) {
        let center = UNUserNotificationCenter.current()
        let sound = settings.notifySound
        Task { @MainActor in
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            guard status == .authorized || status == .provisional else { return }
            let note = UNMutableNotificationContent()
            note.title = content.title
            note.subtitle = content.subtitle
            note.body = content.body
            note.userInfo = ["tab": content.tab]
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: note, trigger: nil))
            } catch {
                Self.log.error("post failed: \(error.localizedDescription)")
                return
            }
            if content.playsSound, sound != "None" { playSound(sound) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let tab = response.notification.request.content.userInfo["tab"] as? String
        // A mod's notification (K9) carries its own key and never a tab: its click is the mod's, under Coral's rules.
        let modNotice = response.notification.request.content.userInfo[ModNotices.modNoticeKey] as? String
        let share = response.notification.request.content.userInfo[OutsideShares.noticeKey] as? String
        let start = response.notification.request.content.userInfo[AgentStartAsks.noticeKey] as? String
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            if let share {
                OutsideShares.clicked(share)
            } else if let start {
                AgentStartAsks.clicked(start)
            } else if let modNotice {
                ModNotices.shared.clickedMac(modNotice)
            } else if let tab { self.show(tab: tab) }
            done()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            done(self.quiet() || (NSApp.isActive && self.settings.notifyOnlyWhenAway) ? [] : [.banner])
        }
    }

    /// Selects the tab in the window that holds it and brings that window forward.
    func show(tab: String) {
        guard let controller = WorkspaceWindowController.all.first(where: { $0.model.tabs.contains { $0.id == tab } })
        else { return }
        controller.actions.perform(.tabFocus(tab))
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Dock badge

    nonisolated static func badgeText(count: Int, enabled: Bool) -> String? {
        enabled && count > 0 ? String(count) : nil
    }

    /// The badge for the open windows right now.
    func refreshBadge() {
        let count = WorkspaceWindowController.all.reduce(0) { $0 + $1.model.totalNeedsCount }
        NSApp.dockTile.badgeLabel = Self.badgeText(count: count, enabled: settings.dockBadge)
    }

    /// Keeps the badge in step with the setting and every window's count, with no event needed.
    func startBadgeObservation() {
        guard !badgeObservationOn else { return }
        badgeObservationOn = true
        observeBadge()
    }

    private func observeBadge() {
        withObservationTracking {
            refreshBadge()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeBadge() }
        }
    }
}
