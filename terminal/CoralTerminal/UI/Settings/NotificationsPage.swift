import AppKit
import SwiftUI
import UserNotifications

/// ST5 Notifications: when Coral Terminal lets you know. `AgentAlerts` reads the choices to post the alerts, the
/// Dock badge and the sound; the sound also plays when picked, and the macOS row reads the real permission.
struct NotificationsPage: View {
    @Bindable var settings: TerminalSettings

    /// macOS's answer for this app, nil until read.
    @State private var permission: UNAuthorizationStatus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias K = TerminalSettings.Key

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    var body: some View {
        SettingsPageView(page: .notifications) {
            SettingsSection("Let me know when") {
                SettingsToggleRow(id: K.notifyNeedsYou, isOn: animated($settings.notifyNeedsYou))
                SettingsDivider()
                SettingsToggleRow(id: K.notifyFinished, isOn: animated($settings.notifyFinished))
                SettingsDivider()
                SettingsToggleRow(id: K.notifyOnlyWhenAway, isOn: animated($settings.notifyOnlyWhenAway))
            }
            SettingsSection("How") {
                SettingsMenuRow(id: K.notifySound, selection: soundBinding) {
                    Text("None").tag("None")
                    ForEach(soundChoices, id: \.self) { name in Text(name).tag(name) }
                }
                SettingsDivider()
                SettingsToggleRow(id: K.dockBadge, isOn: animated($settings.dockBadge))
            }
            SettingsSection("With Coral Island") {
                SettingsRow("notifications.withCoral") { CoralIslandStatus() }
            }
            SettingsBox { macOSRow }
        }
        .task { await readPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await readPermission() }
        }
    }

    // MARK: macOS permission

    private var macOSRow: some View {
        let words = Self.permissionWords(permission)
        return SettingsRow(id: "notifications.macOS", label: words.label, detail: words.detail) {
            HStack(spacing: 12) {
                if permission == .denied {
                    StatusWord(word: "Not allowed", color: Theme.needs)
                        .transition(.opacity)
                }
                CTButton("Open System Settings") { Self.openSystemSettings() }
                    .accessibilityHint("Opens Notifications in System Settings")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: permission)
    }

    /// The macOS row's label and second line for a permission status. Nil (not read yet) reads as not asked.
    static func permissionWords(_ status: UNAuthorizationStatus?) -> (label: String, detail: String) {
        switch status {
        case .authorized, .provisional:
            ("Allowed in macOS", "Focus modes still apply.")
        case .denied:
            ("Not allowed in macOS", "Turn them on in System Settings.")
        default:
            ("Not asked yet", "macOS asks the first time an agent needs you.")
        }
    }

    /// Reads the status only; this page never asks for permission.
    private func readPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if status != permission { permission = status }
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Sound

    /// The system sounds, plus the saved one when it is gone, so the menu can still show it.
    private var soundChoices: [String] {
        var names = SystemSounds.names
        if settings.notifySound != "None", !names.contains(settings.notifySound) { names.append(settings.notifySound) }
        return names
    }

    /// Picking a sound plays it once.
    private var soundBinding: Binding<String> {
        Binding(get: { settings.notifySound }, set: { name in
            settings.notifySound = name
            if name != "None" { NSSound(named: NSSound.Name(name))?.play() }
        })
    }

    private func animated<T>(_ binding: Binding<T>) -> Binding<T> {
        settingsAnimated(binding, reduceMotion: reduceMotion)
    }
}

/// The sounds in /System/Library/Sounds, names without their extension, sorted. Read once.
@MainActor
enum SystemSounds {
    static let names: [String] = {
        let folder = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let names = Set(files.map { $0.deletingPathExtension().lastPathComponent }.filter { !$0.hasPrefix(".") })
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()
}
