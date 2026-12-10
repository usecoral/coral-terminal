import AppKit
import CoralParts
import SwiftUI
import UniformTypeIdentifiers

/// The start card: type the task, pick the agent, the model and a worktree, and ↵ starts it. The agents and
/// models are the ones on this Mac (`AgentCatalog`); the agent and model chips open on the last ones started
/// (`LastStarts`). In a real project ↵ starts the agent in the folder (or a new worktree) through the starter
/// (T2.4); in a sample project the new tab is sample data. Inline on an empty Overview it starts the tab loose
/// (not filed), at the top of the loose tabs; `floating` (the ⌘N composer, B1) adds a Group chip before the
/// agent chip (on No group for ⌘N and New agent) and files it there.
struct StartCard: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    let starter: TabStarter
    let project: Project
    /// The ⌘N composer's card: the Group chip, the composer's focus and its fade on ↵.
    var floating = false

    @State private var task = ""
    /// The agent picked from the menu; nil until one is, then the default one shows.
    @State private var chosenKind: AgentKind?
    /// The model id picked; nil is Default. Only read once `modelChosen`: before that the agent's last one shows.
    @State private var modelID: String?
    @State private var modelChosen = false
    @State private var newWorktree = false
    @State private var launching = false
    /// Where the card is in the window, for its copy's flight into the sidebar.
    @State private var cardFrame: CGRect = .zero
    /// A real start is under way: a second ↵ waits for it.
    @State private var busy = false
    /// K10: a mod's fill arms Start 0.8 s after the card shows in the key window (`StartArming`).
    @State private var arming = StartArming()
    /// The arming fill's sweep, 0 to 1; and whether Start reads as ready (also what VoiceOver hears).
    @State private var armProgress: Double = 0
    @State private var armedShown = false
    /// When the pointer last went down on Start: a click counts only when its press came after it armed.
    @State private var pressedAt: Date?
    @State private var pressing = false
    /// What was pasted (⌘V), dropped or attached: chips above the task, handed to the agent on Start.
    @State private var files: [StartFile] = []
    /// A drag of files is over the card.
    @State private var dropping = false
    /// The folder name pictures pasted on this card are kept under until Start copies them into the tab.
    @State private var draftKey = "start-" + UUID().uuidString.lowercased()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    private var catalog: AgentCatalog { starter.catalog }
    /// K10: the start a mod asked for that fills this composer, if any.
    private var offer: ModStartOffer? { floating ? ui.composerOffer : nil }
    private var isReal: Bool { project.folder != nil }

    /// The picked agent while it is still on this Mac; else the one started last, else the first one on this
    /// Mac, else a Terminal (a sample project with no catalog yet: Claude Code).
    private var kind: AgentKind {
        if let chosenKind, chosenKind == .shell || catalog.installed(chosenKind) != nil { return chosenKind }
        if let preferred = starter.defaultKind() { return preferred }
        // Before the first look Claude Code stands in (a start waits for the look); after it, a Mac with no
        // agents starts a Terminal.
        return isReal && catalog.hasLoaded ? .shell : .claudeCode
    }

    private var modelList: ModelList? { kind == .shell || kind == .copilot ? nil : catalog.models[kind] }

    /// The model picked, else the agent's last one here, else its last anywhere; nil is Default.
    private var pickedModelID: String? { modelChosen ? modelID : starter.defaultModel(for: kind, in: project) }

    /// The chosen model, while the list still has it.
    private var modelOption: ModelOption? {
        pickedModelID.flatMap { id in modelList?.options.first { $0.id == id } }
    }

    /// The model id the start passes (`startModel`).
    private var startModelID: String? { Self.startModel(picked: pickedModelID, list: modelList) }

    /// The chosen model's name; its id while the agent's list isn't read; Default for a pick the list no
    /// longer has.
    private var modelLabel: String { modelOption?.name ?? startModelID ?? "Default" }

    /// The model id a start passes: the pick while the agent's list has it, nil (Default) when the list no longer
    /// does. With no list (not read yet, or an agent without one) the pick goes through as it is, so a remembered
    /// model never turns into Default just because its list is missing.
    static func startModel(picked: String?, list: ModelList?) -> String? {
        guard let list else { return picked }
        return picked.flatMap { id in list.options.first { $0.id == id }?.id }
    }

    /// Off in a folder that isn't a git folder.
    private var worktreeAllowed: Bool { starter.isGitFolder(project) != false }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                if let offer { offerLines(offer) }
                if !files.isEmpty {
                    StartFileChips(files: files, remove: removeFile)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                }
                taskBox
            }
            .animation(reduceMotion ? Motion.hover : Motion.standard, value: files.map(\.id))
            chips
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .contentShape(.rect)
        .onTapGesture { if floating { ui.focusComposerCard() } else { ui.showHome(focus: true) } }
        .floatingCard(cornerRadius: 18, hairline: Theme.startHairline, shadow: Theme.startShadow, shadowRadius: 20,
                      shadowY: 16)
        // A drag of files anywhere on the card: a coral edge while it's over, chips when it lands.
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Theme.coral, lineWidth: 1.5)
                .opacity(dropping ? 1 : 0)
                .allowsHitTesting(false)
                .animation(Motion.hover, value: dropping)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard acceptsFiles else { return false }
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.fileURL(from: provider) { urls.append(url) }
                }
                _ = addFiles(urls)
            }
            return true
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
        // On ↵ a copy takes the card's place and flies into the new row (`LaunchFlight`): the card only fades,
        // so its chips go while the task stays.
        .opacity(launching ? 0 : 1)
        // The composer's task box takes the keyboard once it is in its window.
        .onAppear {
            takePreset()
            takeOffer()
            guard floating else { return }
            DispatchQueue.main.async { ui.focusComposerCard() }
        }
        // A request turned into a new agent's task (P3.3) lands here as its text, whether the card was showing or not.
        .onChange(of: ui.composerPreset) { takePreset() }
        // A mod's fill arms only while the card is in the key window, and starts over when it leaves it.
        .onChange(of: activeState) { _, state in if offer != nil { keyWindow(state == .key) } }
        // The lists are read again when the card shows (at most every 10 minutes), and the folder's git state.
        .task(id: project.id) {
            catalog.refresh()
            starter.refreshGit(project)
        }
    }

    // MARK: A mod's fill (K10b.1, K10b.2)

    /// "mod" in Coral's violet, "From mod “Kanban” · 12 lines", and on its first start the line that is the yes.
    private func offerLines(_ offer: ModStartOffer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.yoursText).frame(width: 8, height: 8)
                    Text("mod")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.yoursText)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.yoursPill, in: .rect(cornerRadius: 5))
                Text(offer.sourceLine)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(offer.sourceLine)
            if offer.firstUse {
                Text(offer.firstUseLine)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }

    /// The mod's fill, once, as the card shows: the person may change any of it before Start.
    private func takeOffer() {
        guard let offer else { return }
        task = offer.task
        if let kind = offer.kind { chosenKind = kind }
        modelID = offer.model
        modelChosen = offer.model != nil
        newWorktree = offer.worktree
        keyWindow(activeState == .key)
    }

    /// The card is in the key window, or left it: the 0.8 s wait starts, or starts over.
    private func keyWindow(_ isKey: Bool) {
        arming.keyWindow(isKey, at: Date())
        rearm()
    }

    /// The fill sweeps once, linear, over the wait; with Reduce Motion there is no sweep and Start brightens when it
    /// is ready.
    private func rearm() {
        armedShown = false
        armProgress = 0
        guard let since = arming.since else { return }
        let wait = max(0, StartArming.delay - Date().timeIntervalSince(since))
        if !reduceMotion { withAnimation(.linear(duration: wait)) { armProgress = 1 } }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            guard arming.since == since else { return }
            armProgress = 1
            withAnimation(Motion.hover) { armedShown = true }
        }
    }

    // MARK: Pieces

    private var taskBox: some View {
        ZStack(alignment: .topLeading) {
            if task.isEmpty {
                Text("Describe a task. Coral starts the agent, files the tab and names it.")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            ComposerField(text: $task,
                          focusRequest: floating ? ui.composerCardFocusRequest : ui.homeFocusRequest,
                          onReturn: start, onImage: pasteImage, onFiles: addFiles,
                          onBackspaceAtStart: removeLastFile)
        }
        .animation(Motion.hover, value: task.isEmpty)
    }

    private var chips: some View {
        HStack(spacing: 6) {
            if acceptsFiles {
                AttachButton(action: pickFiles)
                    .transition(.opacity)
            }
            if floating { groupChip }
            agentMenu
            if kind != .shell {
                modelMenu
                    .transition(.opacity)
            }
            worktreeChip
            Spacer(minLength: 8)
            Text("↵ start")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
                .accessibilityHidden(true)
            if offer != nil {
                ArmingSendButton(size: 32, progress: armProgress, ready: armedShown, action: start)
                    .simultaneousGesture(DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !pressing else { return }
                            pressing = true
                            pressedAt = Date()
                        }
                        .onEnded { _ in pressing = false })
            } else {
                SendButton(size: 32, help: "Start the agent", action: start)
                    .accessibilityLabel("Start the agent")
            }
        }
        .animation(Motion.standard, value: kind)
    }

    private func takePreset() {
        guard ui.composerPreset != nil else { return }
        // Asked while a view draws: the change lands just after, never during the update.
        DispatchQueue.main.async { if let text = ui.takeComposerPreset() { task = text } }
    }

    // MARK: Files

    /// A Terminal takes no files: there a pasted file is its path as text, as ever.
    private var acceptsFiles: Bool { kind != .shell }

    /// ⌘V with a picture alone on the clipboard (a screenshot): kept in the card's folder, a chip until Start.
    private func pasteImage(_ data: Data) {
        guard acceptsFiles, files.count < StartFiles.limit else { return }
        let (store, key) = (ui.images, draftKey)
        Task { @MainActor in
            let saved: PastedImage?
            if PastedImageStore.isPNG(data) {
                saved = try? store.save(data, tab: key)
            } else {
                saved = try? await store.saveConverted(data, tab: key)
            }
            guard let saved else {
                actions.showToast(Toast(text: "Couldn't add the image"))
                return
            }
            store.waiting.insert(saved.id)
            files.append(StartFile(file: saved.file, pasted: saved))
            ui.announce("Image added")
        }
    }

    /// Files pasted, dropped or picked: each once, up to `StartFiles.limit`. False in a Terminal (the text view
    /// then pastes the path as text).
    private func addFiles(_ urls: [URL]) -> Bool {
        guard acceptsFiles else { return false }
        let have = Set(files.map(\.file.standardizedFileURL))
        var added = 0
        for url in urls where url.isFileURL && !have.contains(url.standardizedFileURL) {
            guard files.count < StartFiles.limit else {
                actions.showToast(Toast(text: "Up to \(StartFiles.limit) files"))
                break
            }
            files.append(StartFile(file: url, pasted: nil))
            added += 1
        }
        if added > 0 { ui.announce(added == 1 ? "File added" : "\(added) files added") }
        return true
    }

    /// The paperclip: pick files or folders to hand the agent.
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.prompt = "Attach"
        if let folder = project.folder { panel.directoryURL = URL(fileURLWithPath: folder) }
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { _ = addFiles(panel.urls) }
            if floating { ui.focusComposerCard() } else { ui.showHome(focus: true) }
        }
        TrustSheets.run(panel, on: NSApp.keyWindow, completion: done)
    }

    private func removeFile(_ file: StartFile) {
        files.removeAll { $0.id == file.id }
        if let pasted = file.pasted { ui.images.remove(pasted) }
        ui.announce("Removed \(file.name)")
    }

    /// Backspace in an empty task box takes the last chip.
    private func removeLastFile() -> Bool {
        guard let last = files.last else { return false }
        removeFile(last)
        return true
    }

    /// The card's pasted pictures go once Start has copied them into the tab (or nothing needs them).
    private func clearFiles() {
        for file in files { if let pasted = file.pasted { ui.images.remove(pasted) } }
        files = []
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
    }

    // MARK: Chips

    /// Floating only: the group the tab is filed into. The project's groups (each with its tab count, a check
    /// on the current one), then No group and New group….
    private var groupChip: some View {
        let groups = model.groups(in: project.id)
        let current = ui.composerNewGroup ? nil : model.group(ui.composerGroup)
        let name = ui.composerNewGroup ? TabNames.newGroup : current?.name ?? "No group"
        return Menu {
            ForEach(groups) { group in
                let count = model.tabs(inGroup: group.id).count
                Toggle(isOn: Binding(get: { !ui.composerNewGroup && ui.composerGroup == group.id },
                                     set: { _ in ui.setComposerGroup(group.id) })) {
                    Label {
                        Text(group.name)
                        Text(count == 1 ? "1 tab" : "\(count) tabs")
                    } icon: {
                        Image(nsImage: GroupDot.image(group.tint))
                    }
                }
            }
            if !groups.isEmpty { Divider() }
            Toggle("No group", isOn: Binding(get: { !ui.composerNewGroup && ui.composerGroup == nil },
                                             set: { _ in ui.setComposerGroup(nil) }))
            Toggle("New group…", isOn: Binding(get: { ui.composerNewGroup }, set: { _ in ui.pickComposerNewGroup() }))
        } label: {
            StartChip {
                Circle()
                    .fill(current?.tint.rgb.map { Color(rgb: $0) } ?? Theme.neutralDot)
                    .frame(width: 7, height: 7)
                Text(name)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Icon(.arrowDown, .caption, .medium)
                    .foregroundStyle(Theme.textTertiary)
            }
            .animation(Motion.standard, value: name)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Group, \(name)")
    }

    /// The agents on this Mac (name, version), then Terminal, then the ones that aren't, each with where to get it.
    private var agentMenu: some View {
        Menu {
            ForEach(catalog.installed, id: \.kind) { agent in
                Button { choose(agent.kind) } label: {
                    Text(agent.kind.displayName)
                    if let version = agent.version { Text(version) }
                }
            }
            if !catalog.hasLoaded {
                Button("Looking for agents…") {}
                    .disabled(true)
            }
            Divider()
            Button(AgentKind.shell.displayName) { choose(.shell) }
            if catalog.hasLoaded, !catalog.missing.isEmpty {
                Divider()
                ForEach(catalog.missing, id: \.self) { missing in
                    Button("\(missing.displayName) isn't on this Mac · How to install") {
                        NSWorkspace.shared.open(InstalledAgents.installURL(missing))
                    }
                }
            }
        } label: {
            StartChip {
                // The icon alone (no status ring), as big as the text beside it.
                AgentGlyph(kind: kind, size: 14)
                Text(kind.displayName).contentTransition(.opacity)
                Icon(.arrowDown, .caption, .medium)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Agent, \(kind.displayName)")
    }

    /// Default first, then the agent's own list, the rest under More.
    private var modelMenu: some View {
        Menu {
            Button { chooseModel(nil) } label: {
                Text("Default")
                if let name = modelList?.defaultName { Text(name) }
            }
            let options = modelList?.options ?? []
            let main = options.filter { !$0.more }
            let more = options.filter(\.more)
            if !options.isEmpty { Divider() }
            ForEach(main, id: \.id) { option in modelButton(option) }
            if !more.isEmpty {
                Menu("More") {
                    ForEach(more, id: \.id) { option in modelButton(option) }
                }
            }
        } label: {
            StartChip {
                Text(modelLabel).contentTransition(.opacity)
                Icon(.arrowDown, .caption, .medium)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Model, \(modelLabel)")
    }

    private func modelButton(_ option: ModelOption) -> some View {
        Button { chooseModel(option.id) } label: {
            Text(option.name)
            if !option.detail.isEmpty { Text(option.detail) }
        }
    }

    private var worktreeChip: some View {
        let on = newWorktree && worktreeAllowed
        return Button { withAnimation(Motion.standard) { newWorktree.toggle() } } label: {
            StartChip(on: on) {
                Icon(.gitBranch, size: 15)
                // A mod's fill names its branch: "New worktree · fix/login-412".
                if on, let offer {
                    // A mod's branch in place of the words (the branch mark says worktree; VoiceOver hears both), so
                    // it fits beside the other chips at the composer's 600; a long one gives way in its middle.
                    Text(offer.branchShown(task: task))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("New worktree")
                }
            }
        }
        .buttonStyle(PressStyle())
        // A mod's branch shows whole before the hint beside Start gives way.
        .layoutPriority(on && offer != nil ? 1 : 0)
        .disabled(!worktreeAllowed)
        .opacity(worktreeAllowed ? 1 : 0.45)
        .animation(Motion.standard, value: worktreeAllowed)
        .accessibilityLabel(on ? offer.map { "New worktree, branch \($0.branchShown(task: task))" } ?? "New worktree" : "New worktree")
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .tip(!worktreeAllowed ? "Not a git folder" : on ? "Starts in its own worktree" : "Starts on the current branch")
    }

    /// Another agent opens on its own last model.
    private func choose(_ option: AgentKind) {
        withAnimation(Motion.standard) {
            if option != kind {
                modelID = nil
                modelChosen = false
            }
            chosenKind = option
        }
    }

    private func chooseModel(_ id: String?) {
        withAnimation(Motion.standard) {
            modelID = id
            modelChosen = true
        }
    }

    // MARK: Starting

    private func start() {
        let text = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if offer != nil {
            startOffer(text)
            return
        }
        guard !text.isEmpty, !launching, !busy else {
            if text.isEmpty { actions.showToast(Toast(text: "Type a task first")) }
            return
        }
        // The copy takes the card's place at once (the card fades its chips away under it), then flies into the
        // new row when the tab is in. With Reduce Motion there is no copy: the row fades in with its glow.
        if !reduceMotion, cardFrame.width > 0 { ui.liftLaunch(task: text, from: cardFrame) }
        withAnimation(.easeOut(duration: 0.12)) { launching = true }
        // Floating, the dim and the card fade with it, so only the copy flies.
        if floating { ui.liftComposer() }
        commit(text)
    }

    /// K10: Start on a mod's fill counts only once armed, never from a held Return or Space, and a click only when its
    /// press came after it armed; an early Return starts the wait over. The message may be empty (the agent opens at
    /// its prompt). Every check runs again before the tab opens; a refusal closes the composer and says why.
    private func startOffer(_ text: String) {
        guard let offer, !launching, !busy, isReal else { return }
        let input = StartArming.input(NSApp.currentEvent, pressedAt: pressedAt)
        pressedAt = nil
        let now = Date()
        guard arming.counts(input, at: now) else {
            if case .returnKey(false) = input, !arming.armed(at: now) {
                arming.restart(at: now)
                rearm()
            }
            return
        }
        if !reduceMotion, cardFrame.width > 0, !text.isEmpty { ui.liftLaunch(task: text, from: cardFrame) }
        withAnimation(.easeOut(duration: 0.12)) { launching = true }
        ui.liftComposer()
        busy = true
        let choice = ModStartChoice(task: text, kind: kind, model: startModelID, worktree: newWorktree && worktreeAllowed,
                                    group: target.group, newGroup: target.newGroup)
        Task { @MainActor in
            let why = await offer.start(choice)
            busy = false
            guard let why else {
                task = ""
                return
            }
            comeBack()
            ui.hideComposer()
            actions.showToast(Toast(text: "Not started: \(PartFinding.plain(why, limit: 120))"))
        }
    }

    /// Where the tab is filed: the composer's group, or loose (not filed) from the inline card.
    private var target: (group: String?, newGroup: Bool) {
        floating ? (ui.composerGroup, ui.composerNewGroup) : (nil, false)
    }

    /// Nothing started: the copy fades and the card (and the composer around it) comes back with the text.
    private func comeBack() {
        ui.dropLaunch()
        withAnimation(Motion.standard) { launching = false }
        if floating { ui.dropComposer() }
    }

    private func commit(_ text: String) {
        let target = self.target
        if isReal {
            busy = true
            let kind = self.kind
            let modelID = startModelID
            let worktree = newWorktree && worktreeAllowed
            Task { @MainActor in
                // The starter opens the tab (its copy lands, then the composer or Overview steps aside); on false
                // nothing started.
                let started = await starter.start(task: text, kind: kind, model: modelID, newWorktree: worktree,
                                                  in: project, groupID: target.group, newGroup: target.newGroup,
                                                  files: files.map(\.file), images: ui.images)
                busy = false
                guard started else {
                    comeBack()
                    return
                }
                task = ""
                clearFiles()
            }
            return
        }
        guard let id = actions.startAgent(task: text, kind: kind, model: kind == .shell ? nil : modelLabel,
                                        newWorktree: newWorktree, group: target.group, newGroup: target.newGroup)
        else {
            comeBack()
            return
        }
        task = ""
        clearFiles()
        if kind != .shell { starter.lastStarts.record(kind: kind, model: startModelID, projectFolder: nil) }
        // It lands as a real start's tab does.
        ui.landStartedTab(id, model: model)
    }
}

/// A chip on the start card: a soft wash with a hairline; `on` takes the selected state.
struct StartChip<Content: View>: View {
    var on = false
    @ViewBuilder let content: () -> Content

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) { content() }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? Theme.textPrimary : Theme.textStrong)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                if on {
                    SelectedBackground(cornerRadius: 8).transition(.opacity)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(hovering ? 0.08 : 0.05))
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 8))
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// A group's color dot as a menu item's image (native menus draw images, not views): 8 pt, the group's tint,
/// the neutral gray for a group with none.
@MainActor
enum GroupDot {
    private static var cache: [GroupTint: NSImage] = [:]

    static func image(_ tint: GroupTint) -> NSImage {
        if let cached = cache[tint] { return cached }
        let color = tint.rgb.map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) }
            ?? Theme.noTintNS
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        cache[tint] = image
        return image
    }
}

/// When Start on a mod's fill counts (K10, the trust rule of Coral's own cards): 0.8 s after the card is drawn in the
/// key window; a key held down (Return or Space repeating) never; Space never; a click only when its press came after
/// it armed. Leaving the key window starts the wait over.
struct StartArming: Equatable {
    static let delay: TimeInterval = 0.8

    /// When the wait began in the key window; nil while it isn't key.
    private(set) var since: Date?

    enum Input: Equatable {
        case returnKey(repeating: Bool)
        case space
        case click(pressedAt: Date?)
        /// VoiceOver's press, or a key the button took that isn't Return or Space.
        case other
    }

    mutating func keyWindow(_ isKey: Bool, at time: Date) { since = isKey ? (since ?? time) : nil }
    mutating func restart(at time: Date) { if since != nil { since = time } }
    func armed(at time: Date) -> Bool { since.map { time.timeIntervalSince($0) >= Self.delay } ?? false }

    func counts(_ input: Input, at time: Date) -> Bool {
        guard armed(at: time) else { return false }
        switch input {
        case .returnKey(let repeating): return !repeating
        case .space: return false
        case .click(let pressed): return pressed.map(armed(at:)) ?? true
        case .other: return true
        }
    }

    /// What pressed Start, from the event AppKit is handling.
    static func input(_ event: NSEvent?, pressedAt: Date?) -> Input {
        guard let event else { return .other }
        switch event.type {
        case .keyDown:
            if event.keyCode == 49 { return .space }
            if event.keyCode == 36 || event.keyCode == 76 { return .returnKey(repeating: event.isARepeat) }
            return event.isARepeat ? .returnKey(repeating: true) : .other
        case .leftMouseUp, .leftMouseDown: return .click(pressedAt: pressedAt)
        default: return .other
        }
    }
}

/// Start on a mod's fill (Figma K10b.1): Coral's send button with a fill that sweeps across it, linear, over the 0.8 s
/// wait; dim and not ready until then. Reduce Motion: no sweep, it brightens when ready.
struct ArmingSendButton: View {
    var size: CGFloat = 32
    let progress: Double
    let ready: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.arrowUp, .large, .medium)
                .foregroundStyle(Theme.onCoral)
                .frame(width: size, height: size)
                .background {
                    ZStack {
                        Circle().fill(Theme.coral.opacity(0.4))
                        Circle().fill(Theme.coral.opacity(hovering && ready ? 0.9 : 1))
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: size * (ready ? 1 : progress))
                            }
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(ready ? "Start the agent" : "Ready in a moment")
        .accessibilityLabel("Start the agent")
        .accessibilityHint(ready ? "" : "Ready in a moment")
    }
}

/// One file on the start card: a picture pasted there (kept in the card's folder until Start), or someone's own file.
struct StartFile: Identifiable, Equatable {
    let file: URL
    let pasted: PastedImage?

    var id: String { pasted?.id ?? file.standardizedFileURL.path }
    var name: String { pasted == nil ? file.lastPathComponent : "Image" }
    var isImage: Bool {
        pasted != nil || (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
    }
}

/// The start card's files, a row of chips above the task: a thumbnail (a picture) or the file's icon, its name, ×.
struct StartFileChips: View {
    let files: [StartFile]
    let remove: (StartFile) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(files) { file in
                StartFileChip(file: file) { remove(file) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attached files")
    }
}

private struct StartFileChip: View {
    let file: StartFile
    let remove: () -> Void

    @State private var bitmap: CGImage?
    @State private var hoveringRemove = false
    @Environment(\.displayScale) private var scale

    private static let side: CGFloat = 26

    var body: some View {
        HStack(spacing: 7) {
            thumbnail
            Text(file.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160, alignment: .leading)
            Button(action: remove) {
                Text("×")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hoveringRemove ? Theme.textSecondary : Theme.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .onHover { over in withAnimation(Motion.hover) { hoveringRemove = over } }
            .tip("Remove")
            .accessibilityLabel("Remove \(file.name)")
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 34)
        .background(Theme.overlay(0.07), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        .help(file.pasted == nil ? file.file.path : "Pasted image")
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let pixels = Int(Self.side * scale)
        return ZStack {
            Theme.overlay(0.06)
            if let bitmap {
                Image(decorative: bitmap, scale: scale)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.side, height: Self.side, alignment: .top)
                    .clipped()
                    .transition(.opacity)
            } else if !file.isImage {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.file.path))
                    .resizable()
                    .frame(width: 20, height: 20)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline(0.10), lineWidth: 1))
        .task(id: ImageBitmaps.Ask(file: file.file, pixels: pixels)) {
            guard file.isImage else { return }
            await ImageBitmaps.show(file.file, pixels: pixels, in: $bitmap)
        }
        .accessibilityHidden(true)
    }
}
