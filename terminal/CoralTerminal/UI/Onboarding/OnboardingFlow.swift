import AppKit
import Observation
import SwiftUI

/// The first run (Figma "Coral Terminal · First run", sections 2 to 4): the intro animation, then six steps over the
/// whole window, each doing real setup. Welcome → Your agent → Projects → How agents talk to you → See which agent
/// needs you → You're set. A step that has nothing to ask is left out: Your agent when only one agent is on this Mac,
/// See which agent needs you when Coral's hooks are on already (or can't be). Return always continues, Esc skips the
/// step, ← goes back.
///
/// Choices land as they're made: Default agent and Open new agents in when their step continues, the hooks when Turn
/// on is pressed. The ticked folders become projects on the last step, so the window behind opens on them.
@MainActor @Observable
final class OnboardingFlow {
    enum Step: Int, CaseIterable, Sendable {
        case welcome, agent, projects, face, status, ready
    }

    /// What the flow does to the window it covers (the controller gives them).
    struct Effects {
        /// The ticked folders, in list order: they become projects, the first opens with a Terminal.
        var addProjects: @MainActor ([String]) -> Void = { _ in }
        /// Coral's agent hooks on (T3.5); false when they couldn't be.
        var turnOnHooks: @MainActor () -> Bool = { false }
        /// Open another folder…: the folder picked, if any.
        var chooseFolder: @MainActor (@escaping @MainActor (String) -> Void) -> Void = { _ in }
        /// The layer is gone: the window takes the keys again.
        var finished: @MainActor () -> Void = {}
    }

    /// Set once the flow ends, on its last step or when a person already had projects: it never comes back by itself.
    static let doneKey = "CoralTerminalOnboarded"
    /// How many of the newest folders start ticked (as the empty state did).
    static let preticked = 3
    /// How long the finish fade takes before the layer goes.
    static let leaveDuration = 0.45

    private(set) var step: Step = .welcome
    /// The way the last move went, for the steps' slide.
    private(set) var forward = true
    /// The intro animation is playing (section 2): no footer, any key or click ends it.
    private(set) var introPlaying: Bool
    /// Welcome's icon rises out of the intro's: only right after it.
    private(set) var cameFromIntro = false
    /// The layer is fading out.
    private(set) var leaving = false

    /// "Lior", from the Mac account's full name; nil leaves the greeting out.
    let name: String?
    let catalog: AgentCatalog
    let settings: TerminalSettings
    let sample: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var effects = Effects()

    // Your agent
    /// The agent picked; nil follows the one Coral would start (`suggestedAgent`).
    private(set) var pickedAgent: AgentKind?
    /// Models picked from the preview's chip, per agent; a pick's nil model is Default. Saved on Continue as the
    /// agent's last model, so ⌘N opens on it.
    private(set) var pickedModels: [AgentKind: LastStarts.Pick] = [:]
    @ObservationIgnored private let lastStarts: LastStarts
    // Projects
    /// Nil while the history is read.
    private(set) var folders: [AgentFolder]?
    private(set) var ticked: Set<String> = []
    private(set) var folderHighlight: String?
    // How agents talk to you
    private(set) var face: TabFace
    // See which agent needs you
    /// Whether the step shows: Coral's hooks were off and could be turned on when the flow began.
    let asksHooks: Bool
    private(set) var hooksOn = false
    /// Opened again from Help: nothing starts ticked.
    let replay: Bool
    /// Folders that are projects already: never listed.
    @ObservationIgnored private let existing: Set<String>
    /// The history was read (or given).
    @ObservationIgnored private var scanned = false

    init(catalog: AgentCatalog = .shared, settings: TerminalSettings = .shared, sample: Bool = false,
         intro: Bool = true, name: String? = OnboardingFlow.firstName(),
         asksHooks: Bool = !AgentHooks.default.isOn && AgentHooks.default.isAvailable,
         folders: [AgentFolder]? = nil, defaults: UserDefaults = .standard, replay: Bool = false,
         existing: Set<String> = [], lastStarts: LastStarts = .shared) {
        self.replay = replay
        self.lastStarts = lastStarts
        self.existing = existing
        self.catalog = catalog
        self.defaults = defaults
        self.settings = settings
        self.sample = sample
        self.name = name
        self.asksHooks = asksHooks
        introPlaying = intro
        face = settings.newAgentFace
        if let folders { take(folders) }
    }

    // MARK: First run

    /// The flow opens on a window with no project yet, once.
    static func shouldStart(hasProjects: Bool, defaults: UserDefaults = .standard) -> Bool {
        !hasProjects && !defaults.bool(forKey: doneKey)
    }

    /// The first word of the account's full name ("Lior Yair" → "Lior"). Nil when it's empty or only the login
    /// name, which reads as a username, not a name.
    nonisolated static func firstName(full: String = NSFullUserName(), login: String = NSUserName()) -> String? {
        let full = full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = full.split(whereSeparator: \.isWhitespace).first.map(String.init), !first.isEmpty else {
            return nil
        }
        if full.caseInsensitiveCompare(login) == .orderedSame || first.caseInsensitiveCompare(login) == .orderedSame {
            return nil
        }
        return first
    }

    // MARK: Steps

    /// The steps that show, in order.
    var steps: [Step] {
        Step.allCases.filter { step in
            switch step {
            case .agent: !(catalog.hasLoaded && catalog.installed.count == 1)
            case .status: asksHooks
            default: true
            }
        }
    }

    /// Where the step stands among those that show. A step that stopped showing while it was open (the agents were
    /// read and only one is here) counts where it would sit, so the flow never sticks on it.
    var stepIndex: Int {
        let all = steps
        return all.firstIndex(of: step) ?? max(all.lastIndex { $0.rawValue < step.rawValue } ?? 0, 0)
    }

    /// Starts on `step` (Debug captures), with no intro.
    func jump(to step: Step) {
        introPlaying = false
        self.step = steps.contains(step) ? step : .welcome
    }

    func endIntro() {
        guard introPlaying else { return }
        cameFromIntro = true
        introPlaying = false
    }

    /// Return: the step's own button.
    func primary() {
        guard !introPlaying, !leaving else { return endIntro() }
        switch step {
        case .welcome, .projects:
            break
        case .agent:
            if let agent, catalog.installed(agent) != nil {
                settings.defaultAgent = agent
                if let pick = pickedModels[agent] { lastStarts.record(kind: agent, model: pick.model, projectFolder: nil) }
            }
        case .face:
            settings.newAgentFace = face
        case .status:
            hooksOn = effects.turnOnHooks()
        case .ready:
            return finish()
        }
        move(1)
    }

    /// Esc: past the step without its change. The intro ends instead while it plays; Welcome and the last step
    /// have nothing to skip.
    func skip() {
        guard !introPlaying else { return endIntro() }
        guard !leaving, step != .welcome, step != .ready else { return }
        // Skipping Projects adds none of them.
        if step == .projects { ticked = [] }
        move(1)
    }

    /// ←: the step before.
    func back() {
        guard !introPlaying, !leaving else { return }
        move(-1)
    }

    private func move(_ by: Int) {
        let all = steps
        let target: Step?
        if let at = all.firstIndex(of: step) {
            target = all.indices.contains(at + by) ? all[at + by] : nil
        } else {
            // The open step dropped out of the list: the next or previous one that shows.
            target = by > 0 ? all.first { $0.rawValue > step.rawValue } : all.last { $0.rawValue < step.rawValue }
        }
        guard let target else { return }
        forward = by > 0
        cameFromIntro = false
        step = target
        announce()
    }

    /// The projects go in under the fading layer, then it goes.
    func finish() {
        guard !leaving else { return }
        defaults.set(true, forKey: Self.doneKey)
        if !sample { effects.addProjects(pickedFolders) }
        leaving = true
        let finished = effects.finished
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveDuration) { finished() }
    }

    // MARK: Your agent

    /// The one Coral would start now: Default agent while it's on this Mac, else the first one found.
    var suggestedAgent: AgentKind? {
        if let chosen = settings.defaultAgent, catalog.installed(chosen) != nil { return chosen }
        return catalog.installed.first?.kind
    }

    var agent: AgentKind? { pickedAgent ?? suggestedAgent }

    func pick(_ kind: AgentKind) {
        guard catalog.installed(kind) != nil else { return }
        pickedAgent = kind
    }

    /// The model the agent starts on: the one picked here, else its last one anywhere; nil is Default.
    func model(for kind: AgentKind) -> String? {
        if let pick = pickedModels[kind] { return pick.model }
        return lastStarts.pick(kind: kind, projectFolder: nil)?.model
    }

    /// nil picks Default.
    func pickModel(_ id: String?, for kind: AgentKind) {
        pickedModels[kind] = LastStarts.Pick(model: id)
    }

    /// ↑↓ over the agents on this Mac.
    private func moveAgent(_ by: Int) {
        let found = catalog.installed.map(\.kind)
        guard !found.isEmpty else { return }
        let at = agent.flatMap { found.firstIndex(of: $0) } ?? 0
        pickedAgent = found[min(max(at + by, 0), found.count - 1)]
    }

    // MARK: Projects

    /// Newest first, leaving out folders that are projects already; the newest three start ticked, unless the
    /// flow was opened again from Help (`replay`), where nothing is added unless ticked. Folders picked with Open
    /// another folder… before the list came stay on top, ticked.
    func take(_ found: [AgentFolder]) {
        let picked = (folders ?? []).filter { ticked.contains($0.path) }
        let fresh = found.filter { folder in !existing.contains(folder.path) && !picked.contains { $0.path == folder.path } }
        folders = picked + fresh
        ticked = Set(picked.map(\.path)).union(replay ? [] : fresh.prefix(Self.preticked).map(\.path))
        folderHighlight = folders?.first?.path
        scanned = true
    }

    /// Reads the folders the person's agents worked in (or the sample's), once.
    func loadFolders() async {
        guard !scanned else { return }
        if sample { return take(Self.sampleFolders) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let found = await Task.detached(priority: .userInitiated) { AgentFolders.scan(home: home) }.value
        if !scanned { take(found) }
    }

    var pickedFolders: [String] {
        (folders ?? []).map(\.path).filter { ticked.contains($0) }
    }

    func toggle(_ path: String) {
        folderHighlight = path
        if ticked.contains(path) { ticked.remove(path) } else { ticked.insert(path) }
    }

    /// Open another folder…: it joins the top of the list, ticked.
    func chooseFolder() {
        effects.chooseFolder { [weak self] path in
            guard let self else { return }
            var list = folders ?? []
            list.removeAll { $0.path == path }
            list.insert(AgentFolder(path: path, agent: .shell, lastUsed: Date()), at: 0)
            folders = list
            ticked.insert(path)
            folderHighlight = path
        }
    }

    private func moveFolder(_ by: Int) {
        guard let paths = folders?.map(\.path), !paths.isEmpty else { return }
        let at = folderHighlight.flatMap { paths.firstIndex(of: $0) } ?? 0
        folderHighlight = paths[min(max(at + by, 0), paths.count - 1)]
    }

    // MARK: How agents talk to you

    func pick(_ face: TabFace) {
        self.face = face
    }

    // MARK: Keys

    /// The window's keys while the layer shows. Everything is taken except the app's own (⌘Q, ⌘H, ⌘M, ⌘,), so
    /// nothing reaches the terminal under it.
    /// A held key's repeats are taken and do nothing: one long Return must never run through the steps and press
    /// Turn on for the hooks unseen.
    func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, key: String, isRepeat: Bool = false) -> Bool {
        let mods = modifiers.intersection([.command, .control, .option, .shift])
        if mods == .command, ["q", "h", "m", ","].contains(key) { return false }
        if isRepeat, ![125, 126].contains(keyCode) { return true }
        if introPlaying {
            endIntro()
            return true
        }
        // ⇧⌘O, as the button's keycap says.
        if step == .projects, mods == [.command, .shift], key.lowercased() == "o" {
            chooseFolder()
            return true
        }
        guard mods.isEmpty || mods == .shift else { return true }
        switch keyCode {
        case 36, 76: primary()
        case 53: skip()
        case 123: back()
        case 125, 126:
            let by = keyCode == 125 ? 1 : -1
            switch step {
            case .agent: moveAgent(by)
            case .projects: moveFolder(by)
            case .face: pick(by > 0 ? .terminal : .chat)
            default: break
            }
        case 49:
            if step == .projects, let folderHighlight { toggle(folderHighlight) }
        case 14 where mods.isEmpty && step == .face:
            // E, as ⌘E flips a tab: the demo's switch.
            pick(face == .chat ? .terminal : .chat)
        default:
            break
        }
        return true
    }

    // MARK: VoiceOver

    static func title(_ step: Step) -> String {
        switch step {
        case .welcome: "Welcome to Coral Terminal"
        case .agent: "Which agent do you run?"
        case .projects: "Start where your agents already work"
        case .face: "How should agents talk to you?"
        case .status: "See which agent needs you"
        case .ready: "You\u{2019}re set."
        }
    }

    private func announce() {
        let words = "\(Self.title(step)). Step \(stepIndex + 1) of \(steps.count)."
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Sample

    nonisolated static let sampleFolders: [AgentFolder] = {
        let now = Date()
        let home = NSHomeDirectory()
        return [
            AgentFolder(path: home + "/code/core-api", agent: .claudeCode, lastUsed: now.addingTimeInterval(-2 * 3600)),
            AgentFolder(path: home + "/code/web-app", agent: .codex, lastUsed: now.addingTimeInterval(-26 * 3600)),
            AgentFolder(path: home + "/code/data-pipeline", agent: .claudeCode, lastUsed: now.addingTimeInterval(-3 * 86400)),
            AgentFolder(path: home + "/code/support-tools", agent: .codex, lastUsed: now.addingTimeInterval(-8 * 86400)),
            AgentFolder(path: home + "/dotfiles", agent: .claudeCode, lastUsed: now.addingTimeInterval(-15 * 86400)),
        ]
    }()
}
