import AppKit
import CoralSpeech
import Foundation
import Observation

/// The app's own settings (T1.6), kept in the database's `setting` table. Every property saves on set; a value
/// that is missing or can't be read keeps its default. The ones a person can change by hand, their shortcuts and the
/// layout, are files in the config folder (`ConfigFolder`, F.7): read at launch, written on every change, with a
/// copy in the database so Back up keeps them.
@MainActor @Observable
final class TerminalSettings {
    enum OnLaunch: String, Codable, CaseIterable, Sendable { case lastProject, overview }
    enum NewTabOpens: String, Codable, CaseIterable, Sendable { case terminal, lastAgent, sameAsOpenTab }
    enum ThemeChoice: String, Codable, CaseIterable, Sendable { case light, dark, matchMac }
    enum TabsPlacement: String, Codable, CaseIterable, Sendable { case side, top }
    enum ChatText: String, Codable, CaseIterable, Sendable { case smaller, standard, larger }
    enum CursorShape: String, Codable, CaseIterable, Sendable { case block, bar, underline }
    enum CrashReports: String, Codable, CaseIterable, Sendable { case ask, never }
    /// What ⌘Q does to running agents and shells (S.1): they go on in the PTY host and reopen next launch, or end.
    enum WhenYouQuit: String, Codable, CaseIterable, Sendable { case keepRunning, endThem }
    /// T1.9: whose grey text shows when the shell has its own (zsh-autosuggestions, fish, ble.sh).
    enum GreyTextFrom: String, Codable, CaseIterable, Sendable { case theirs, coral }
    /// docs/42 item 1: whether a new worktree gets the repo's `.env` files (`WorktreeEnvFiles`).
    enum WorktreeEnvFiles: String, Codable, CaseIterable, Sendable { case copy, ask, off }
    /// AP1: when quiet tabs put themselves away.
    enum IdleAway: String, Codable, CaseIterable, Sendable {
        case never, after3, after7, after14

        var days: Int? {
            switch self {
            case .never: nil
            case .after3: 3
            case .after7: 7
            case .after14: 14
            }
        }

        var title: String { days.map { "After \($0) days" } ?? "Never" }
    }
    /// SZ4: what happens when the open tab's agent is out of its plan's limit: the card, or nothing.
    enum AtLimit: String, Codable, CaseIterable, Sendable { case ask, nothing }
    /// The key held to talk (docs/46 §16): Right ⌥ alone, as in Coral HQ's island, or none.
    enum TalkKey: String, Codable, CaseIterable, Sendable { case rightOption, off }

    /// The keys in the `setting` table, one per property.
    enum Key {
        static let onLaunch = "general.onLaunch"
        static let openAtLogin = "general.openAtLogin"
        static let menuBarIcon = "general.menuBarIcon"
        static let newTabOpens = "general.newTabOpens"
        static let homeStartFolder = "general.homeStartFolder"
        static let repoOffersOff = "general.repoOffersOff"
        static let defaultAgent = "general.defaultAgent"
        static let newAgentFace = "general.newAgentFace"
        static let askNameAndGroup = "general.askNameAndGroup"
        static let whenYouQuit = "general.whenYouQuit"
        static let askBeforeQuit = "general.askBeforeQuit"
        static let askBeforeClose = "general.askBeforeClose"
        static let worktreeEnvFiles = "general.worktreeEnvFiles"
        static let worktreeSetupsAllowed = "general.worktreeSetupsAllowed"
        static let handOffAt = "agents.handOffAt"
        static let agentUpdates = "agents.updates"
        static let previewReplay = "preview.replay"
        static let previewOpensLinks = "preview.openLinks"
        static let previewStartSize = "preview.startSize"
        static let agentsStartAgents = "agents.startAgents"
        static let checkForUpdates = "general.checkForUpdates"
        static let whatsNewAfterUpdates = "general.whatsNewAfterUpdates"
        static let theme = "appearance.theme"
        static let colorTheme = "appearance.colorTheme"
        static let addedThemes = "appearance.addedThemes"
        static let tabsPlacement = "appearance.tabsPlacement"
        static let layoutChoice = "appearance.layout"
        static let terminalFont = "appearance.terminalFont"
        static let terminalFontSize = "appearance.terminalFontSize"
        static let chatText = "appearance.chatText"
        static let chatWidth = "appearance.chatWidth"
        static let cursorShape = "appearance.cursorShape"
        static let cursorBlink = "appearance.cursorBlink"
        static let notifyNeedsYou = "notifications.needsYou"
        static let notifyFinished = "notifications.finished"
        static let notifyOnlyWhenAway = "notifications.onlyWhenAway"
        static let notifySound = "notifications.sound"
        static let dockBadge = "notifications.dockBadge"
        static let crashReports = "privacy.crashReports"
        static let suggestAsYouType = "suggestions.asYouType"
        static let suggestChoicesOnTab = "suggestions.choicesOnTab"
        static let suggestGreyFrom = "suggestions.greyFrom"
        static let suggestAcceptKey = "suggestions.acceptKey"
        static let editorInPane = "editing.editorInPane"
        static let putAwayIdle = "tabs.putAwayIdle"
        static let putAwayMerged = "tabs.putAwayMerged"
        static let keepOpenPR = "tabs.keepOpenPR"
        static let atLimit = "snooze.atLimit"
        static let shortcuts = "shortcuts.overrides"
        static let talkMicrophone = "talking.microphone"
        static let talkKey = "talking.holdKey"
        static let talkSendWhenStop = "talking.sendWhenStop"
        #if MISSIONS
        /// Also the word tools/release.sh looks for: a release build without MISSIONS must not contain it.
        static let missions = "missions.enabled"
        /// MS3.6 (Figma M6): On its own, spend per mission and agents at once.
        static let missionMode = "missions.onItsOwn"
        static let missionSpend = "missions.spendPerMission"
        static let missionAgents = "missions.agentsAtOnce"
        #endif
    }

    /// Every key, in the order the window shows them.
    nonisolated static let allKeys: [String] = [
        Key.onLaunch, Key.openAtLogin, Key.menuBarIcon, Key.newTabOpens, Key.homeStartFolder, Key.repoOffersOff, Key.defaultAgent, Key.newAgentFace, Key.askNameAndGroup,
        Key.whenYouQuit, Key.askBeforeQuit, Key.askBeforeClose, Key.worktreeEnvFiles, Key.worktreeSetupsAllowed, Key.checkForUpdates, Key.whatsNewAfterUpdates, Key.theme, Key.colorTheme, Key.addedThemes, Key.tabsPlacement, Key.layoutChoice,
        Key.terminalFont, Key.terminalFontSize, Key.chatText, Key.chatWidth, Key.cursorShape, Key.cursorBlink,
        Key.notifyNeedsYou, Key.notifyFinished, Key.notifyOnlyWhenAway, Key.notifySound, Key.dockBadge,
        Key.handOffAt, Key.agentUpdates, Key.agentsStartAgents, Key.crashReports, Key.shortcuts,
        Key.suggestAsYouType, Key.suggestChoicesOnTab, Key.suggestGreyFrom, Key.suggestAcceptKey,
        Key.editorInPane, Key.previewReplay, Key.previewOpensLinks, Key.previewStartSize,
        Key.putAwayIdle, Key.putAwayMerged, Key.keepOpenPR, Key.atLimit,
        Key.talkMicrophone, Key.talkKey, Key.talkSendWhenStop,
    ] + missionsKeys

    #if MISSIONS
    nonisolated private static let missionsKeys = [Key.missions, Key.missionMode, Key.missionSpend, Key.missionAgents]
    #else
    nonisolated private static let missionsKeys: [String] = []
    #endif

    /// Where the Context meter can offer Hand off, in percent.
    nonisolated static let handOffMarks = [50, 60, 70, 80, 90]
    /// `handOffAt` when the meter never offers it.
    nonisolated static let handOffOff = 0

    /// Off as it is, else the offered mark nearest `percent` (the lower on a tie).
    nonisolated static func handOffMark(_ percent: Int) -> Int {
        guard percent != handOffOff else { return handOffOff }
        return handOffMarks.min { abs($0 - percent) < abs($1 - percent) } ?? 80
    }

    /// The terminal font sizes the window offers.
    nonisolated static let fontSizes: ClosedRange<Double> = 9...24

    /// How wide a chat's conversation may be, in points; a narrower pane still narrows it.
    nonisolated static let chatWidths: ClosedRange<Double> = 480...1600
    nonisolated static let defaultChatWidth: Double = 640

    /// The app file. If it can't be opened, an in-memory database so the window still works, and
    /// `lastWriteError` says changes won't be kept. The unit tests run inside the app: they get an in-memory one,
    /// so no test ever reads or writes the person's settings.
    static let shared: TerminalSettings = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           let memory = try? TerminalDatabase.inMemory() {
            return TerminalSettings(database: memory)
        }
        do {
            #if DEBUG
            // Debug: `-SampleDatabase PATH` (absolute) keeps settings and the workspace in that file, so a live test
            // never touches the person's own.
            if let path = LaunchArgument.string("SampleDatabase"), path.hasPrefix("/") {
                return TerminalSettings(database: try TerminalDatabase(fileURL: URL(fileURLWithPath: path)), folder: .app)
            }
            #endif
            return TerminalSettings(database: try TerminalDatabase(fileURL: TerminalDatabase.appFileURL), folder: .app)
        } catch {
            let fallback = try? TerminalDatabase.inMemory()
            // No files either: written from defaults, they would win over the real values next launch.
            return TerminalSettings(store: fallback, folder: nil,
                                    error: "Couldn't open the settings file, so changes last until you quit.")
        }
    }()

    // NOT WIRED YET: stored only, nothing reads it. Must be wired before ship.
    var onLaunch: OnLaunch = .lastProject {
        didSet { if onLaunch != oldValue { save(onLaunch, Key.onLaunch) } }
    }
    /// SettingsEffects keeps it in step with the SMAppService login item.
    var openAtLogin: Bool = false {
        didSet { if openAtLogin != oldValue { save(openAtLogin, Key.openAtLogin) } }
    }
    /// Coral's icon in the Mac's menu bar (`MenuBarItem`).
    var menuBarIcon: Bool = true {
        didSet { if menuBarIcon != oldValue { save(menuBarIcon, Key.menuBarIcon) } }
    }
    var newTabOpens: NewTabOpens = .terminal {
        didSet { if newTabOpens != oldValue { save(newTabOpens, Key.newTabOpens) } }
    }
    /// Whether a new worktree gets the repo's `.env` files: copied (the default), asked each time, or never.
    var worktreeEnvFiles: WorktreeEnvFiles = .copy {
        didSet { if worktreeEnvFiles != oldValue { save(worktreeEnvFiles, Key.worktreeEnvFiles) } }
    }
    /// T2.11 (Figma K6): where a Terminal in Home starts, picked in All's menu. Nil: the folder most projects sit in
    /// (`HomeStart.automatic`). A folder gone since falls back the same way.
    var homeStartFolder: String? = nil {
        didSet { if homeStartFolder != oldValue { save(homeStartFolder, Key.homeStartFolder) } }
    }
    /// T2.11: repos whose "Open it as a project?" card was put off with Not now. It never comes back for them. The
    /// newest `repoOffersOffLimit` are kept.
    var repoOffersOff: [String] = [] {
        didSet { if repoOffersOff != oldValue { save(repoOffersOff.isEmpty ? nil : repoOffersOff, Key.repoOffersOff) } }
    }
    nonisolated static let repoOffersOffLimit = 200

    /// docs/42 item 1: the worktree setup commands the person said yes to, each as `WorktreeSetup.approval` (a hash
    /// of the repo and the exact command: a changed command asks again). The newest `worktreeSetupsLimit` are kept.
    var worktreeSetupsAllowed: [String] = [] {
        didSet {
            if worktreeSetupsAllowed != oldValue {
                save(worktreeSetupsAllowed.isEmpty ? nil : worktreeSetupsAllowed, Key.worktreeSetupsAllowed)
            }
        }
    }

    nonisolated static let worktreeSetupsLimit = 200

    func allowWorktreeSetup(_ approval: String) {
        worktreeSetupsAllowed = Array((worktreeSetupsAllowed.filter { $0 != approval } + [approval]).suffix(Self.worktreeSetupsLimit))
    }

    /// Not now on a repo's card: kept, newest last, the oldest let go past the limit.
    func putOffRepoOffer(_ folder: String) {
        var folders = repoOffersOff.filter { $0 != folder }
        folders.append(folder)
        repoOffersOff = Array(folders.suffix(Self.repoOffersOffLimit))
    }

    /// Nil: the last one used. Stored as the raw value; nil deletes the key.
    var defaultAgent: AgentKind? = nil {
        didSet { if defaultAgent != oldValue { save(defaultAgent?.rawValue, Key.defaultAgent) } }
    }
    var newAgentFace: TabFace = .terminal {
        didSet { if newAgentFace != oldValue { save(newAgentFace.rawValue, Key.newAgentFace) } }
    }
    // NOT WIRED YET: stored only, nothing reads it. Must be wired before ship.
    var askNameAndGroup: Bool = false {
        didSet { if askNameAndGroup != oldValue { save(askNameAndGroup, Key.askNameAndGroup) } }
    }
    var whenYouQuit: WhenYouQuit = .keepRunning {
        didSet { if whenYouQuit != oldValue { save(whenYouQuit, Key.whenYouQuit) } }
    }
    /// Only when quitting ends them (`whenYouQuit`, or ⌥⌘Q's one-off).
    var askBeforeQuit: Bool = true {
        didSet { if askBeforeQuit != oldValue { save(askBeforeQuit, Key.askBeforeQuit) } }
    }
    /// ⌘W on a tab at work asks first: an agent working or waiting for you, a command running in a Terminal.
    var askBeforeClose: Bool = true {
        didSet { if askBeforeClose != oldValue { save(askBeforeClose, Key.askBeforeClose) } }
    }
    /// Percent of the context where the inspector's Context row turns amber and offers Hand off (one of
    /// `handOffMarks`), or `handOffOff`.
    var handOffAt: Int = 80 {
        didSet {
            // Set inside its own didSet, the snapped value doesn't run this again: it is saved here.
            let mark = Self.handOffMark(handOffAt)
            if mark != handOffAt { handOffAt = mark }
            if handOffAt != oldValue { save(handOffAt, Key.handOffAt) }
        }
    }
    /// The preview (T5.21): Instant replay keeps the last 30 s while the pane shows (off: pictures only while recording).
    var previewReplay: Bool = true {
        didSet { if previewReplay != oldValue { save(previewReplay, Key.previewReplay) } }
    }
    /// ⌘-click on a localhost link in a terminal opens it in the preview instead of the browser.
    var previewOpensLinks: Bool = false {
        didSet { if previewOpensLinks != oldValue { save(previewOpensLinks, Key.previewOpensLinks) } }
    }
    /// How a new preview lays its page out: a `PreviewModel.Zoom` raw value.
    var previewStartSize: String = "fit" {
        didSet { if previewStartSize != oldValue { save(previewStartSize, Key.previewStartSize) } }
    }
    /// Talking (Figma V1.7): the microphone to listen with, stored as `InputChoice`'s Codable form. Automatic keeps
    /// Bluetooth headphones out of their call mode when the Mac has a microphone of its own.
    var talkMicrophone: InputChoice = .automatic {
        didSet { if talkMicrophone != oldValue { save(talkMicrophone, Key.talkMicrophone) } }
    }
    /// Hold to talk: Right ⌥ alone while Coral Terminal is in front, or off (the mic button still works).
    var talkKey: TalkKey = .rightOption {
        didSet { if talkKey != oldValue { save(talkKey, Key.talkKey) } }
    }
    /// Letting go sends what was said; off, the words wait in the box until ↵.
    var talkSendWhenStop: Bool = true {
        didSet { if talkSendWhenStop != oldValue { save(talkSendWhenStop, Key.talkSendWhenStop) } }
    }
    /// Newer agent versions in the top bar and Settings › Agents (Figma UP1–UP4): npm is asked once a day.
    var agentUpdates: Bool = true {
        didSet { if agentUpdates != oldValue { save(agentUpdates, Key.agentUpdates) } }
    }
    /// AS1 (docs/41 §2.5): an agent in a tab may start agent tabs, message them, read their replies and stop them,
    /// after Coral's card asks once per project. Off until the person turns it on.
    var agentsStartAgents: Bool = false {
        didSet {
            guard agentsStartAgents != oldValue else { return }
            save(agentsStartAgents, Key.agentsStartAgents)
            if !quiet { Self.agentsStartAgentsChanged?(agentsStartAgents) }
        }
    }
    /// Told when the person turns "Agents can start agents" on or off (`AgentActs` tells every host). Only the app's
    /// own wiring sets it, so a test's settings never reach a host.
    @ObservationIgnored static var agentsStartAgentsChanged: ((Bool) -> Void)?
    #if MISSIONS
    /// Missions' runtime switch (missions-plan.md MS0.3), under the MISSIONS build flag. Off until the person turns it
    /// on; read it through `Missions.isOn`.
    var missions: Bool = false {
        didSet {
            guard missions != oldValue else { return }
            save(missions, Key.missions)
            Self.missionsChanged?(missions)
        }
    }

    @ObservationIgnored static var missionsChanged: ((Bool) -> Void)?
    /// Settings › Missions › On its own (MS3.6). New missions take it; a running one keeps its own.
    var missionMode: MissionMode = .smart {
        didSet { if missionMode != oldValue { save(missionMode, Key.missionMode) } }
    }
    /// Spend per mission, in percent of the week: one of `MissionLimits.spendChoices`.
    var missionSpend: Int = MissionLimits.defaultSpend {
        didSet {
            let held = MissionLimits.spend(missionSpend)
            if held != missionSpend { missionSpend = held }
            if missionSpend != oldValue { save(missionSpend, Key.missionSpend) }
        }
    }
    /// Agents at once, per mission: 1 up to the tree's working limit.
    var missionAgents: Int = MissionTools.defaultMaxAgents {
        didSet {
            let held = MissionLimits.agents(missionAgents)
            if held != missionAgents { missionAgents = held }
            if missionAgents != oldValue { save(missionAgents, Key.missionAgents) }
        }
    }
    #endif
    /// Sparkle's daily check (`Updater`).
    var checkForUpdates: Bool = true {
        didSet { if checkForUpdates != oldValue { save(checkForUpdates, Key.checkForUpdates) } }
    }
    /// After an update, the "Updated to" card shows what's new (Figma RV1). Off, the stars can still follow an update
    /// on their own schedule (`RatingSchedule`).
    var whatsNewAfterUpdates: Bool = true {
        didSet { if whatsNewAfterUpdates != oldValue { save(whatsNewAfterUpdates, Key.whatsNewAfterUpdates) } }
    }
    var theme: ThemeChoice = .matchMac {
        didSet { if theme != oldValue { save(theme, Key.theme) } }
    }
    /// The theme every window shows (Settings › Appearance › Theme, Figma TH1): nil for Coral's own, Coral Light and
    /// Charcoal. A theme file has one side and keeps the windows on it. A pick takes away what a layout's switch said
    /// (`themeSwitch`).
    var colorTheme: LayoutLook.ThemeChoice? {
        didSet {
            // "coral" by name is Coral's own: kept as nothing picked.
            if let colorTheme, colorTheme.picked != colorTheme {
                self.colorTheme = colorTheme.picked
                return
            }
            guard colorTheme != oldValue else { return }
            // A Debug sample folder's layout moves the pick for the run only: never into the person's database.
            if folder?.mirrorsToDatabase != false { save(colorTheme, Key.colorTheme) }
            themeSwitch = nil
        }
    }
    /// The gallery's themes the person added to the grid (TG1): from More themes, Random's Keep or a link, by slug, in
    /// the order added. Only names the app has (`BundledThemes`).
    var addedThemes: [String] = [] {
        didSet { if addedThemes != oldValue { save(addedThemes.isEmpty ? nil : addedThemes, Key.addedThemes) } }
    }

    /// Puts a gallery theme in the grid, once.
    func addTheme(_ slug: String) {
        guard BundledThemes.theme(slug) != nil, !addedThemes.contains(slug) else { return }
        addedThemes.append(slug)
    }

    /// The slugs kept that the app still has, each once.
    static func addedThemes(_ stored: [String]) -> [String] {
        var seen = Set<String>()
        return stored.filter { LayoutLook.isThemeName($0) && BundledThemes.theme($0) != nil && seen.insert($0).inserted }
    }
    /// A layout that names a theme moved the pick when it was switched to (last pick wins, Figma TH2): which, and
    /// the theme it replaced, for the line under the themes and its "Back to". For this run only.
    struct ThemeSwitch: Equatable {
        var layout: String
        var before: LayoutLook.ThemeChoice?
    }
    private(set) var themeSwitch: ThemeSwitch?

    /// A layout called `layout` brings `theme`: it becomes the pick, and the line under the themes says so. Nothing
    /// when it is the pick already.
    func switchTheme(to theme: LayoutLook.ThemeChoice?, byLayout layout: String) {
        guard colorTheme != theme else { return }
        let before = colorTheme
        colorTheme = theme
        themeSwitch = ThemeSwitch(layout: layout, before: before)
    }
    /// Which of Coral's own two layouts is Coral's own: tabs on the side or on top (T2.8). Each window swaps its
    /// layout as it changes (`YoursLayout.bind`, `WorkspaceWindowController.watchLayout`). While another layout is in
    /// use (`layoutChoice`) it is the one the way home goes back to.
    var tabsPlacement: TabsPlacement = .side {
        didSet {
            guard tabsPlacement != oldValue else { return }
            save(tabsPlacement, Key.tabsPlacement)
            saveFile(.layout)
        }
    }
    /// The layout in use when it isn't Coral's own (L9): a layout file in `layouts/` by its name, as `layout.json`
    /// says it. Nil: Coral's own, the one `tabsPlacement` says. A build without views keeps the name and shows
    /// Coral's own.
    var layoutChoice: String? {
        didSet {
            guard layoutChoice != oldValue else { return }
            // Any choice since launch is newer than what `layout.json` said while Coral was closed.
            switchedWhileClosed = nil
            save(layoutChoice, Key.layoutChoice)
            saveFile(.layout)
        }
    }

    /// Settings › Appearance › Tabs: Coral's own layout with its tabs there. Another layout in use steps aside for
    /// it, and stays in the list.
    func showTabs(_ placement: TabsPlacement) {
        layoutChoice = nil
        tabsPlacement = placement
    }
    /// Nil: the engine's default font.
    var terminalFont: String? = nil {
        didSet { if terminalFont != oldValue { save(terminalFont, Key.terminalFont) } }
    }
    /// Clamped to 9...24 on set.
    var terminalFontSize: Double = 13 {
        didSet {
            let clamped = Self.clampedSize(terminalFontSize)
            // Setting it again inside didSet runs this once more with the clamped value, which saves it.
            // Set inside its own didSet, the clamped value doesn't run this again: it is saved below.
            if clamped != terminalFontSize { terminalFontSize = clamped }
            if terminalFontSize != oldValue { save(terminalFontSize, Key.terminalFontSize) }
        }
    }
    var chatText: ChatText = .standard {
        didSet { if chatText != oldValue { save(chatText, Key.chatText) } }
    }
    /// Clamped to 480...1600 on set, as `terminalFontSize` is.
    var chatWidth: Double = TerminalSettings.defaultChatWidth {
        didSet {
            let clamped = Self.clampedChatWidth(chatWidth)
            if clamped != chatWidth { chatWidth = clamped }
            if chatWidth != oldValue { save(chatWidth, Key.chatWidth) }
        }
    }
    var cursorShape: CursorShape = .block {
        didSet { if cursorShape != oldValue { save(cursorShape, Key.cursorShape) } }
    }
    var cursorBlink: Bool = false {
        didSet { if cursorBlink != oldValue { save(cursorBlink, Key.cursorBlink) } }
    }

    var notifyNeedsYou: Bool = true {
        didSet { if notifyNeedsYou != oldValue { save(notifyNeedsYou, Key.notifyNeedsYou) } }
    }

    /// T1.9: a grey ending from history as you type at a shell prompt.
    var suggestAsYouType: Bool = true {
        didSet { if suggestAsYouType != oldValue { save(suggestAsYouType, Key.suggestAsYouType) } }
    }
    /// T5.18 FE5: Coral's shells set EDITOR to Coral's editor (the pane on the right) when the user set none.
    var editorInPane: Bool = true {
        didSet { if editorInPane != oldValue { save(editorInPane, Key.editorInPane) } }
    }
    /// AP1: quiet tabs put themselves away after this long.
    var putAwayIdle: IdleAway = .after7 {
        didSet { if putAwayIdle != oldValue { save(putAwayIdle, Key.putAwayIdle) } }
    }
    /// AP1: a tab whose PR mark turns merged puts itself away.
    var putAwayMerged: Bool = true {
        didSet { if putAwayMerged != oldValue { save(putAwayMerged, Key.putAwayMerged) } }
    }
    /// AP1: a tab with an open PR mark never puts itself away.
    var keepOpenPR: Bool = true {
        didSet { if keepOpenPR != oldValue { save(keepOpenPR, Key.keepOpenPR) } }
    }
    /// SZ4: Ask (the card) or Do nothing when the open tab's agent hits its limit.
    var atLimit: AtLimit = .ask {
        didSet { if atLimit != oldValue { save(atLimit, Key.atLimit) } }
    }
    /// T1.9: Tab at a zsh prompt shows zsh's choices in Coral's list.
    var suggestChoicesOnTab: Bool = true {
        didSet { if suggestChoicesOnTab != oldValue { save(suggestChoicesOnTab, Key.suggestChoicesOnTab) } }
    }
    /// T1.9: the shell's own grey text by default; Coral's pauses it in Coral's shells (never in the user's files).
    var suggestGreyFrom: GreyTextFrom = .theirs {
        didSet { if suggestGreyFrom != oldValue { save(suggestGreyFrom, Key.suggestGreyFrom) } }
    }
    /// T1.9: the key that accepts the grey text (End always does too).
    var suggestAcceptKey: KeyCombo = SuggestionKeys.defaultAccept {
        didSet { if suggestAcceptKey != oldValue { save(suggestAcceptKey, Key.suggestAcceptKey) } }
    }
    var notifyFinished: Bool = true {
        didSet { if notifyFinished != oldValue { save(notifyFinished, Key.notifyFinished) } }
    }
    var notifyOnlyWhenAway: Bool = true {
        didSet { if notifyOnlyWhenAway != oldValue { save(notifyOnlyWhenAway, Key.notifyOnlyWhenAway) } }
    }
    /// A name from /System/Library/Sounds without its extension, or "None".
    var notifySound: String = "Glass" {
        didSet { if notifySound != oldValue { save(notifySound, Key.notifySound) } }
    }
    var dockBadge: Bool = true {
        didSet { if dockBadge != oldValue { save(dockBadge, Key.dockBadge) } }
    }
    /// Ask after a crash, or never (`CrashAsk`, T8.3; `SettingsEffects` passes changes on).
    var crashReports: CrashReports = .ask {
        didSet { if crashReports != oldValue { save(crashReports, Key.crashReports) } }
    }
    /// Only the user's changes, by `ShortcutCommand.rawValue`; a missing id uses the default. Empty deletes the key.
    var shortcuts: [String: KeyCombo] = [:] {
        didSet {
            guard shortcuts != oldValue else { return }
            if !quiet {
                // A shortcut set here replaces what the file had for it, applied or not.
                for id in Set(oldValue.keys).union(shortcuts.keys) where oldValue[id] != shortcuts[id] {
                    otherKeys[id] = nil
                    keysFileNotes[id] = nil
                }
            }
            save(shortcuts.isEmpty ? nil : shortcuts, Key.shortcuts)
            saveFile(.keys)
        }
    }

    /// The way home (⌃⌥⇧Esc, docs/36 §10.4): every shortcut back on its default, the keys given to mods' commands set
    /// aside, the keys mods suggested paused until the person turns them on again in Settings (docs/39 section 5), and
    /// `keys.json` as it was kept as `keys.json.previous`. Gives what puts it back, or nil when nothing was changed.
    func setShortcutsAside() -> (() -> Void)? {
        let mods = modKeys
        let pauses = !modSuggestionsPaused && modSuggestionsApply()
        guard !shortcuts.isEmpty || !mods.isEmpty || pauses else { return nil }
        let before = (shortcuts: shortcuts, other: otherKeys, notes: keysFileNotes)
        let keys = !shortcuts.isEmpty || !otherKeys.isEmpty
        // Set aside first, so the save that follows writes Coral's own file beside the person's, not over it.
        if keys, let folder, folderUsable { try? folder.setAside(.keys) }
        if pauses { modSuggestionsPaused = true }
        otherKeys = [:]
        keysFileNotes = [:]
        if shortcuts.isEmpty {
            if keys { saveFile(.keys) }
        } else {
            shortcuts = [:]
        }
        saveModKeys()
        return { [weak self] in
            guard let self else { return }
            // What the person set since is their newer word: nothing older comes back over it.
            if self.shortcuts.isEmpty {
                for (id, text) in before.other where self.otherKeys[id] == nil { self.otherKeys[id] = text }
                self.keysFileNotes = before.notes
                self.shortcuts = before.shortcuts
            } else {
                for (id, text) in before.other where KeysFile.modCommand(id) != nil && self.otherKeys[id] == nil { self.otherKeys[id] = text }
            }
            if pauses { self.modSuggestionsPaused = false }
            self.saveFile(.keys)
            self.saveModKeys()
        }
    }

    /// Whether any mod's suggested keys apply now (`ModKeyCommands` says): the way home has something to pause.
    @ObservationIgnored var modSuggestionsApply: () -> Bool = { false }

    /// True after the way home: no mod's suggested keys apply until the person turns them on in Settings › Keys.
    var modSuggestionsPaused = false {
        didSet {
            guard modSuggestionsPaused != oldValue, !quiet else { return }
            try? database?.setSetting(modSuggestionsPaused ? true : nil, for: Self.modPausedKey)
        }
    }

    static let modPausedKey = "modKeys.paused"
    /// The layout `layout.json` named when Coral last read or wrote it ("" for Coral's own): what the file is measured
    /// against at launch (`switchedWhileClosed`). Not one of the settings: nothing in Settings shows it.
    static let layoutSeenKey = "config.layoutSeen"
    /// The database's copy of the keys given to mods' commands, for when `keys.json` can't be used.
    static let modKeysKey = "modKeys.person"

    private func saveModKeys() {
        guard !quiet else { return }
        let keys = modKeys
        try? database?.setSetting(keys.isEmpty ? nil : keys, for: Self.modKeysKey)
    }

    /// Why the last change couldn't be saved, in plain words; nil once a save goes through.
    private(set) var lastWriteError: String?

    /// Where the settings live; the Privacy page reads Recently closed from it too. Nil only when even an
    /// in-memory database couldn't open.
    @ObservationIgnored let database: TerminalDatabase?
    /// True while loading or resetting, so those assignments don't write.
    @ObservationIgnored private var quiet = false
    /// Where `keys.json` and `layout.json` live. Nil (the tests' shared settings): the database only.
    @ObservationIgnored let folder: ConfigFolder?
    /// Entries in `keys.json` that don't apply (ids this version doesn't know, or shortcuts Settings wouldn't take),
    /// written back as they were. Mods' commands (`<mod>.<name>`) are among them; observed, so Settings › Keys › Mods
    /// and the window see a change (docs/39 section 5).
    private var otherKeys: [String: String] = [:]

    /// The keys the person gave mods' commands in `keys.json`, by `<mod>.<name>` (`KeysFile.modCommand`), as written:
    /// `ModKeyCommands` reads what they say. An id that names no mod's command this Coral can read isn't here, and stays
    /// in the file as it was.
    var modKeys: [String: String] { otherKeys.filter { KeysFile.modCommand($0.key) != nil } }

    /// Sets the keys of a mod's command (`<mod>.<name>`) in `keys.json`: `""` for none, nil to take the person's word
    /// away (the mod's suggestion may apply again). Another id changes nothing.
    /// `takingFromOthers`: another command the person gave the same keys goes back to its mod's suggestion (Settings
    /// records the newest word); one they cleared on purpose stays cleared.
    func setModKey(_ id: String, to text: String?, takingFromOthers: Bool = false) {
        guard KeysFile.modCommand(id) != nil, otherKeys[id] != text else { return }
        if takingFromOthers, let text, case .keys(let combo) = KeysFile.modKeys(text) {
            for (other, theirs) in modKeys where other != id && KeysFile.modKeys(theirs) == .keys(combo) { otherKeys[other] = nil }
        }
        otherKeys[id] = text
        saveFile(.keys)
        saveModKeys()
    }

    /// Every mod's command back on its suggested keys (Settings › Keys › Restore): the person's words for them go.
    func clearModKeys() {
        let ids = otherKeys.keys.filter { KeysFile.modCommand($0) != nil }
        guard !ids.isEmpty else { return }
        for id in ids { otherKeys[id] = nil }
        saveFile(.keys)
        saveModKeys()
    }
    /// Files that were there but couldn't be read: the database's copy stands, and the next save sets the file aside
    /// (`<name>.previous`) instead of overwriting what the person wrote.
    @ObservationIgnored private var unreadable: Set<ConfigFolder.File> = []
    /// The bytes last read from or written to each file (nil inside: it wasn't there), so a save can tell an edit
    /// made since.
    @ObservationIgnored private var seen: [ConfigFolder.File: Data?] = [:]
    /// False when the folder failed its checks: nothing is written there until it passes again.
    @ObservationIgnored private var folderUsable = false
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    /// Why a config file isn't in use, in plain words (Settings › Keyboard shortcuts and Appearance show it).
    private(set) var configProblem: String?
    /// Shortcuts in `keys.json` that don't apply, by `ShortcutCommand.rawValue`: "Quit keeps ⌘Q.".
    private(set) var keysFileNotes: [String: String] = [:]

    init(database: TerminalDatabase, folder: ConfigFolder? = nil) {
        self.database = database
        self.folder = folder
        load()
        if folder != nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadFiles() }
            }
        }
    }

    private init(store: TerminalDatabase?, folder: ConfigFolder?, error: String) {
        database = store
        self.folder = folder
        load()
        lastWriteError = error
    }

    /// Closes the database before Erase or Restore replaces its file. Errors are ignored: the file goes either
    /// way. Changes after this aren't kept (`lastWriteError` says so).
    func closeDatabase() {
        try? database?.close()
    }

    /// Puts every setting back to its default and removes every key (not shown in the UI yet; for tests and later).
    func resetAll() {
        quiet = true
        onLaunch = .lastProject
        openAtLogin = false
        menuBarIcon = true
        newTabOpens = .terminal
        worktreeEnvFiles = .copy
        homeStartFolder = nil
        repoOffersOff = []
        worktreeSetupsAllowed = []
        defaultAgent = nil
        newAgentFace = .terminal
        askNameAndGroup = false
        whenYouQuit = .keepRunning
        askBeforeQuit = true
        askBeforeClose = true
        checkForUpdates = true
        whatsNewAfterUpdates = true
        agentUpdates = true
        agentsStartAgents = false
        previewReplay = true
        previewOpensLinks = false
        previewStartSize = "fit"
        talkMicrophone = .automatic
        talkKey = .rightOption
        talkSendWhenStop = true
        #if MISSIONS
        missions = false
        missionMode = .smart
        missionSpend = MissionLimits.defaultSpend
        missionAgents = MissionTools.defaultMaxAgents
        #endif
        theme = .matchMac
        colorTheme = nil
        addedThemes = []
        tabsPlacement = .side
        layoutChoice = nil
        terminalFont = nil
        terminalFontSize = 13
        chatText = .standard
        chatWidth = Self.defaultChatWidth
        cursorShape = .block
        cursorBlink = false
        notifyNeedsYou = true
        notifyFinished = true
        notifyOnlyWhenAway = true
        notifySound = "Glass"
        dockBadge = true
        handOffAt = 80
        crashReports = .ask
        suggestAsYouType = true
        suggestChoicesOnTab = true
        editorInPane = true
        putAwayIdle = .after7
        putAwayMerged = true
        keepOpenPR = true
        atLimit = .ask
        suggestGreyFrom = .theirs
        suggestAcceptKey = SuggestionKeys.defaultAccept
        shortcuts = [:]
        otherKeys = [:]
        keysFileNotes = [:]
        quiet = false
        for file in ConfigFolder.File.allCases { saveFile(file) }
        guard let database else { return }
        do {
            for key in Self.allKeys { try database.setSetting(String?.none, for: key) }
            lastWriteError = nil
        } catch {
            lastWriteError = "Couldn't reset the settings: \(error.localizedDescription)"
        }
    }

    /// Reads every key; a missing or unreadable value keeps the default.
    private func load() {
        quiet = true
        defer { quiet = false }
        if let v = read(Key.onLaunch, OnLaunch.self) { onLaunch = v }
        if let v = read(Key.openAtLogin, Bool.self) { openAtLogin = v }
        if let v = read(Key.menuBarIcon, Bool.self) { menuBarIcon = v }
        if let v = read(Key.newTabOpens, NewTabOpens.self) { newTabOpens = v }
        if let v = read(Key.worktreeEnvFiles, WorktreeEnvFiles.self) { worktreeEnvFiles = v }
        if let v = read(Key.homeStartFolder, String.self), v.hasPrefix("/") { homeStartFolder = v }
        if let v = read(Key.worktreeSetupsAllowed, [String].self) {
            worktreeSetupsAllowed = Array(v.filter { $0.count == 64 }.suffix(Self.worktreeSetupsLimit))
        }
        if let v = read(Key.repoOffersOff, [String].self) {
            repoOffersOff = Array(v.filter { $0.hasPrefix("/") }.suffix(Self.repoOffersOffLimit))
        }
        if let v = read(Key.defaultAgent, String.self) { defaultAgent = AgentKind(rawValue: v) }
        if let v = read(Key.newAgentFace, String.self), let face = TabFace(rawValue: v) { newAgentFace = face }
        if let v = read(Key.askNameAndGroup, Bool.self) { askNameAndGroup = v }
        if let v = read(Key.whenYouQuit, WhenYouQuit.self) { whenYouQuit = v }
        if let v = read(Key.askBeforeQuit, Bool.self) { askBeforeQuit = v }
        if let v = read(Key.askBeforeClose, Bool.self) { askBeforeClose = v }
        if let v = read(Key.checkForUpdates, Bool.self) { checkForUpdates = v }
        if let v = read(Key.whatsNewAfterUpdates, Bool.self) { whatsNewAfterUpdates = v }
        if let v = read(Key.agentUpdates, Bool.self) { agentUpdates = v }
        if let v = read(Key.previewReplay, Bool.self) { previewReplay = v }
        if let v = read(Key.previewOpensLinks, Bool.self) { previewOpensLinks = v }
        if let v = read(Key.previewStartSize, String.self), PreviewModel.Zoom(rawValue: v) != nil { previewStartSize = v }
        if let v = read(Key.agentsStartAgents, Bool.self) { agentsStartAgents = v }
        if let v = read(Key.talkMicrophone, InputChoice.self) { talkMicrophone = v }
        if let v = read(Key.talkKey, TalkKey.self) { talkKey = v }
        if let v = read(Key.talkSendWhenStop, Bool.self) { talkSendWhenStop = v }
        #if MISSIONS
        if let v = read(Key.missions, Bool.self) { missions = v }
        if let v = read(Key.missionMode, MissionMode.self) { missionMode = v }
        if let v = read(Key.missionSpend, Int.self) { missionSpend = MissionLimits.spend(v) }
        if let v = read(Key.missionAgents, Int.self) { missionAgents = MissionLimits.agents(v) }
        #endif
        if let v = read(Key.handOffAt, Int.self) { handOffAt = Self.handOffMark(v) }
        if let v = read(Key.theme, ThemeChoice.self) { theme = v }
        if let v = read(Key.colorTheme, LayoutLook.ThemeChoice.self), v.names.allSatisfy(LayoutLook.isThemeName) { colorTheme = v.picked }
        if let v = read(Key.addedThemes, [String].self) { addedThemes = Self.addedThemes(v) }
        if let v = read(Key.tabsPlacement, TabsPlacement.self) { tabsPlacement = v }
        if let v = read(Key.layoutChoice, String.self), PartFiles.isID(v) || PartFiles.isMisnamedLayout(v) { layoutChoice = v }
        if let v = read(Key.terminalFont, String.self) { terminalFont = v }
        if let v = read(Key.terminalFontSize, Double.self) { terminalFontSize = Self.clampedSize(v) }
        if let v = read(Key.chatText, ChatText.self) { chatText = v }
        if let v = read(Key.chatWidth, Double.self) { chatWidth = Self.clampedChatWidth(v) }
        if let v = read(Key.cursorShape, CursorShape.self) { cursorShape = v }
        if let v = read(Key.cursorBlink, Bool.self) { cursorBlink = v }
        if let v = read(Key.notifyNeedsYou, Bool.self) { notifyNeedsYou = v }
        if let v = read(Key.notifyFinished, Bool.self) { notifyFinished = v }
        if let v = read(Key.notifyOnlyWhenAway, Bool.self) { notifyOnlyWhenAway = v }
        if let v = read(Key.notifySound, String.self), !v.isEmpty { notifySound = v }
        if let v = read(Key.dockBadge, Bool.self) { dockBadge = v }
        if let v = read(Key.crashReports, CrashReports.self) { crashReports = v }
        if let v = read(Key.suggestAsYouType, Bool.self) { suggestAsYouType = v }
        if let v = read(Key.suggestChoicesOnTab, Bool.self) { suggestChoicesOnTab = v }
        if let v = read(Key.editorInPane, Bool.self) { editorInPane = v }
        if let v = read(Key.putAwayIdle, IdleAway.self) { putAwayIdle = v }
        if let v = read(Key.putAwayMerged, Bool.self) { putAwayMerged = v }
        if let v = read(Key.keepOpenPR, Bool.self) { keepOpenPR = v }
        if let v = read(Key.atLimit, AtLimit.self) { atLimit = v }
        if let v = read(Key.suggestGreyFrom, GreyTextFrom.self) { suggestGreyFrom = v }
        if let v = read(Key.suggestAcceptKey, KeyCombo.self), SuggestionKeys.canAccept(v) { suggestAcceptKey = v }
        if let stored = read(Key.shortcuts, [String: KeyCombo].self) {
            // Keys stored by what they type on a Hebrew or Russian layout get their names first (`KeyLayout`); one
            // whose name another command already has goes back to its default.
            var v = ShortcutMap.named(stored) { KeyLayout.name(ofKeyTyping: $0, commandHeld: $1) }
            for (id, combo) in v where stored[id] != combo {
                guard let command = ShortcutCommand(rawValue: id) else { continue }
                if case .command = ShortcutMap.clash(combo, except: command, overrides: v) { v[id] = nil }
            }
            // Ids a newer or older version wrote that this one doesn't know are dropped, and so are keys that
            // became reserved after they were saved (an older version let ⌃C be taken from the shell).
            var kept = v.filter { ShortcutCommand(rawValue: $0.key) != nil && ShortcutMap.reserved[$0.value] == nil }
            // A command whose reserved keys were dropped is back on its default; another command that took that default
            // meanwhile goes back to its own, so no two share keys (defaults never clash with each other).
            let restoredDefaults = v.compactMap { id, combo in
                ShortcutMap.reserved[combo] == nil ? nil : ShortcutCommand(rawValue: id)?.defaultCombo
            }
            for combo in restoredDefaults { kept = kept.filter { $0.value != combo } }
            shortcuts = kept
        }
        // Mods' keys from the database: `keys.json`, when it can be read, has the last word.
        if let v = read(Self.modKeysKey, [String: String].self) { otherKeys = v.filter { KeysFile.modCommand($0.key) != nil } }
        if let v = read(Self.modPausedKey, Bool.self) { modSuggestionsPaused = v }
        loadFiles(launching: true)
    }

    // MARK: Config files

    /// Reads the files again (the app calls it when it becomes active, so an edit made in another app shows on
    /// return). The files win over the database's copy, which is brought in step. A missing file is written from the
    /// copy (the first launch with files moves the settings out). One that can't be read leaves the copy in charge
    /// and says so in `configProblem`; a shortcut that can't apply stays in the file and gets a note.
    func reloadFiles() {
        quiet = true
        defer { quiet = false }
        loadFiles(launching: false)
    }

    /// `layout.json` named another layout at launch than the last one Coral read or wrote there (an agent's save, an
    /// edit by hand while Coral wasn't running): that one, nil inside for Coral's own. Taken once, before the first
    /// window, as a switch made elsewhere (`WorkspaceWindowController.open`); any choice made since takes it away.
    /// While Coral runs, every window follows the file itself (`followChoice`). Never for a Debug sample folder, nor
    /// with no record of what the file said before (a first run, a database that didn't open).
    private(set) var switchedWhileClosed: String??

    /// The switch `layout.json` made while Coral wasn't running, given once.
    func takeSwitchWhileClosed() -> String?? {
        defer { switchedWhileClosed = nil }
        return switchedWhileClosed
    }

    private func loadFiles(launching: Bool) {
        guard let folder else { return }
        do {
            try folder.prepare()
            folderUsable = true
        } catch {
            folderUsable = false
            configProblem = "The config folder isn't a private folder of yours, so your shortcuts and layout stay in "
                + "the app."
            return
        }
        var problems: [String] = []
        var stale: [String] = []
        for file in ConfigFolder.File.allCases {
            let data: Data?
            do {
                data = try folder.read(file)
            } catch {
                unreadable.insert(file)
                problems.append(file.rawValue)
                continue
            }
            let known = seen[file]
            seen[file] = .some(data)
            guard let data else {
                writeFile(file)
                continue
            }
            // Bytes Coral has read or written already say nothing new: what stands in the app stands. A file a save
            // couldn't replace (locked, a full disk) is such a file, so reading it again never undoes what the person
            // chose since, the way home least of all. The same file at the next launch is known by its hash.
            if let known, known == data, !unreadable.contains(file) { continue }
            if let overruled = read(Self.overruledKey(file), String.self), overruled == DotfileWriter.sha256(data) {
                stale.append(file.rawValue)
                continue
            }
            switch file {
            case .keys:
                guard var decoded = KeysFile.decode(data) else {
                    unreadable.insert(file)
                    problems.append(file.rawValue)
                    continue
                }
                // "cmd+ל" is the key that types ל: under its name, the same rules apply to it as to any other.
                decoded.keys = ShortcutMap.named(decoded.keys) { KeyLayout.name(ofKeyTyping: $0, commandHeld: $1) }
                let checked = KeysFile.check(decoded)
                unreadable.remove(file)
                shortcuts = checked.contents.keys
                otherKeys = checked.contents.other
                keysFileNotes = checked.notes
                if folder.mirrorsToDatabase {
                    try? database?.setSetting(shortcuts.isEmpty ? nil : shortcuts, for: Key.shortcuts)
                    try? database?.setSetting(modKeys.isEmpty ? nil : modKeys, for: Self.modKeysKey)
                }
            case .layout:
                guard let choice = LayoutFile.decode(data) else {
                    unreadable.insert(file)
                    problems.append(file.rawValue)
                    continue
                }
                unreadable.remove(file)
                switch choice {
                case .own(let placement):
                    tabsPlacement = placement
                    layoutChoice = nil
                // Which of Coral's own two was used last stays as it was: the file names one layout.
                case .named(let name):
                    layoutChoice = name
                }
                if folder.mirrorsToDatabase {
                    // A safe start shows no layout of the folder: the file is measured, and the switch said, at the
                    // next launch that does.
                    if !(launching && SafeStart.isOn) {
                        if launching, let seen = read(Self.layoutSeenKey, String.self), seen != (layoutChoice ?? "") {
                            switchedWhileClosed = .some(seen.isEmpty ? nil : seen)
                        }
                        try? database?.setSetting(layoutChoice ?? "", for: Self.layoutSeenKey)
                    }
                    try? database?.setSetting(tabsPlacement, for: Key.tabsPlacement)
                    try? database?.setSetting(layoutChoice, for: Key.layoutChoice)
                }
            }
        }
        if !problems.isEmpty {
            configProblem = "\(problems.joined(separator: " and ")) couldn't be read, so the last settings that worked stay on. A "
                + "change here keeps your file as .previous."
        } else if !stale.isEmpty {
            configProblem = "\(stale.joined(separator: " and ")) couldn't be saved in the config folder, so what you chose here "
                + "stays on and the file is out of date."
        } else if !unsaved {
            configProblem = nil
        }
    }

    /// Where the database keeps the hash of a config file that a save couldn't replace: the file's own words are
    /// older than what the person chose, and are not read back over it.
    private static func overruledKey(_ file: ConfigFolder.File) -> String { "config.overruled.\(file.rawValue)" }
    /// True while the last save of a config file failed.
    @ObservationIgnored private var unsaved = false

    private func saveFile(_ file: ConfigFolder.File) {
        guard !quiet else { return }
        writeFile(file)
    }

    /// Writes `file` from the settings. Never over bytes Coral hasn't read: a file that changed since it was last read
    /// or written, or that couldn't be read, is kept as `<name>.previous` first.
    private func writeFile(_ file: ConfigFolder.File) {
        guard let folder, folderUsable else { return }
        do {
            let known = seen[file] ?? nil
            var onDisk: Data?
            var readable = true
            do { onDisk = try folder.read(file) } catch { readable = false }
            if !readable || unreadable.contains(file) || (onDisk != nil && onDisk != known) {
                try folder.setAside(file)
            }
            unreadable.remove(file)
            let data = switch file {
            case .keys: KeysFile.encode(.init(keys: shortcuts, other: otherKeys))
            case .layout: LayoutFile.encode(layoutChoice.map { .named($0) } ?? .own(tabsPlacement))
            }
            try folder.write(data, file)
            seen[file] = .some(data)
            if file == .layout, folder.mirrorsToDatabase { try? database?.setSetting(layoutChoice ?? "", for: Self.layoutSeenKey) }
            unsaved = false
            if read(Self.overruledKey(file), String.self) != nil { try? database?.setSetting(String?.none, for: Self.overruledKey(file)) }
            if unreadable.isEmpty { configProblem = nil }
        } catch {
            unsaved = true
            configProblem = "Couldn't save \(file.rawValue) in the config folder."
            // What is on disk is older than what the app holds now: marked, so the next launch doesn't read it back.
            if let old = (try? folder.read(file)) ?? nil { try? database?.setSetting(DotfileWriter.sha256(old), for: Self.overruledKey(file)) }
        }
    }

    private func read<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
        guard let database else { return nil }
        return (try? database.setting(key, as: type)) ?? nil
    }

    private func save<T: Encodable>(_ value: T?, _ key: String) {
        guard !quiet else { return }
        guard let database else {
            lastWriteError = "Couldn't open the settings file, so changes last until you quit."
            return
        }
        do {
            try database.setSetting(value, for: key)
            lastWriteError = nil
        } catch {
            lastWriteError = "Couldn't save that change: \(error.localizedDescription)"
        }
    }

    /// 480...1600; anything that isn't a number goes back to 640.
    nonisolated static func clampedChatWidth(_ width: Double) -> Double {
        guard width.isFinite else { return defaultChatWidth }
        return min(max(width, chatWidths.lowerBound), chatWidths.upperBound)
    }

    /// 9...24; anything that isn't a number goes back to 13.
    nonisolated static func clampedSize(_ size: Double) -> Double {
        guard size.isFinite else { return 13 }
        return min(max(size, fontSizes.lowerBound), fontSizes.upperBound)
    }
}
