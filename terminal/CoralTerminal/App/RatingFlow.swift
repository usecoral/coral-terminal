import AppKit
import OSLog

/// When the "Rate Coral Terminal" card opens on its own (Figma RV1, RV2): once, a moment after the first window of a
/// launch that follows an update is up and settled. The schedule is `RatingSchedule`'s; Help › Rate Coral Terminal…
/// and ⌘K open the stars themselves (`WorkspaceWindowController.openRating`).
@MainActor
enum RatingFlow {
    /// The launch is never the first thing on screen.
    static let settle: Duration = .seconds(1.5)

    #if DEBUG
    /// `-CoralTerminalSampleRating updated|stars|love|off|sentLove|sentOff`: that step, filled, with nothing saved
    /// and nothing sent. With `-CoralTerminalSampleRain 0.8` the rain is held at that second over `love`.
    static let sample: String? = LaunchArgument.string("CoralTerminalSampleRating")
    #endif

    /// The app quits on its own terms: the next launch doesn't count this run as a crash.
    static func quitting() {
        RatingStore.shared.update { $0.quit() }
    }

    /// Once per launch, after the first window opened. Smoke and gate runs never call it.
    static func start(settings: TerminalSettings = .shared) {
        #if DEBUG
        if let sample {
            showSample(sample)
            return
        }
        #endif
        guard let version = AppVersion.running else { return }
        var launch = RatingSchedule.Launch.same
        let now = Date()
        RatingStore.shared.update { launch = $0.launch(version, now: now, existingSince: existingSince(now: now)) }
        guard case .updated(_, let previousSince) = launch else { return }
        Task { @MainActor in
            guard let window = await settledWindow() else { return }
            let crashed = CrashAsk.shared.askedThisLaunch ? true : await CrashAsk.shared.hasCrashWaiting()
            let opening = RatingStore.shared.schedule.opening(.update(previousSince: previousSince), now: Date(),
                                                              whatsNewOn: settings.whatsNewAfterUpdates, crashed: crashed)
            switch opening {
            case .whatsNew: window.openRating(at: .updated, previousSince: previousSince, crashedThisLaunch: crashed)
            case .stars: window.openRating(at: .stars, previousSince: previousSince, crashedThisLaunch: crashed)
            case nil: break
            }
        }
    }

    /// The window to show it in once the launch settled: the key one, else any, and never under a sheet (a crash
    /// report's ask comes first). Gives up after a minute.
    /// When the data folder was made, if more than ten minutes before this launch: a person who ran a build from
    /// before the card (it saved no version), not a fresh install that just made the folder.
    private static func existingSince(now: Date) -> Date? {
        let path = AgentGuard.appSupportFolder.path
        guard let made = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date,
              made < now.addingTimeInterval(-600) else { return nil }
        return made
    }

    private static func settledWindow() async -> WorkspaceWindowController? {
        try? await Task.sleep(for: settle)
        for _ in 0..<60 {
            let all = WorkspaceWindowController.all
            if let window = all.first(where: { $0.window.isKeyWindow }) ?? all.first(where: { $0.window.isVisible }),
               window.canOpenTerminal, window.ui.onboarding == nil {
                return window
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }

    #if DEBUG
    private static func showSample(_ name: String) {
        Task { @MainActor in
            guard let window = await settledWindow() else { return }
            switch name {
            case "updated": window.openRating(at: .updated)
            case "stars": window.openRating(at: .stars)
            default:
                window.openRating(at: .stars)
                window.ui.ratingAsk?.fillSample(name)
                if name == "love", BlushRain.heldAt != nil {
                    window.ui.ratingRain = (start: Date(), seed: 7)
                }
            }
            // For checking that the card never took the keys: what has them once it showed.
            try? await Task.sleep(for: .seconds(1))
            let holder = window.window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            Logger(subsystem: "app.usecoral.Terminal", category: "rating")
                .notice("sample \(name, privacy: .public) shown; first responder: \(holder, privacy: .public)")
            // `-CoralTerminalSampleRatingReport <file>`: the same line in a file, for a capture script.
            if let file = LaunchArgument.string("CoralTerminalSampleRatingReport") {
                try? "\(name) \(holder)\n".write(toFile: file, atomically: true, encoding: .utf8)
            }
        }
    }
    #endif
}
