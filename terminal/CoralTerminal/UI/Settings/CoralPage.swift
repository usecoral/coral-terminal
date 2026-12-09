import AppKit
import SwiftUI

/// What this Mac has of Coral.app: where it is, its version, and whether it runs.
struct CoralAppStatus: Equatable, Sendable {
    var url: URL?
    var version: String?
    var running: Bool

    static let bundleID = "app.usecoral.Coral"

    var installed: Bool { url != nil }

    /// Whether Coral Island runs now (cheap: the running apps only).
    @MainActor static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Read now from Launch Services and the running apps.
    @MainActor
    static func read() -> CoralAppStatus {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let version = url.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        return CoralAppStatus(url: url, version: version, running: isRunning)
    }
}

/// Coral Island's state as a row's trailing part (R.7): Get Coral Island when it isn't on this Mac, else Open or Not
/// open. Read when shown, when the app comes forward and when any app starts or quits. "Linked" waits for T7.1.
struct CoralIslandStatus: View {
    @State private var coral = CoralAppStatus(url: nil, version: nil, running: false)
    @State private var hasRead = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if coral.installed {
                StatusWord(word: coral.running ? "Open" : "Not open", color: coral.running ? Theme.done : Theme.neutralDot)
                    .transition(.opacity)
            } else if hasRead {
                GetCoralIslandButton()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion || !hasRead ? nil : .easeInOut(duration: 0.2), value: coral)
        .modifier(CoralAppWatch { now in
            if now != coral { coral = now }
            if !hasRead { DispatchQueue.main.async { hasRead = true } }
        })
    }
}

/// "Get Coral Island ↗": usecoral.app in the browser.
struct GetCoralIslandButton: View {
    var body: some View {
        CTButton("Get Coral Island ↗") {
            if let url = URL(string: "https://usecoral.app") { NSWorkspace.shared.open(url) }
        }
        .accessibilityLabel("Get Coral Island, opens usecoral.app")
    }
}

/// Reads Coral Island's state on appear and whenever it may have changed.
private struct CoralAppWatch: ViewModifier {
    let changed: (CoralAppStatus) -> Void

    nonisolated static func isCoral(_ note: Notification) -> Bool {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            == CoralAppStatus.bundleID
    }

    func body(content: Content) -> some View {
        content
            .onAppear { changed(CoralAppStatus.read()) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                changed(CoralAppStatus.read())
            }
            // Only Coral Island's own launch and quit: any other app's say nothing about it.
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
                .filter(Self.isCoral)) { _ in changed(CoralAppStatus.read()) }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
                .filter(Self.isCoral)) { _ in changed(CoralAppStatus.read()) }
    }
}

/// ST7 Coral Island: Coral Terminal works on its own; Coral Island adds the notch and the iPhone. Says only
/// what it can read (installed, version, open), never "Connected" until the link exists (T7.1).
struct CoralAndiPhonePage: View {
    @State private var coral = CoralAppStatus(url: nil, version: nil, running: false)
    @State private var hasRead = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {}

    var body: some View {
        SettingsPageView(page: .coralAndiPhone) {
            SettingsBox { appRow }
            SettingsSection("What it adds") {
                SettingsRow("coral.island") { TrailingWord("With Coral Island") }
                SettingsDivider()
                SettingsRow("coral.iphone") { TrailingWord("With Coral Island") }
                SettingsDivider()
                SettingsRow("coral.names") { TrailingWord("With Coral Island") }
                SettingsDivider()
                SettingsRow("coral.answerOnce") { TrailingWord("With Coral Island") }
            }
            if coral.installed {
                SettingsBox {
                    SettingsRow("coral.open") {
                        CTButton("Open Coral Island") { openCoral() }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion || !hasRead ? nil : .easeInOut(duration: 0.2), value: coral)
        .modifier(CoralAppWatch { now in
            if now != coral { coral = now }
            if !hasRead { DispatchQueue.main.async { hasRead = true } }
        })
    }

    private var appRow: some View {
        let detail = coral.installed
            ? coral.version.map { "Version \($0) on this Mac" } ?? "On this Mac"
            : "Not on this Mac. Free. Adds the notch island and your iPhone."
        return SettingsRow(id: "coral.app", label: "Coral Island", detail: detail) {
            CoralTile()
        } trailing: {
            if coral.installed {
                StatusWord(word: coral.running ? "Open" : "Not open",
                           color: coral.running ? Theme.done : Theme.neutralDot)
                    .transition(.opacity)
            } else {
                GetCoralIslandButton()
                    .transition(.opacity)
            }
        }
    }

    private func openCoral() {
        guard let url = coral.url else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Coral's three dots in a 28 pt rounded square.
private struct CoralTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(Theme.overlay(0.08))
            .frame(width: 28, height: 28)
            .overlay {
                HStack(spacing: 2.5) {
                    Circle().fill(Theme.coral).frame(width: 5, height: 5)
                    Circle().fill(Theme.coral.opacity(0.7)).frame(width: 5, height: 5)
                    Circle().fill(Theme.coral.opacity(0.45)).frame(width: 5, height: 5)
                }
            }
            .accessibilityHidden(true)
    }
}
