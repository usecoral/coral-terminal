import CoralHistory
import Foundation
import Observation
import SwiftUI

/// "Restore agents?" (T4.2, screen 7, Figma `1436:12920`): after the Mac restarted, every tab the restart ended, by
/// project, a checkbox each with About and Last. Restore brings back the checked ones: agents resume their sessions one
/// at a time, Terminals open in their folders when shown. Everything not checked (all of it on Not now) closes into
/// Recently closed, so ⇧⌘T still brings any of it back. One per window, while it is asked.
@MainActor
@Observable
final class RestoreAgents {
    /// A project on the left: its tabs in the offer, in sidebar order.
    struct ProjectRow: Identifiable, Equatable {
        var id: String
        var name: String
        var color: RGB
        var tabs: [String]
    }

    /// A tab on the right.
    struct TabRow: Identifiable, Equatable {
        var id: String
        var title: String
        var kind: AgentKind
        /// "Claude 1", "Terminal".
        var agentName: String
        var status: AgentStatus
        /// When its state began (a done agent's end).
        var since: Date?
        /// Where a Terminal reopens, as shown ("wt/search-p95", "~/code/app").
        var folderShown: String
        var isAgent: Bool { kind != .shell }
    }

    /// Where the keys are: the project list, the tab list, or a button.
    enum Focus: Equatable, Sendable { case projects, tabs }

    let offer: RestoreOffer
    private(set) var projects: [ProjectRow] = []
    private(set) var rows: [String: TabRow] = [:]
    /// Each agent tab's story (T4.4), read off the main thread once the sheet opens.
    private(set) var stories: [String: SessionStory] = [:]
    var checked: Set<String> = []
    var selectedProject: String?
    var focus: Focus = .projects
    /// The tab row with the keyboard ring while the tab list has the keys.
    var focusedTab: String?
    /// Set once answered: the sheet goes.
    private(set) var answered = false

    /// Told when it is answered, to put the sheet away.
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private let starter: TabStarter
    @ObservationIgnored private let guardian: ResumeGuard
    @ObservationIgnored private let memory: RestoreMemory?
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var storiesLoading = false
    /// The paces from cmux's restore: tabs appear at once, starts come one at a time.
    @ObservationIgnored var gapAfterAgent: Duration = .milliseconds(750)
    @ObservationIgnored var gapAfterSkip: Duration = .milliseconds(125)

    init(offer: RestoreOffer, starter: TabStarter, guardian: ResumeGuard = ResumeGuard(), memory: RestoreMemory?) {
        self.offer = offer
        self.starter = starter
        self.guardian = guardian
        self.memory = memory
        let model = starter.actions.workspace
        let offered = Set(offer.tabs)
        for project in model.projects {
            let tabs = offer.tabs.filter { id in model.tabs.contains { $0.id == id && $0.projectID == project.id } }
            guard !tabs.isEmpty else { continue }
            projects.append(ProjectRow(id: project.id, name: project.name, color: project.color, tabs: tabs))
        }
        for tab in model.tabs where offered.contains(tab.id) {
            let launch = model.launches[tab.id]
            let folder = launch?.workingFolder ?? starter.surfaces.folder(for: tab.id) ?? ""
            let project = model.projects.first { $0.id == tab.projectID }
            rows[tab.id] = TabRow(id: tab.id, title: tab.title, kind: tab.kind, agentName: tab.agentName,
                                  status: tab.status, since: tab.since,
                                  folderShown: Self.shownFolder(folder, project: project?.folder, name: project?.name,
                                                                branch: tab.branch))
        }
        checked = Set(rows.keys)
        selectedProject = projects.first?.id
        focusedTab = projects.first?.tabs.first
    }

    // MARK: Words

    var tabCount: Int { projects.reduce(0) { $0 + $1.tabs.count } }

    /// "Your Mac restarted at 9:12. 8 tabs in 4 projects."
    func subtitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        Self.subtitle(restartAt: offer.restartAt, tabs: tabCount, projects: projects.count, now: now, calendar: calendar)
    }

    static func subtitle(restartAt: Date, tabs: Int, projects: Int, now: Date, calendar: Calendar = .current) -> String {
        let time = restartAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar,
                                                        timeZone: calendar.timeZone))
        let when = calendar.isDate(restartAt, inSameDayAs: now) ? "at \(time)" : StoryWords.when(restartAt, now: now,
                                                                                                   calendar: calendar)
        let tabWord = tabs == 1 ? "1 tab" : "\(tabs) tabs"
        let projectWord = projects == 1 ? "1 project" : "\(projects) projects"
        return "Your Mac restarted \(when). \(tabWord) in \(projectWord)."
    }

    /// "Restore 6 tabs", "Restore 1 tab"; "Restore" with none checked.
    var restoreTitle: String {
        let n = checked.count
        return n == 0 ? "Restore" : n == 1 ? "Restore 1 tab" : "Restore \(n) tabs"
    }

    /// The project row's right side: "2 tabs ✓" all checked, "3 of 4 ✓" some, "1 tab · skip" none.
    func countLabel(_ project: ProjectRow) -> String {
        Self.countLabel(total: project.tabs.count, checked: project.tabs.filter(checked.contains).count)
    }

    static func countLabel(total: Int, checked: Int) -> String {
        let tabs = total == 1 ? "1 tab" : "\(total) tabs"
        if checked == 0 { return "\(tabs) · skip" }
        return checked == total ? tabs : "\(checked) of \(total)"
    }

    /// The project row's second line, from its most pressing agent: "Claude 1 was waiting for you", "Codex 3 was done",
    /// "Claude 2 was working"; with no agent, "Terminal · sync worker".
    func projectLine(_ project: ProjectRow) -> String {
        Self.projectLine(project.tabs.compactMap { rows[$0] })
    }

    static func projectLine(_ tabs: [TabRow]) -> String {
        let agents = tabs.filter(\.isAgent).sorted { $0.status.rank < $1.status.rank }
        guard let top = agents.first else {
            guard let first = tabs.first else { return "" }
            return "\(PreviewPolicy.agentWord(first.agentName)) · \(first.title)"
        }
        return switch top.status {
        case .needsYou: "\(PreviewPolicy.agentWord(top.agentName)) was waiting for you"
        case .working: "\(PreviewPolicy.agentWord(top.agentName)) was working"
        case .done: "\(PreviewPolicy.agentWord(top.agentName)) was done"
        case .idle: "\(PreviewPolicy.agentWord(top.agentName)) · \(top.title)"
        }
    }

    /// The project's top state, for its dot; nil with no agent at work, waiting or done.
    func projectStatus(_ project: ProjectRow) -> AgentStatus? {
        project.tabs.compactMap { rows[$0] }.filter(\.isAgent).map(\.status).filter { $0 != .idle }
            .min { $0.rank < $1.rank }
    }

    /// The tab row's second line. "About: make /search answer under 200 ms. Last: asked to run rm -rf src/, still
    /// waiting for you." A Terminal: "Last: reopens in wt/search-p95."
    func detail(_ row: TabRow) -> String {
        Self.detail(row, story: stories[row.id], cutAt: offer.cutAt)
    }

    static func detail(_ row: TabRow, story: SessionStory?, cutAt: Date) -> String {
        guard row.isAgent else { return "Last: reopens in \(row.folderShown)." }
        var parts: [String] = []
        if let about = story?.about {
            parts.append("About: \(StoryWords.trimmedEnd(StoryWords.lowercasedLead(about))).")
        }
        if let last = StoryWords.restoreLast(story, status: row.status, endedAt: row.status == .done ? row.since : nil,
                                             restartAt: cutAt) {
            parts.append("Last: \(last)")
        }
        return parts.isEmpty ? "Nothing said yet." : parts.joined(separator: " ")
    }

    /// Where a Terminal reopens, short: the project's name for its own folder ("core-api"), a folder inside it from
    /// there ("core-api/server"), a worktree of Coral's by its branch ("wt/search-p95"), anything else as a path.
    static func shownFolder(_ path: String, project: String? = nil, name: String? = nil, branch: String = "") -> String {
        guard !path.isEmpty else { return "its folder" }
        if path.contains("/.coral/worktrees/"), !branch.isEmpty { return branch }
        if let project, let name {
            if path == project { return name }
            let root = project.hasSuffix("/") ? project : project + "/"
            if path.hasPrefix(root) { return name + "/" + path.dropFirst(root.count) }
        }
        return Project.shownPath(path)
    }

    // MARK: Stories

    /// Reads each agent tab's About and Last off the main thread, one file at a time; once, however often the sheet
    /// shows again.
    func loadStories(files: SessionFiles = SessionFiles()) {
        guard !storiesLoading else { return }
        storiesLoading = true
        let model = starter.actions.workspace
        let targets: [(String, AgentKind, String, String?)] = offer.tabs.compactMap { id in
            guard let launch = model.launches[id], launch.kind != .shell, let session = launch.resumes else { return nil }
            return (id, launch.kind, session, launch.workingFolder)
        }
        guard !targets.isEmpty else { return }
        Task { [weak self] in
            for (tab, kind, session, folder) in targets {
                let story = await Task.detached(priority: .userInitiated) { () -> SessionStory? in
                    let lookup = LiveLookup(files: files, kind: kind, id: session, folder: folder, allKinds: true)
                    guard let url = lookup.find() else { return nil }
                    return SessionStory.read(transcriptAt: url.path)
                }.value
                guard let self, !self.answered else { return }
                if let story {
                    withAnimation(Motion.standard) { self.stories[tab] = story }
                }
            }
        }
    }

    // MARK: Choosing

    func toggle(_ tab: String) {
        withAnimation(Motion.hover) {
            if checked.contains(tab) { checked.remove(tab) } else { checked.insert(tab) }
        }
    }

    /// A project's checkbox: all its tabs on, or all off when they all are.
    func toggleProject(_ id: String) {
        guard let project = projects.first(where: { $0.id == id }) else { return }
        let all = project.tabs.allSatisfy(checked.contains)
        withAnimation(Motion.hover) {
            if all { checked.subtract(project.tabs) } else { checked.formUnion(project.tabs) }
        }
    }

    func select(_ project: String) {
        guard projects.contains(where: { $0.id == project }) else { return }
        withAnimation(Motion.standard) {
            selectedProject = project
            focusedTab = projects.first { $0.id == project }?.tabs.first
        }
    }

    /// ↑ ↓: the next project, or the next tab in the selected one.
    func move(_ step: Int) {
        switch focus {
        case .projects:
            guard let i = projects.firstIndex(where: { $0.id == selectedProject }) else { return }
            let next = min(max(i + step, 0), projects.count - 1)
            select(projects[next].id)
        case .tabs:
            guard let tabs = projects.first(where: { $0.id == selectedProject })?.tabs,
                  let i = focusedTab.flatMap(tabs.firstIndex(of:)) else { return }
            withAnimation(Motion.hover) { focusedTab = tabs[min(max(i + step, 0), tabs.count - 1)] }
        }
    }

    /// Tab: between the project list and its tabs. ← → go to the one on that side.
    func switchFocus() {
        withAnimation(Motion.hover) { focus = focus == .projects ? .tabs : .projects }
    }

    func focus(_ side: Focus) {
        withAnimation(Motion.hover) { focus = side }
    }

    /// Space: the focused project's or tab's checkbox.
    func toggleFocused() {
        switch focus {
        case .projects: if let selectedProject { toggleProject(selectedProject) }
        case .tabs: if let focusedTab { toggle(focusedTab) }
        }
    }

    // MARK: Answering

    /// Restore (↵): what isn't checked closes into Recently closed; the checked agents resume one at a time.
    func restore() {
        guard !answered, !checked.isEmpty else { return }
        finish()
        let order = offer.tabs.filter { rows[$0] != nil }
        starter.closeRestored(order.filter { !checked.contains($0) })
        queue = order.filter { checked.contains($0) && rows[$0]?.isAgent == true }
        keepQueue()
        guard !queue.isEmpty else { return }
        running = Task { [weak self] in await self?.run() }
    }

    /// The agents still waiting their turn stay offered, so a quit in the middle asks about them again next launch.
    private func keepQueue() {
        memory?.setPending(queue.isEmpty ? nil : RestoreOffer(restartAt: offer.restartAt, downAt: offer.downAt,
                                                              tabs: queue))
    }

    /// Not now (Esc): nothing comes back; every tab goes to Recently closed, where ⇧⌘T finds it.
    func notNow() {
        guard !answered else { return }
        finish()
        memory?.setPending(nil)
        let order = offer.tabs.filter { rows[$0] != nil }
        starter.closeRestored(order)
        starter.actions.showToast(Toast(text: "Kept in Recently closed · ⇧⌘T brings a tab back"))
    }

    /// The window is closing: a tab still in the queue stays as it is (it's offered again next launch).
    func stop() {
        running?.cancel()
    }

    private func finish() {
        answered = true
        onFinish?()
    }

    private func run() async {
        guardian.sweepClaims()
        while !queue.isEmpty, !Task.isCancelled {
            // The tab the person is on goes first (cmux: typing in a tab skips its wait), so its agent comes back
            // before they start typing into the plain shell it shows meanwhile.
            if let open = starter.actions.workspace.selectedTabID, let i = queue.firstIndex(of: open), i > 0 {
                queue.insert(queue.remove(at: i), at: 0)
            }
            let tab = queue.removeFirst()
            guard let launch = starter.actions.workspace.launches[tab], launch.state == .awaitingRestore else { continue }
            let started = await resume(tab, launch: launch)
            keepQueue()
            guard !queue.isEmpty else { break }
            let gap = started ? gapAfterAgent : gapAfterSkip
            try? await Task.sleep(for: gap)
        }
    }

    /// One tab's turn: the session must not be running (here or anywhere), and this start must hold its claim.
    private func resume(_ tab: String, launch: TabLaunch) async -> Bool {
        let model = starter.actions.workspace
        guard let session = StartCommand.resumable(launch.resumes) else {
            return await starter.resumeRestored(tab, check: .free)
        }
        if let other = model.tabs.first(where: { $0.id != tab && model.launches[$0.id]?.kind == launch.kind
                && model.launches[$0.id]?.state != .awaitingRestore
                && (model.launches[$0.id]?.sessionID == session || model.launches[$0.id]?.resumes == session) }) {
            starter.skipRestored(tab, why: "Its session is open in \(other.title), so it didn't resume here.")
            return false
        }
        let guardian = guardian
        let kind = launch.kind
        let check = await Task.detached(priority: .userInitiated) { await guardian.check(kind: kind, id: session) }.value
        // A claim Coral can't write (a folder in the way) doesn't stop the resume: the running check already passed.
        if check == .free, guardian.claim(kind: kind, id: session) == .heldElsewhere {
            starter.skipRestored(tab, why: "Its session is starting in another window, so it didn't resume here.")
            return false
        }
        return await starter.resumeRestored(tab, check: check)
    }
}
