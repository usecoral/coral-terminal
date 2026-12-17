import AppKit
import CoralCrash
import CoralCrashHandler
import Foundation
import os
import TerminalKit

/// T8.3 crash reports (docs/15-crash-reports.md). After Coral Terminal or one of its
/// helpers crashes, the front window asks once whether to send the report and shows exactly what is sent
/// (`CrashReportSheet`). Nothing leaves the Mac without a click on Send; with Settings › Privacy › Crash reports on
/// Never send, no note is even kept. The report, the sender and the server are Coral Island's (CoralKit `CoralCrash`).
///
/// Where crashes come from: macOS's reports in `~/Library/Logs/DiagnosticReports` for the app, `coral-pty-host`,
/// `coral-hook` and `coral-terminal`; and the notes the app's and the pty host's own handlers write in the Crash
/// folder, for when macOS keeps none. The app's crash is asked about at the next launch; a helper's as soon as it
/// shows up while the app runs.
@MainActor
final class CrashAsk {
    static let shared = CrashAsk()

    private let log = Logger(subsystem: "app.usecoral.Terminal", category: "crash")
    private var started = false
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var lookTask: Task<Void, Never>?
    /// A crash was asked about in this run: the rating card's stars don't follow an update now (Figma RV2).
    private(set) var askedThisLaunch = false

    /// Coral Terminal as `CoralCrash` sees it. macOS writes user folders in its reports as `/Users/USER`, so a tagged
    /// dev build (named like the installed app) can't tell the installed app's helpers' reports from its own.
    static let app: CrashApp = {
        let bundle = Bundle.main
        return CrashApp(name: "Coral Terminal", bundleName: bundle.bundleURL.lastPathComponent,
                        executable: bundle.executableURL?.lastPathComponent ?? "Coral Terminal",
                        bundleID: bundle.bundleIdentifier ?? HostIdentity.appID,
                        helpers: ["coral-pty-host", "coral-hook", "coral-terminal"],
                        modules: ["CoralTerminal", "TerminalKit", "TerminalKitRing", "TerminalKitSpawn", "CoralHistory",
                                  "CoralCrash"])
    }()

    /// `<data folder>/Crash`.
    let folder: URL

    init(folder: URL = URL(fileURLWithPath: DevBuild.crashFolder(home: NSHomeDirectory(), tag: AgentGuard.devTag),
                           isDirectory: true)) {
        self.folder = folder
    }

    var noteURL: URL { folder.appendingPathComponent("last-crash.txt") }
    /// The pty host's note (`HostCrash` in coral-pty-host).
    var hostNoteURL: URL { folder.appendingPathComponent("pty-host-crash.txt") }
    /// While this file is there, neither handler writes a note: "Never send".
    var offURL: URL { folder.appendingPathComponent("off") }

    var isAsking: Bool { TerminalSettings.shared.crashReports == .ask }

    var inbox: CrashInbox {
        var inbox = CrashInbox(app: Self.app,
                               state: CrashClock(asking: isAsking, file: folder.appendingPathComponent("last-seen")),
                               noteURLs: [noteURL, hostNoteURL])
        let info = Bundle.main.infoDictionary
        if let version = info?["CFBundleShortVersionString"] as? String {
            inbox.appVersion = (version, info?["CFBundleVersion"] as? String ?? "?")
        }
        return inbox
    }

    /// Settings came from the app's own database. Otherwise (it couldn't open and Settings fell back to defaults, or
    /// a sample run) "Ask each time" may not be the person's choice, so this run neither asks nor touches "off".
    private var settingsAreReal: Bool {
        TerminalSettings.shared.database?.writer.path == TerminalDatabase.appFileURL.path
    }

    /// Installs the handler and, if the last run crashed, asks a moment after the window is up. Once per launch,
    /// early in `applicationDidFinishLaunching`; `asks` is false for smoke and gate runs, which leave crash reports
    /// alone.
    func start(asks: Bool) {
        guard !started, asks, settingsAreReal else { return }
        started = true
        makeFolder()
        apply()
        guard isAsking else { return }
        inbox.beginIfNeeded(now: Date())
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CoralTerminalSimulateCrash") {
            inbox.writeSimulatedNote(to: noteURL)
        }
        if ProcessInfo.processInfo.arguments.contains("-CoralTerminalCrashNow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                // A real fault, for testing the handler end to end.
                UnsafeMutablePointer<Int>(bitPattern: 0x10)!.pointee = 1
            }
        }
        #endif
        // Let the launch settle; the ask is never the first thing on screen.
        look(after: .seconds(1.5))
        watch()
    }

    /// Settings › Privacy › Crash reports changed.
    func setAsking(_ on: Bool) {
        guard started else { return }
        apply()
        if on {
            // Crashes from while it was off stay unasked.
            CrashClock(asking: true, file: folder.appendingPathComponent("last-seen")).lastSeen = Date()
            watch()
        } else {
            for watcher in watchers { watcher.cancel() }
            watchers = []
            lookTask?.cancel()
        }
    }

    /// The handler and the "Never send" marker follow the setting; with it off, the notes go too.
    private func apply() {
        if isAsking {
            try? FileManager.default.removeItem(at: offURL)
            install()
        } else {
            coral_crash_uninstall()
            FileManager.default.createFile(atPath: offURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            inbox.forget()
        }
    }

    private func makeFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private func install() {
        makeFolder()
        guard coral_crash_install(noteURL.path, CrashMachine.current.noteHeader) else {
            log.error("crash handler not installed: path too long")
            return
        }
        NSSetUncaughtExceptionHandler { exception in
            coral_crash_note_exception(exception.name.rawValue)
        }
    }

    // MARK: Looking

    /// A helper's crash while the app runs: its note lands in the Crash folder, macOS's report in DiagnosticReports.
    private func watch() {
        guard watchers.isEmpty else { return }
        for url in [folder, inbox.diagnosticReports] {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.look(after: .seconds(2)) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers.append(source)
        }
    }

    /// Looks for a crash to ask about after `delay` (a burst of file events makes one look). It waits until no key
    /// was pressed for 2 s, at launch too, so a ↵ typed into a tab never answers the sheet (Send has the ring).
    private func look(after delay: Duration) {
        lookTask?.cancel()
        lookTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.isAsking else { return }
            // The files are read off the main thread; most file events (another app's report, the clock) bring nothing.
            let inbox = self.inbox
            guard await Self.offMain({ inbox.hasNews }) else { return }
            // macOS writes its report a few seconds after the crash; the note can beat it.
            for _ in 0..<4 where await Self.offMain({ inbox.isWaitingForSystemReport }) {
                try? await Task.sleep(for: .seconds(2))
            }
            while !Task.isCancelled, self.showing || self.window == nil || Self.secondsSinceTyping < 2 {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, self.isAsking, let window = self.window else { return }
            let current = self.inbox
            guard let report = await Self.offMain({ current.take(now: Date()) }) else { return }
            self.log.notice("asking about a crash (\(report.process ?? "app", privacy: .public))")
            self.askedThisLaunch = true
            RatingStore.shared.update { $0.crashed(now: Date()) }
            let model = CrashAskModel(report: report, sender: self.makeSender())
            window.ui.askAboutCrash(model)
            #if DEBUG
            // Without clicking: `-CoralTerminalCrashExpand 1` opens the report, `-CoralTerminalCrashSend 1` sends it.
            if LaunchArgument.integer("CoralTerminalCrashExpand") == 1 {
                try? await Task.sleep(for: .seconds(1.5))
                model.toggle()
            }
            if LaunchArgument.integer("CoralTerminalCrashSend") == 1 {
                try? await Task.sleep(for: .seconds(2))
                model.send()
            }
            #endif
        }
    }

    /// Whether a crash is waiting to be asked about (the rating card's stars wait too). Read off the main thread.
    func hasCrashWaiting() async -> Bool {
        guard started, isAsking else { return false }
        let inbox = self.inbox
        return await Self.offMain { inbox.hasNews }
    }

    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility) { work() }.value
    }

    private static var secondsSinceTyping: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    /// The window to ask in: the key one, else any.
    private var window: WorkspaceWindowController? {
        let all = WorkspaceWindowController.all
        return all.first { $0.window.isKeyWindow } ?? all.first { $0.window.isVisible }
    }

    private var showing: Bool { WorkspaceWindowController.all.contains { $0.ui.crashAsk != nil } }

    /// Help › Send Feedback… (K3+++): sent the way crash reports are, to the same relay, under the same anonymous
    /// identity of their own. Nil when this build has no relay: the sheet then offers mail instead.
    func makeFeedbackSender() -> FeedbackSender? {
        guard let crash = makeSender() else { return nil }
        return FeedbackSender(url: crash.url, key: crash.key, authFile: crash.authFile)
    }

    /// Nil when this build has no relay: the sheet then says sending isn't set up.
    func makeSender() -> CrashReportSender? {
        let info = Bundle.main.infoDictionary
        func value(_ name: String) -> String? {
            guard let s = (info?[name] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
                  !s.contains("$(") else { return nil }
            return s
        }
        var url = value("CoralCrashURL").flatMap(URL.init(string:)).flatMap { $0.host?.isEmpty == false ? $0 : nil }
        var key = value("CoralCrashKey")
        #if DEBUG
        // `-CoralTerminalCrashRelayURL http://127.0.0.1:54321 -CoralTerminalCrashRelayKey <key>` for a local stack.
        if let override = LaunchArgument.string("CoralTerminalCrashRelayURL").flatMap(URL.init(string:)),
           let overrideKey = LaunchArgument.string("CoralTerminalCrashRelayKey") {
            url = override
            key = overrideKey
        }
        #endif
        guard let url, let key else { return nil }
        return CrashReportSender(url: url, key: key, authFile: folder.appendingPathComponent("auth.json"))
    }
}

/// The time up to which crashes were asked about, in `<Crash>/last-seen` (seconds since 1970, with fractions: macOS's
/// capture times have them, and a clock cut to whole seconds would ask about the same report again). A file, not the
/// settings database: the inbox reads it off the main actor, and Erase all deletes it with the folder.
struct CrashClock: CrashInboxState {
    let asking: Bool
    let file: URL

    var lastSeen: Date? {
        get {
            (try? String(contentsOf: file, encoding: .utf8))
                .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .map(Date.init(timeIntervalSince1970:))
        }
        nonmutating set {
            if let newValue {
                try? String(newValue.timeIntervalSince1970).write(to: file, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
