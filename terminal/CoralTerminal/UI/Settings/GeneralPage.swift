import CoralSpeech
import SwiftUI

/// ST1 General: how Coral Terminal starts, opens new agents and quits.
struct GeneralPage: View {
    @Bindable var settings: TerminalSettings
    var catalog = AgentCatalog.shared
    var lastStarts = LastStarts.shared
    var updater = Updater.shared
    var greyText = ShellGreyText.shared

    /// Commands kept for suggestions, nil until read or when the database can't be read; and why a clear failed.
    @State private var commandCount: Int?
    @State private var commandError: String?
    /// The Mac's microphones and its default input, read again whenever one comes or goes.
    @State private var microphones: [InputDevice] = []
    @State private var defaultMicrophone: InputDevice?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias K = TerminalSettings.Key

    /// The Command history row's id; Privacy's line opens it (Figma AC4b).
    static let commandHistoryRow = "general.commandHistory"

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    var body: some View {
        SettingsPageView(page: .general) {
            SettingsSection("Start") {
                if Unfinished.shows(.onLaunch) {
                    SettingsMenuRow(id: K.onLaunch, selection: animated($settings.onLaunch)) {
                        Text("Open the last project").tag(TerminalSettings.OnLaunch.lastProject)
                        Text("Open Overview").tag(TerminalSettings.OnLaunch.overview)
                    }
                    SettingsDivider()
                }
                SettingsToggleRow(id: K.openAtLogin, isOn: animated($settings.openAtLogin))
                SettingsDivider()
                SettingsToggleRow(id: K.menuBarIcon, isOn: animated($settings.menuBarIcon))
            }
            SettingsSection("New agents") {
                SettingsRow(K.newTabOpens) { newTabMenu }
                SettingsDivider()
                SettingsMenuRow(id: K.defaultAgent, selection: animated($settings.defaultAgent)) {
                    Text("The last one used").tag(AgentKind?.none)
                    ForEach(agentChoices, id: \.self) { kind in
                        Text(kind.displayName).tag(AgentKind?.some(kind))
                    }
                }
                SettingsDivider()
                SettingsSegmentRow(id: K.newAgentFace, choices: [(TabFace.chat, "Chat"), (.terminal, "Terminal")],
                                   selection: animated($settings.newAgentFace))
                if Unfinished.shows(.nameAndGroup) {
                    SettingsDivider()
                    SettingsToggleRow(id: K.askNameAndGroup, isOn: animated($settings.askNameAndGroup))
                }
                SettingsDivider()
                SettingsMenuRow(id: K.worktreeEnvFiles, selection: animated($settings.worktreeEnvFiles)) {
                    Text("Copy").tag(TerminalSettings.WorktreeEnvFiles.copy)
                    Text("Ask each time").tag(TerminalSettings.WorktreeEnvFiles.ask)
                    Text("Don't copy").tag(TerminalSettings.WorktreeEnvFiles.off)
                }
                SettingsDivider()
                SettingsRow(id: K.worktreeSetupsAllowed, label: SettingsIndex.row(K.worktreeSetupsAllowed)?.label ?? "",
                            detail: setupsLine) {
                    Button("Ask again") { withAnimation(Motion.standard) { settings.worktreeSetupsAllowed = [] } }
                        .disabled(settings.worktreeSetupsAllowed.isEmpty)
                }
            }
            // Talk to your agents (docs/46 §16, Figma V1.7).
            SettingsSection("Talking") {
                SettingsRow(K.talkMicrophone) { microphoneMenu }
                SettingsDivider()
                SettingsMenuRow(id: K.talkKey, selection: animated($settings.talkKey)) {
                    Text("Right ⌥").tag(TerminalSettings.TalkKey.rightOption)
                    Text("Off").tag(TerminalSettings.TalkKey.off)
                }
                SettingsDivider()
                SettingsToggleRow(id: K.talkSendWhenStop, isOn: animated($settings.talkSendWhenStop))
            }
            .task { await watchMicrophones() }
            // T2.11 (Figma K6): where Home's Terminals start, and the repos put off with Not now.
            SettingsSection("Home") {
                SettingsRow(K.homeStartFolder) { startFolderMenu }
                SettingsDivider()
                SettingsRow(id: K.repoOffersOff, label: SettingsIndex.row(K.repoOffersOff)?.label ?? "",
                            detail: putOffLine) {
                    Button("Offer them again") { withAnimation(Motion.standard) { settings.repoOffersOff = [] } }
                        .disabled(settings.repoOffersOff.isEmpty)
                }
            }
            // T5.21: the preview beside an agent.
            SettingsSection("Preview") {
                SettingsMenuRow(id: K.previewStartSize, selection: animated($settings.previewStartSize)) {
                    ForEach(PreviewModel.Zoom.allCases, id: \.self) { zoom in
                        Text(zoom.device.map { "\(zoom.title) · \($0.size)" } ?? zoom.title).tag(zoom.rawValue)
                    }
                }
                SettingsDivider()
                SettingsToggleRow(id: K.previewReplay, isOn: animated($settings.previewReplay))
                SettingsDivider()
                SettingsToggleRow(id: K.previewOpensLinks, isOn: animated($settings.previewOpensLinks))
            }
            // T1.9 (Figma AC4).
            SettingsSection("Terminal suggestions") {
                SettingsToggleRow(id: K.suggestAsYouType, isOn: animated($settings.suggestAsYouType))
                SettingsDivider()
                SettingsToggleRow(id: K.suggestChoicesOnTab, isOn: animated($settings.suggestChoicesOnTab))
                // Only once a shell showed grey text of its own.
                if let theirs = greyText.found {
                    SettingsDivider()
                        .transition(.opacity)
                    SettingsMenuRow(id: K.suggestGreyFrom, selection: animated($settings.suggestGreyFrom),
                                    detail: "Found \(theirs) in your shell.") {
                        Text(theirs).tag(TerminalSettings.GreyTextFrom.theirs)
                        Text("Coral").tag(TerminalSettings.GreyTextFrom.coral)
                    }
                    .transition(.opacity)
                }
                SettingsDivider()
                // Figma AC4b: what Coral keeps, and a way to forget it.
                SettingsRow(id: Self.commandHistoryRow, label: "Command history", detail: commandLine) {
                    CTButton("Clear…", style: .destructive) { confirmClearCommands() }
                        .disabled((commandCount ?? 0) == 0)
                        .opacity((commandCount ?? 0) == 0 ? 0.5 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: commandCount == 0)
                        .accessibilityLabel("Clear command history")
                }
                .detailColor(commandError == nil ? nil : Theme.failure)
            }
            .task { commandCount = settings.shellCommandCount() }
            // AS9 (Figma AP1): tabs that put themselves away, and what a limit does.
            SettingsSection("Tabs") {
                SettingsMenuRow(id: K.putAwayIdle, selection: animated($settings.putAwayIdle)) {
                    ForEach(TerminalSettings.IdleAway.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                SettingsDivider()
                SettingsToggleRow(id: K.putAwayMerged, isOn: animated($settings.putAwayMerged))
                SettingsDivider()
                SettingsToggleRow(id: K.keepOpenPR, isOn: animated($settings.keepOpenPR))
            }
            SettingsSection("Snooze") {
                SettingsMenuRow(id: K.atLimit, selection: animated($settings.atLimit)) {
                    Text("Ask").tag(TerminalSettings.AtLimit.ask)
                    Text("Do nothing").tag(TerminalSettings.AtLimit.nothing)
                }
            }
            // T5.18 FE5.
            SettingsSection("Editing") {
                SettingsToggleRow(id: K.editorInPane, isOn: animated($settings.editorInPane))
            }
            SettingsSection("Close and quit") {
                SettingsToggleRow(id: K.askBeforeClose, isOn: animated($settings.askBeforeClose))
                SettingsDivider()
                SettingsSegmentRow(id: K.whenYouQuit, choices: [(.keepRunning, "Keep running"), (.endThem, "End them")],
                                   selection: animated($settings.whenYouQuit),
                                   detail: Self.quitDetail(settings.whenYouQuit))
                // Asking only means something when quitting stops them (S.1, Figma A2).
                if settings.whenYouQuit == .endThem {
                    SettingsDivider()
                        .transition(.opacity)
                    SettingsToggleRow(id: K.askBeforeQuit, isOn: animated($settings.askBeforeQuit))
                        .transition(.opacity)
                }
            }
            SettingsSection("Updates") {
                SettingsToggleRow(id: K.checkForUpdates, isOn: animated($settings.checkForUpdates))
                SettingsDivider()
                SettingsToggleRow(id: K.whatsNewAfterUpdates, isOn: animated($settings.whatsNewAfterUpdates))
                SettingsDivider()
                SettingsRow(id: "general.version", label: "Version \(Self.versionLine)",
                            detail: Updater.checkedLine(updater.lastChecked)) {
                    CTButton("Check now") { updater.checkForUpdates(nil) }
                        .disabled(!updater.canCheck)
                        .opacity(updater.canCheck ? 1 : 0.5)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: updater.canCheck)
                        .help(updater.isAvailable ? "Look for a newer version now" : "Updates aren't on in this build")
                        .accessibilityHint(updater.isAvailable ? "" : "Updates aren't on in this build")
                }
            }
        }
    }

    /// The When you quit row's second line for `choice`.
    /// "1,284 commands kept on this Mac.", "Nothing kept yet.", or why it can't say.
    private var commandLine: String {
        if let commandError { return commandError }
        guard let commandCount else { return "Kept on this Mac." }
        return Self.commandsLine(commandCount)
    }

    nonisolated static func commandsLine(_ n: Int) -> String {
        switch n {
        case 0: "Nothing kept yet."
        case 1: "1 command kept on this Mac."
        default: "\(n.formatted(.number.grouping(.automatic))) commands kept on this Mac."
        }
    }

    /// A sheet on the Settings window, like Erase all's; Return and Esc are Cancel, Clear is marked destructive.
    private func confirmClearCommands() {
        guard let n = commandCount, n > 0 else { return }
        Task { @MainActor in
            let kept = n == 1 ? "the 1 command" : "the \(n.formatted(.number.grouping(.automatic))) commands"
            guard await PrivacyActions.confirm("Clear command history?",
                                               "Coral Terminal forgets \(kept) it kept for suggestions. Your shell's own "
                                               + "history file stays. This can't be undone.", action: "Clear") else { return }
            do {
                try TerminalSuggestions.shared.clearHistory()
                commandError = nil
            } catch {
                commandError = "Couldn't clear them: \(error.localizedDescription)"
            }
            commandCount = settings.shellCommandCount()
        }
    }

    nonisolated static func quitDetail(_ choice: TerminalSettings.WhenYouQuit) -> String {
        switch choice {
        case .keepRunning: "Agents and shells go on and reopen where they were."
        case .endThem: "Each agent can be picked up again from its history."
        }
    }

    /// "0.1 (12)": the bundle's short version and build.
    static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    // MARK: Talking

    /// Figma V1.8: Automatic (with the device it picks now), System default, then each microphone by name. A
    /// Bluetooth one says what listening through it costs.
    private var microphoneMenu: some View {
        let shown = Self.microphoneTitle(settings.talkMicrophone, devices: microphones, systemDefault: defaultMicrophone)
        return Menu {
            Picker("", selection: animated($settings.talkMicrophone)) {
                Text(Self.microphoneTitle(.automatic, devices: microphones, systemDefault: defaultMicrophone))
                    .tag(InputChoice.automatic)
                Text("System default").tag(InputChoice.systemDefault)
                Divider()
                ForEach(microphones) { device in
                    VStack(alignment: .leading) {
                        Text(device.name)
                        if device.transport == .bluetooth { Text(Self.bluetoothNote) }
                    }
                    .tag(InputChoice.device(uid: device.uid))
                }
                // A saved microphone that isn't connected stays visible, so the menu shows the pick.
                if case .device(let uid) = settings.talkMicrophone, !microphones.contains(where: { $0.uid == uid }) {
                    Text(shown).tag(settings.talkMicrophone)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(shown)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
        .accessibilityLabel(SettingsIndex.row(K.talkMicrophone)?.label ?? "")
        .accessibilityValue(shown)
        .accessibilityHint(SettingsIndex.row(K.talkMicrophone)?.detail ?? "")
    }

    nonisolated static let bluetoothNote = "Your sound drops to call quality while you talk"

    /// "Automatic · MacBook Pro Microphone", "System default", a device's name, or "Not connected" for one that's gone.
    nonisolated static func microphoneTitle(_ choice: InputChoice, devices: [InputDevice], systemDefault: InputDevice?)
        -> String {
        switch choice {
        case .automatic:
            let picked = InputDevice.resolve(.automatic, devices: devices, systemDefault: systemDefault)
            return picked.map { "Automatic · \($0.name)" } ?? "Automatic"
        case .systemDefault:
            return "System default"
        case .device(let uid):
            return devices.first { $0.uid == uid }?.name ?? "Not connected"
        }
    }

    private func watchMicrophones() async {
        func read() {
            microphones = InputDevices.all()
            defaultMicrophone = InputDevices.systemDefault()
        }
        let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watch = InputDevices.watch { changed.yield() }
        read()
        // Until the page goes: the task's cancel ends the loop.
        for await _ in changes { read() }
        watch.stop()
    }

    // MARK: + and ⌘T open

    /// The folder most projects sit in (the default), the home folder, or the one picked in All's menu (Choose a
    /// Folder… is there, where the folder panel can be the window's own sheet).
    private var startFolderMenu: some View {
        let chosen = settings.homeStartFolder
        let current = chosen.map { Project.shownPath($0) } ?? "Where most projects are"
        return Menu {
            choice("Where most projects are", picked: chosen == nil) { settings.homeStartFolder = nil }
            choice("~  (your home folder)", picked: chosen == NSHomeDirectory()) {
                settings.homeStartFolder = NSHomeDirectory()
            }
            if let chosen, chosen != NSHomeDirectory() {
                choice(Project.shownPath(chosen), picked: true) {}
            }
        } label: {
            Text(current)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
        .accessibilityLabel(SettingsIndex.row(K.homeStartFolder)?.label ?? "")
        .accessibilityValue(current)
    }

    /// A menu choice the system ticks when it is the one in use.
    private func choice(_ title: String, picked: Bool, _ pick: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { picked }, set: { if $0 { pick() } }))
    }

    /// "2 allowed. Each runs before the agent in a new worktree." or what the row is for.
    private var setupsLine: String {
        switch settings.worktreeSetupsAllowed.count {
        case 0: SettingsIndex.row(K.worktreeSetupsAllowed)?.detail ?? ""
        case 1: "1 allowed. It runs in each new worktree before the agent starts."
        case let n: "\(n) allowed. Each runs in its repo's new worktrees before the agent starts."
        }
    }

    /// "2 repos. Coral won't offer them as projects." or what Not now does.
    private var putOffLine: String {
        switch settings.repoOffersOff.count {
        case 0: SettingsIndex.row(K.repoOffersOff)?.detail ?? ""
        case 1: "1 repo. Coral won't offer it as a project."
        case let n: "\(n) repos. Coral won't offer them as projects."
        }
    }

    /// A compact menu whose choices show their second line (Figma 957:4307); the checkmark marks the pick.
    private var newTabMenu: some View {
        Menu {
            Picker("", selection: animated($settings.newTabOpens)) {
                ForEach(TerminalSettings.NewTabOpens.allCases, id: \.self) { choice in
                    VStack(alignment: .leading) {
                        Text(title(choice))
                        Text(detail(choice))
                    }
                    .tag(choice)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(title(settings.newTabOpens))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
        .accessibilityLabel(SettingsIndex.row(K.newTabOpens)?.label ?? "")
        .accessibilityValue(title(settings.newTabOpens))
        .accessibilityHint(detail(settings.newTabOpens))
    }

    private func title(_ choice: TerminalSettings.NewTabOpens) -> String {
        switch choice {
        case .terminal: "Terminal"
        case .lastAgent: "Your last agent"
        case .sameAsOpenTab: "Same as the open tab"
        }
    }

    private func detail(_ choice: TerminalSettings.NewTabOpens) -> String {
        switch choice {
        case .terminal: "A plain shell"
        case .lastAgent: lastAgentLine
        case .sameAsOpenTab: "Matches the tab you're on"
        }
    }

    /// "Now: Claude Code · Opus", or "None yet" before any agent started.
    private var lastAgentLine: String {
        guard let kind = lastStarts.lastKind else { return "None yet" }
        let modelID = lastStarts.pick(kind: kind, projectFolder: nil)?.model
        let list = catalog.models[kind]
        let model = modelID.map { id in list?.options.first { $0.id == id }?.name ?? id } ?? list?.defaultName
        return ["Now: \(kind.displayName)", model].compactMap { $0 }.joined(separator: " · ")
    }

    /// The installed agents, plus the saved pick when it isn't installed, so the menu can still show it.
    private var agentChoices: [AgentKind] {
        var kinds = catalog.installed.map(\.kind)
        if let pick = settings.defaultAgent, !kinds.contains(pick) { kinds.append(pick) }
        return kinds
    }

    private func animated<T>(_ binding: Binding<T>) -> Binding<T> {
        settingsAnimated(binding, reduceMotion: reduceMotion)
    }
}
