import AppKit
import SwiftUI

/// ST6 Keyboard shortcuts: click a shortcut, then press the new keys. Stored as overrides in
/// `TerminalSettings.shortcuts`; the lead wires the map into the window's keys.
struct KeyboardShortcutsPage: View {
    @Bindable var settings: TerminalSettings
    let state: SettingsWindowState

    /// The command whose keys are being recorded.
    @State private var recording: ShortcutCommand?
    /// T1.9: recording the key that accepts a suggestion's grey text.
    @State private var recordingAccept = false
    @State private var acceptNote: String?
    /// A line under a row while recording ("Use ⌘ or ⌃ with a key.") or after a swap.
    @State private var notes: [ShortcutCommand: String] = [:]
    /// A mod's command whose keys are being recorded (`<mod>.<name>`, docs/39 section 5), and its note while recording.
    @State private var recordingMod: String?
    @State private var modNote: String?
    @State private var monitor: Any?
    @State private var noteTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(settings: TerminalSettings, state: SettingsWindowState) {
        self.settings = settings
        self.state = state
    }

    var body: some View {
        SettingsPageView(page: .keyboardShortcuts) {
            ConfigProblemLine(text: settings.configProblem)
            SettingsSection("Terminal suggestions") {
                acceptRow
                SettingsDivider()
                SettingsRow(id: "shortcuts.showChoices", label: "Show choices",
                            detail: "Your shell's own choices, in a list.") {
                    Keycap("⇥")
                        .accessibilityLabel("Show choices, Tab")
                }
            }
            ForEach(ShortcutCommand.sections, id: \.self) { section in
                SettingsSection(section) {
                    let commands = ShortcutCommand.allCases.filter { $0.section == section }
                    ForEach(commands, id: \.self) { command in
                        commandRow(command)
                        if command == .overview {
                            SettingsDivider()
                            jumpToProjectRow
                            SettingsDivider()
                            allRow
                        }
                        if command != commands.last { SettingsDivider() }
                    }
                }
            }
            modsSection
            SettingsBox {
                SettingsRow("shortcuts.terminalKeys") {
                    CTButton("Terminal settings ↗") { state.openElsewhere?(.terminalSettings) }
                        .accessibilityLabel("Terminal settings, opens in the main window")
                }
                SettingsDivider()
                SettingsRow(TerminalSettings.Key.shortcuts) {
                    CTButton("Restore") { restoreDefaults() }
                        .disabled(settings.shortcuts.isEmpty && settings.modKeys.isEmpty)
                        .opacity(settings.shortcuts.isEmpty && settings.modKeys.isEmpty ? 0.5 : 1)
                        .accessibilityLabel("Restore the default shortcuts")
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: recording)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: recordingAccept)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: recordingMod)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: modNote)
        .onChange(of: state.wantsAcceptKey, initial: true) { _, wants in
            if wants, state.takeAcceptKeyAsk() { startRecordingAccept() }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: notes)
        .animation(.easeInOut(duration: 0.2), value: settings.configProblem)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if note.object is SettingsNSWindow { stopRecording() }
        }
        .onDisappear {
            stopRecording()
            noteTask?.cancel()
        }
    }

    // MARK: Rows

    private func commandRow(_ command: ShortcutCommand) -> some View {
        let combo = ShortcutMap.combo(command, overrides: settings.shortcuts)
        return SettingsRow(id: "shortcuts.\(command.rawValue)", label: command.title, detail: detail(command, combo)) {
            if recording == command {
                Text("Type the new keys")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Theme.coral, lineWidth: 1))
                    .transition(.opacity)
                    .accessibilityLabel("Recording. Type the new keys for \(command.title)")
            } else {
                Button { startRecording(command) } label: {
                    Keycap(combo.shown)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("\(command.title), \(combo.spoken)")
                .accessibilityHint("Changes the shortcut")
                .transition(.opacity)
            }
        }
    }

    // MARK: Mods (docs/39 section 5, Figma K5.1)

    /// Every mod's command with the keys in force; hidden when no mod has one. Reads the registry's rows only: working
    /// them out (and writing the log and the claims) happens outside the view.
    @ViewBuilder private var modsSection: some View {
        let commands = ModKeyCommands.shared
        let rows = commands?.rows ?? []
        if !rows.isEmpty {
            SettingsSection("Mods") {
                if settings.modSuggestionsPaused {
                    SettingsRow(id: "shortcuts.mods.paused", label: "Suggested keys are off", detail: "Since the reset. Your own stay.") {
                        CTButton("Turn on") { commands?.resumeSuggestions() }
                            .accessibilityLabel("Turn on the keys mods suggest")
                    }
                    SettingsDivider()
                }
                ForEach(rows, id: \.command.id) { row in
                    modRow(row)
                    if row.command.id != rows.last?.command.id { SettingsDivider() }
                }
            }
            .transition(.opacity)
        }
    }

    private func modRow(_ row: ModKeyCommands.Row) -> some View {
        let id = row.command.id, title = row.command.title
        let note = recordingMod == id ? modNote ?? Self.recordingLine(row.keys) : row.why ?? row.note
        let detail = [row.command.modName, note].compactMap { $0 }.joined(separator: " · ")
        return SettingsRow(id: "shortcuts.mod.\(id)", label: title, detail: detail) {
            if recordingMod == id {
                Text("Type the new keys")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Theme.coral, lineWidth: 1))
                    .transition(.opacity)
                    .accessibilityLabel("Recording. Type the new keys for \(title)")
            } else {
                Button { startRecordingMod(row) } label: {
                    Keycap(row.keys?.shown ?? "Add keys")
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .opacity(row.why == nil ? 1 : 0.5)
                .contextMenu {
                    if row.source == .person, row.command.suggested != nil {
                        Button("Use suggestion") { settings.setModKey(id, to: nil) }
                    }
                    if row.keys != nil {
                        Button("No keys") { settings.setModKey(id, to: "") }
                    }
                }
                .accessibilityLabel(row.keys.map { "\(title), \($0.spoken)" } ?? "\(title), no keys")
                .accessibilityHint("Changes the keys")
                .accessibilityActions {
                    if row.source == .person, row.command.suggested != nil {
                        Button("Use suggestion") { settings.setModKey(id, to: nil) }
                    }
                    if row.keys != nil {
                        Button("No keys") { settings.setModKey(id, to: "") }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    /// The second line while a mod's keys are recorded.
    static func recordingLine(_ keys: KeyCombo?) -> String {
        keys.map { "Esc keeps \($0.shown). ⌫ resets it." } ?? "Esc keeps no keys. ⌫ resets it."
    }

    private func startRecordingMod(_ row: ModKeyCommands.Row) {
        stopRecording()
        recordingMod = row.command.id
        modNote = nil
        state.recordingShortcut = true
        AccessibilityNotification.Announcement("Press the new keys for \(row.command.title)").post()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated { () -> Bool in
                guard event.window is SettingsNSWindow else { return false }
                recordMod(event)
                return true
            }
            return used ? nil : event
        }
    }

    /// One key press while a mod's keys are recorded: Esc keeps them, ⌫ puts the mod's suggestion back (none when it
    /// has none), other keys go through the same rules as `keys.json` (`ModKeyCommands.settingsProblem`).
    private func recordMod(_ event: NSEvent) {
        guard let id = recordingMod else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection([.command, .shift, .option, .control])
        if mods.isEmpty, event.keyCode == 53 {
            stopRecording()
            return
        }
        if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            settings.setModKey(id, to: nil)
            stopRecording()
            return
        }
        guard let combo = KeyCombo(event: event, optionAlone: true) else {
            modNote = "Use ⌘, ⌃ or ⌥ with a key."
            AccessibilityNotification.Announcement(modNote ?? "").post()
            return
        }
        if let problem = ModKeyCommands.settingsProblem(combo, shortcuts: settings.shortcuts) {
            modNote = problem
            AccessibilityNotification.Announcement(problem).post()
            return
        }
        settings.setModKey(id, to: KeysFile.modText(combo), takingFromOthers: true)
        stopRecording()
    }

    /// T1.9: Accept suggestion. Takes keys that type nothing on their own (→, Tab, ⇧→) as well as ⌘ and ⌃ ones.
    private var acceptRow: some View {
        let combo = settings.suggestAcceptKey
        let detail = acceptNote ?? (recordingAccept ? "Esc keeps \(SuggestionKeys.label(combo)). End always accepts too."
                                                    : "End always accepts too.")
        return SettingsRow(id: TerminalSettings.Key.suggestAcceptKey, label: "Accept suggestion", detail: detail) {
            if recordingAccept {
                Text("Type the new keys")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Theme.coral, lineWidth: 1))
                    .transition(.opacity)
                    .accessibilityLabel("Recording. Type the new keys for Accept suggestion")
            } else {
                Button { startRecordingAccept() } label: {
                    Keycap(SuggestionKeys.label(combo))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Accept suggestion, \(combo.spoken)")
                .accessibilityHint("Changes the key")
                .transition(.opacity)
            }
        }
    }

    private func startRecordingAccept() {
        stopRecording()
        acceptNote = nil
        recordingAccept = true
        state.recordingShortcut = true
        AccessibilityNotification.Announcement("Press the new keys for Accept suggestion").post()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated { () -> Bool in
                guard event.window is SettingsNSWindow else { return false }
                recordAccept(event)
                return true
            }
            return used ? nil : event
        }
    }

    private func recordAccept(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .shift, .option, .control])
        if mods.isEmpty, event.keyCode == 53 { // Esc keeps the old key
            stopRecording()
            return
        }
        if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 { // ⌫ or ⌦: back to →
            settings.suggestAcceptKey = SuggestionKeys.defaultAccept
            stopRecording()
            return
        }
        guard let combo = SuggestionKeys.combo(of: event), SuggestionKeys.canAccept(combo) else {
            acceptNote = "Use an arrow, Tab, or ⌘ or ⌃ with a key."
            AccessibilityNotification.Announcement(acceptNote ?? "").post()
            return
        }
        settings.suggestAcceptKey = combo
        stopRecording()
    }

    /// While recording: the note if any, else how to keep the old keys. Otherwise a swap note for 3 s, else why the
    /// shortcut `keys.json` gives it doesn't apply.
    private func detail(_ command: ShortcutCommand, _ combo: KeyCombo) -> String? {
        if let note = notes[command] { return note }
        if recording == command { return "Esc keeps \(combo.shown)." }
        return settings.keysFileNotes[command.rawValue]
    }

    /// ⌃1 to ⌃9: shown, not editable.
    private var jumpToProjectRow: some View {
        SettingsRow("shortcuts.jumpToProject") {
            HStack(spacing: 5) {
                Keycap("⌃1")
                Text("to")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                Keycap("⌃9")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Control 1 to Control 9")
        }
    }

    /// ⌃0: shown, not editable, like the project keys it sits before.
    private var allRow: some View {
        SettingsRow("shortcuts.all") {
            Keycap("⌃0")
                .accessibilityLabel("Control 0")
        }
    }

    // MARK: Recording

    private func startRecording(_ command: ShortcutCommand) {
        stopRecording()
        notes = [:]
        noteTask?.cancel()
        recording = command
        state.recordingShortcut = true
        AccessibilityNotification.Announcement("Press the new keys for \(command.title)").post()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated { () -> Bool in
                guard event.window is SettingsNSWindow else { return false }
                record(event)
                return true
            }
            return used ? nil : event
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        // A recording note ("Use ⌘ or ⌃ with a key.") ends with the recording; a swap note stays its 3 s.
        if !notesAreSwaps { notes = [:] }
        recording = nil
        recordingMod = nil
        modNote = nil
        recordingAccept = false
        acceptNote = nil
        state.recordingShortcut = false
    }

    /// True when the notes on screen are "Swapped with" lines, which outlive the recording.
    @State private var notesAreSwaps = false

    /// One key press while recording.
    private func record(_ event: NSEvent) {
        guard let command = recording else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .shift, .option, .control])
        if mods.isEmpty, event.keyCode == 53 { // Esc keeps the old keys
            stopRecording()
            return
        }
        if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 { // ⌫ or ⌦: back to the default
            change(command, to: command.defaultCombo)
            return
        }
        guard let combo = KeyCombo(event: event) else {
            setNote("Use ⌘ or ⌃ with a key.", for: command)
            return
        }
        if case .reserved(let title) = ShortcutMap.clash(combo, except: command, overrides: settings.shortcuts) {
            setNote("\(title) already uses these keys.", for: command)
            return
        }
        change(command, to: combo)
    }

    private func change(_ command: ShortcutCommand, to combo: KeyCombo) {
        let clash = ShortcutMap.clash(combo, except: command, overrides: settings.shortcuts)
        var overrides = settings.shortcuts
        guard ShortcutMap.set(command, to: combo, overrides: &overrides) else { return }
        settings.shortcuts = overrides
        stopRecording()
        if case .command(let other) = clash {
            showSwap(command, other)
        }
    }

    private func setNote(_ note: String, for command: ShortcutCommand) {
        notesAreSwaps = false
        notes = [command: note]
        AccessibilityNotification.Announcement(note).post()
    }

    /// "Swapped with <other>." on both rows for 3 s.
    private func showSwap(_ a: ShortcutCommand, _ b: ShortcutCommand) {
        notesAreSwaps = true
        notes = [a: "Swapped with \(b.title).", b: "Swapped with \(a.title)."]
        AccessibilityNotification.Announcement("Swapped with \(b.title).").post()
        noteTask?.cancel()
        noteTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            notes = [:]
            notesAreSwaps = false
        }
    }

    private func restoreDefaults() {
        stopRecording()
        notes = [:]
        settings.shortcuts = [:]
        settings.clearModKeys()
    }
}
