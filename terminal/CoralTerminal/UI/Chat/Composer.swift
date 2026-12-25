import AppKit
import SwiftUI

/// The Chat face's message box (screens 18 and 20): a floating card, "Message Claude 1 / for commands, @ for
/// files", one to six lines. It keeps what you type per tab. Return and the send button call `send`: on a live tab
/// (T5.1) the window types the message into the agent, empties the box (`WorkspaceUI.clearComposer`) and puts it
/// back if it didn't go out (`restoreComposer`); on a sample tab a note says sending isn't there and the text stays.
/// Shift+Return starts a new line. Line comments and undo notes from the changes view (U.6) wait above the text
/// as chips.
///
/// Pasted images (T5.7): ⌘V with an image alone on the clipboard adds it as a chip above the text (`DraftImages`);
/// it goes out with the next message, which may then have no words at all.
///
/// Saved prompts (T5.12): "/" opens the menu above the box (SP1); a prompt with `{ }` blanks comes in with its
/// blanks outlined, Tab jumps between them and picks show under the text (SP2); Send stays off until each is
/// filled, and Esc takes the prompt back out.
struct ComposerBar: View {
    /// The placeholder's second part.
    static let hint = " / for commands, @ for agents and files"

    let tab: TabItem
    let ui: WorkspaceUI
    let context: PromptContext
    /// What the tab's agent can run on, for the model and effort beside Send.
    var models: ModelList?
    /// Whether the box's tab is the open one now. A box fading out after its tab was left never takes the keyboard.
    var isOpen: @MainActor () -> Bool = { true }
    let send: () -> Void
    let attach: () -> Void

    @State private var text = ""
    @State private var handle = ComposerHandle()
    @State private var menuSelection = 0
    /// The text the menu was closed at with Esc; it stays closed until the text changes.
    @State private var menuDismissedAt: String?
    @State private var commands: [AgentCommand] = []
    /// The saved prompt being filled in, while its blanks show.
    @State private var fill: PromptFill?
    @State private var blanks = BlankState()
    @State private var picks: [String] = []
    @State private var pickSelection = 0
    @State private var saveDraft: SavePromptDraft?
    /// The model and effort beside Send; made anew when either changes to something else.
    @State private var dial: ModelDial?
    /// The caret (UTF-16) and the `@` menu's rows for the word there (T5.13).
    @State private var caret = 0
    @State private var fileResult: FileMenu.Result?
    @State private var fileEntries: [FileMenu.Entry]?
    /// The `@` menu as last ranked, agents and files (T5.24), and whether "Show all" was picked.
    @State private var mentionMenu: MentionMenu?
    @State private var allAgents = false
    /// Files are being dragged over the box.
    @State private var dropping = false
    /// Picture files being read into images: a send waits for them, so none misses its message.
    @State private var reading: Task<Void, Never>?
    @State private var sendsWhenRead = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The open side of a split, or a tab on its own (T1.2): only it takes the keyboard on a focus request.
    @Environment(\.splitSideActive) private var active
    /// A box in a layout's block (L12) asks for the keyboard for itself: the window's request is the canvas's open
    /// tab's, another agent's.
    @State private var ownFocus = -1
    /// The strip's last phase, so it leaves the way it ended: rising when sent, dropping when put away.
    @State private var stripPhase: AgentSendQueue.Phase?

    private var prompts: SavedPromptsModel { .shared }
    private var talk: VoiceTalk { .shared }
    private var settings: TerminalSettings { .shared }
    /// This box is being talked into (Figma V1.2).
    private var talking: Bool { talk.isListening(tab.id) }
    /// The next prompt the agent suggests, while the box is empty: Tab or → puts it in.
    private var suggestion: String? { text.isEmpty && !talking ? ui.suggestions[tab.id] : nil }

    /// This box takes the keyboard: through the window's request on the canvas, by itself in a block.
    private func focusComposer() {
        if active { ui.focusComposer() } else { ownFocus += 1 }
    }

    var body: some View {
        let held = ui.chats.sends.strip(for: tab.id)
        let modAsk = ModSends.shared.ask(for: tab.id)
        VStack(spacing: 10) {
            // A mod's offer, as Coral's ask (I3.2): nothing goes until the person says yes here.
            if let modAsk {
                ModSendAskView(ask: modAsk, tab: tab, sends: .shared, announce: ui.announce)
                    .id(modAsk.id)
                    .transition(ModSendAskView.transition(reduceMotion: reduceMotion))
            }
            // What the person sent while the agent worked, held by Coral until it stops (docs/42 item 3).
            if !ui.chats.prompts.items(for: tab.id).isEmpty {
                PromptQueueStrip(tab: tab, queue: ui.chats.prompts, sendNow: { ui.sendQueuedNow?(tab, $0) },
                                 edited: { ui.queueEdited?(tab.id) }, announce: ui.announce)
                    .transition(stripTransition)
            }
            // What a mod holds for this agent until it stops (I3.2c), over the box.
            if let held {
                AgentSendStrip(held: held, agentName: tab.shortName, queue: ui.chats.sends, tab: tab.id,
                               announce: ui.announce)
                .id(held.id)
                .transition(stripTransition)
            }
            box
        }
        .animation(stripAnimation, value: held?.id)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.standard, value: ui.chats.prompts.items(for: tab.id).isEmpty)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.86), value: modAsk?.id)
        .onChange(of: held?.phase) { _, phase in if let phase { stripPhase = phase } }
    }

    /// In: up from the box. Out: rises as the bubble comes in when sent, fades and drops 4 pt when put away; with
    /// Reduce Motion, a cross-fade each way.
    private var stripTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let removal: AnyTransition = switch stripPhase {
        case .sent: .opacity.combined(with: .offset(y: -8))
        case .leaving(.cancelled): .opacity.combined(with: .offset(y: 4))
        default: .opacity
        }
        return .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.98)),
                           removal: removal)
    }

    private var stripAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        return switch stripPhase {
        case .sent: .spring(response: 0.3, dampingFraction: 0.86)
        case .leaving: .easeOut(duration: 0.15)
        default: .spring(response: 0.25, dampingFraction: 0.86)
        }
    }

    private var box: some View {
        let images = ui.chats.draftImages.images(for: tab.id, in: ui.images)
        let files = ui.chats.draftFiles.files(for: tab.id)
        let edited = DraftEdits.shared.forNextMessage(in: ui.chats.draftsKey(for: tab.id))
        return VStack(alignment: .leading, spacing: 16) {
            if let changes = ui.changes(for: tab), !changes.session.comments.isEmpty || !changes.notes.isEmpty {
                ComposerChips(state: changes)
                    .transition(.opacity)
            }
            if !edited.isEmpty {
                ChipFlow(spacing: 6) {
                    ForEach(edited) { waiting in
                        ComposerChip(text: "Edited \(waiting.draft.kind.rawValue)", note: true) {
                            DraftEdits.shared.hold(waiting.id)
                            ui.announce("Your edited \(waiting.draft.kind.rawValue) stays out of the message")
                        }
                        .transition(.opacity)
                    }
                }
                .transition(.opacity)
            }
            if !images.isEmpty || !files.isEmpty {
                DraftImageChips(images: images, remove: removeImage, files: files, removeFile: removeFile) { focusComposer() }
                    // The first chip brings the row with it: the row comes in the way a chip does.
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            }
            if let fill, blanks.count > 0 {
                FillHeader(fill: fill, unfilled: blanks.unfilled)
                    .transition(riseTransition)
            }
            ZStack(alignment: .topLeading) {
                if talking {
                    liveWords
                        .transition(.opacity)
                } else if text.isEmpty, let suggestion {
                    Text(suggestion)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(3)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Suggestion: \(suggestion). Tab uses it.")
                        .id(suggestion)
                        .transition(.opacity)
                } else if text.isEmpty {
                    (Text("Message \(tab.shortName)").foregroundStyle(Theme.textTertiary)
                        + Text(Self.hint).foregroundStyle(Theme.textTertiary.opacity(0.55)))
                        .font(.system(size: 15))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                ComposerField(text: $text, focusRequest: active ? ui.composerFocusRequest : ownFocus, tabID: tab.id, onReturn: sendNow,
                              handle: handle, onKey: key, onBlanks: blanksChanged, onImage: pasteImage,
                              onFiles: addFiles, onBackspaceAtStart: removeLastAttached, onCaret: { caret = $0 }, chipFolder: filesFolder,
                              agentChips: agentChips, onMention: pasteMention, isOpen: active ? isOpen : nil)
                    // While talking the live words stand in its place; it keeps its text and caret underneath.
                    .opacity(talking ? 0 : 1)
                    .accessibilityHidden(talking)
            }
            .animation(Motion.hover, value: text.isEmpty)
            .animation(Motion.hover, value: suggestion)
            .animation(.easeOut(duration: 0.15), value: talking)
            if let name = blanks.current, !picks.isEmpty {
                PicksRow(blank: name, picks: picks, selection: pickSelection) { value in fillCurrent(value) }
                    .transition(riseTransition)
            }
            HStack(spacing: 10) {
                if Unfinished.shows(.attach) { AttachButton(action: attach) }
                if talking {
                    TalkWaveform()
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                if dial?.open != true {
                    // The first thing to go in a narrow box.
                    ViewThatFits(in: .horizontal) {
                        Text(hintLine)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize()
                            .contentTransition(.opacity)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .transition(.opacity)
                }
                if !talking, tab.model != nil, let dial {
                    ModelBadge(tab: tab, ui: ui, options: modelOptions, dial: dial)
                        .transition(.opacity)
                }
                MicButton(listening: talking, agentName: tab.shortName) { talk.toggle(tab: tab, ui: ui) }
                if !talking {
                    SendButton(size: 30, action: sendNow)
                        .disabled(blanks.unfilled > 0)
                        .opacity(blanks.unfilled > 0 ? 0.45 : 1)
                        .accessibilityHint(blanks.unfilled > 0 ? fillLine : "")
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeOut(duration: 0.15), value: talking)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .contentShape(.rect)
        .onTapGesture { focusComposer() }
        .floatingCard()
        // Listening (Figma V1.2): a coral border and a soft coral glow, in and out in 0.15 s; with Reduce Motion it
        // only fades, never pulses.
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Theme.coral, lineWidth: 1.5)
                .opacity(talking ? 1 : 0)
                .allowsHitTesting(false)
        }
        .shadow(color: Theme.coral.opacity(talking ? 0.35 : 0), radius: 14)
        // A drag of files over the box: a coral edge, chips when it lands (as on the New agent card).
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Theme.coral, lineWidth: 1.5)
                .opacity(dropping ? 1 : 0)
                .allowsHitTesting(false)
                .animation(Motion.hover, value: dropping)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await StartCard.fileURL(from: provider) { urls.append(url) }
                }
                _ = addFiles(urls)
            }
            return true
        }
        .animation(.easeOut(duration: 0.15), value: talking)
        // The models, over the box's own top edge, right above their name.
        .overlay(alignment: .bottomTrailing) {
            if let dial, let panel = dial.panel, !talking {
                ModelPanel(tab: tab, options: modelOptions, panel: panel, dial: dial)
                    .fixedSize()
                    .padding(.bottom, 48)
                    .padding(.trailing, 50)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing))
                        .combined(with: .offset(y: 6)))
            }
        }
        .onChange(of: dialKey, initial: true) { _, _ in makeDial() }
        .modifier(DialEvents(dial: dial, ui: ui, tabID: tab.id, talking: talking, keys: dialKeys, remake: makeDial))
        // The menus grow up from 8 pt above the box: each hangs by its bottom from a line on the box's top edge.
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .bottom) {
                    // The @ menu (T5.13).
                    if let menu = atMenu {
                        MentionMenuView(menu: menu, selection: min(menuSelection, max(menu.rows.count - 1, 0)),
                                        projectName: context.projectName, agentName: context.agentName, pick: pickMention)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                            .transition(riseTransition)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let rows = menuRows {
                        SlashMenuView(rows: rows, selection: min(menuSelection, max(rows.count - 1, 0)),
                                      agent: context.agent, projectName: context.projectName, pick: pick,
                                      edit: editPrompts)
                            // Its own height, not the box's.
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                            .transition(riseTransition)
                    }
                }
        }
        .animation(.easeOut(duration: 0.15), value: menuRows != nil)
        .animation(.easeOut(duration: 0.16), value: atMenu != nil)
        .onChange(of: fileQuery) { old, new in
            if (old == nil) != (new == nil) {
                allAgents = false
                // The host's short ids, ready by the time one is picked.
                if new != nil, mentionsOn { Task { await MentionAliases.shared.refresh() } }
            }
            refreshFiles()
        }
        .onChange(of: fileEntries) { _, _ in refreshFiles() }
        .animation(Motion.standard, value: blanks.current)
        .animation(Motion.standard, value: picks)
        .animation(Motion.standard, value: blanks.count > 0)
        // A chip comes or goes and the box grows or shrinks with it.
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: images.map(\.id))
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: files.map(\.id))
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: edited.map(\.id))
        .trustSheet(item: $saveDraft) { draft in
            SavePromptSheet(draft: draft, model: prompts) { saveDraft = nil }
        }
        .onAppear {
            text = ui.chats.drafts[tab.id] ?? ""
            if let kept = ComposerHandle.kept[tab.id], kept.text.string == text {
                fill = kept.fill
                handle.restore(kept.text)
            }
            ComposerHandle.kept[tab.id] = nil
            // Words said while the box was away, once its kept blanks are back.
            Task { @MainActor in takeSpoken() }
        }
        .onDisappear {
            if dialOpen { ui.dialKeys = nil }
            if let fill, let snapshot = handle.snapshot, snapshot.string == text {
                ComposerHandle.kept[tab.id] = (fill, snapshot)
            }
        }
        .onChange(of: text) { _, new in
            ui.chats.drafts[tab.id] = new
            ui.setComposerHasText(!new.isEmpty, for: tab.id)
            if menuDismissedAt != nil, menuDismissedAt != new { menuDismissedAt = nil }
            menuSelection = 0
        }
        .onChange(of: ui.composerClears[tab.id] ?? 0) {
            ui.dropSuggestion(tab.id)
            text = ""
        }
        .onChange(of: ui.composerRestores[tab.id] ?? 0) { text = ui.chats.drafts[tab.id] ?? "" }
        .onChange(of: menuRows != nil) { _, open in if open { loadCommands() } }
        .onChange(of: prompts.saveRequest?.id) { _, _ in
            guard let request = prompts.saveRequest else { return }
            prompts.saveRequest = nil
            openSave(request.text)
        }
        .task(id: blanks.current) { await loadPicks() }
        .onChange(of: talk.deliveries.map(\.id)) { _, _ in takeSpoken() }
    }

    // MARK: The model and effort (Figma EF1 to EF4)

    /// The models the agent's own picker lists.
    private var modelOptions: [ModelOption] { allModels.filter { !$0.more } }

    private var allModels: [ModelOption] {
        #if DEBUG
        if ui.sampleDial != nil {
            return [("Opus 5.6", "For complex work and everyday tasks"), ("Fable 5.2", "For your toughest challenges"),
                    ("Sonnet 5.6", "Most efficient for simpler tasks"), ("Haiku 5.5", "Fastest for quick answers")]
                .map { ModelOption(id: $0.0, name: $0.0, detail: $0.1, efforts: ["low", "medium", "high", "xhigh", "max"]) }
        }
        #endif
        return models?.options ?? []
    }

    private struct DialKey: Equatable { var model: String?; var effort: String?; var levels: [String] }

    private var dialKey: DialKey {
        let now = tab.model.map(ModelSwitch.plain)
        let levels = ModelSwitch.kinds.contains(tab.kind) && ui.changeModel != nil
            ? allModels.first { ModelSwitch.plain($0.name) == now }?.efforts ?? [] : []
        return DialKey(model: tab.model, effort: tab.effort, levels: tab.effort.map(levels.contains) == true ? levels : [])
    }

    private func makeDial() {
        let key = dialKey
        // Its own change came back from the agent: the word stands there already.
        if let dial, dial.open || dial.pending != nil || dial.levels == key.levels && dial.level == key.effort { return }
        let made = ModelDial(levels: key.levels, level: key.effort)
        made.change = { [ui, tab] change, done in ui.changeModel?(tab, change, done) }
        withAnimation(dial == nil || reduceMotion ? nil : Motion.standard) { dial = made }
        if let ask = ui.modelAsks[tab.id] { made.ask(ask) }
        #if DEBUG
        switch ui.sampleDial {
        case "open", "top": made.start()
        case "list": made.openList(selecting: 0)
        case "ask":
            made.ask(ModelChange(to: .model(allModels[3])))
        default: break
        }
        #endif
    }

    private var dialOpen: Bool { dial?.open == true || dial?.panel != nil }

    private func dialKeys(_ event: NSEvent) -> Bool {
        guard let dial else { return false }
        // A shortcut may open something over it.
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            dial.leave()
            return false
        }
        if dial.open {
            switch event.keyCode {
            case 123, 125: dial.step(-1)
            case 124, 126: dial.step(1)
            case 36, 76: dial.commit()
            case 53: dial.revert()
            default:
                // Typing goes on in the box; the level picked so far goes in.
                dial.commit()
                return false
            }
            if dial.open { ui.announce(dial.level.map(Effort.name) ?? "") }
            return true
        }
        guard let panel = dial.panel else { return false }
        let options = modelOptions
        switch (event.keyCode, panel) {
        case (53, _): dial.closePanel()
        case (36, .ask), (76, .ask):
            if !event.isARepeat { dial.confirm() }
        case (125, .list), (126, .list):
            let rows = options.count + 1
            dial.selection = (dial.selection + (event.keyCode == 125 ? 1 : -1) + rows) % rows
            ui.announce(options.indices.contains(dial.selection) ? options[dial.selection].name : "Use for new chats too")
        case (36, .list), (76, .list), (49, .list):
            if options.indices.contains(dial.selection) {
                dial.pick(options[dial.selection])
            } else {
                withAnimation(Motion.standard) { dial.forNewChats.toggle() }
            }
        default:
            dial.closePanel()
            return false
        }
        return true
    }

    // MARK: Talking (docs/46 §16)

    /// What was typed, then the words heard so far; "Listening…" before the first.
    private var liveWords: some View {
        let heard = talk.input.text
        let typed = Text(text).foregroundStyle(Theme.textPrimary)
        let spoken = heard.isEmpty
            ? Text(text.isEmpty ? "Listening…" : " …").foregroundStyle(Theme.textTertiary)
            : Text(text.isEmpty ? heard : (text.last?.isWhitespace == true ? "" : " ") + heard)
                .foregroundStyle(Theme.textPrimary)
        return (typed + spoken)
            .font(.system(size: 15))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
            .accessibilityLabel(heard.isEmpty ? "Listening" : heard)
    }

    /// The line left of the buttons: blanks to fill first, then what talking does, then the new line key.
    private var hintLine: String {
        Self.hintLine(unfilledBlanks: blanks.unfilled, fillLine: fillLine, talking: talking ? talk.listening?.mode : nil,
                      empty: text.isEmpty, talkKey: settings.talkKey == .rightOption,
                      sendWhenStop: settings.talkSendWhenStop, suggests: suggestion != nil)
    }

    /// Pure. While talking: how it ends. With a suggestion: its key. Empty and idle with the key on: how to talk. Else ⇧↵.
    nonisolated static func hintLine(unfilledBlanks: Int, fillLine: String, talking: VoiceTalk.Mode?, empty: Bool,
                                     talkKey: Bool, sendWhenStop: Bool, suggests: Bool = false) -> String {
        if let talking {
            let ends = switch (talking, sendWhenStop) {
            case (.hold, true): "let go to send"
            case (.hold, false): "let go to stop"
            case (.click, true): "click to send"
            case (.click, false): "click to stop"
            }
            return ends + " · esc cancel"
        }
        if unfilledBlanks > 0 { return fillLine }
        if suggests { return "tab to use suggestion" }
        if empty, talkKey { return sendWhenStop ? "hold right ⌥ to talk, let go to send" : "hold right ⌥ to talk" }
        return "⇧↵ new line"
    }

    /// Words heard for this box: sent as if typed (after what was typed), or left in it when Send when I stop is off.
    /// A saved prompt's open blank takes them instead, never sent with blanks still empty.
    /// Several waiting (said while the box was away) go in the order they were said, and send only if each would.
    private func takeSpoken() {
        let mine = talk.take(tab.id)
        guard !mine.isEmpty else { return }
        let words = mine.map(\.words).reduce("") { VoiceTalk.joined($0, $1) }
        if blanks.unfilled > 0 {
            fillCurrent(words)
            return
        }
        let combined = VoiceTalk.joined(text, words)
        if mine.allSatisfy(\.send) {
            sendText(combined)
        } else {
            handle.setPlain(combined)
            text = combined
            ui.chats.drafts[tab.id] = combined
            focusComposer()
        }
    }

    // MARK: The / menu

    /// The menu's rows while it shows; nil when it's closed.
    private var menuRows: [SlashMenu.Row]? {
        guard fill == nil || blanks.count == 0, menuDismissedAt != text, let query = SlashMenu.query(for: text)
        else { return nil }
        return SlashMenu.rows(query: query, prompts: prompts.prompts(for: context.projectKey),
                              commands: prompts.showAgentCommands ? commands : [],
                              canSaveLast: context.lastMessage() != nil)
    }

    private func loadCommands() {
        let kind = context.agent
        let folder = context.folder
        Task {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let loaded = await Task.detached(priority: .userInitiated) {
                AgentCommands.load(kind: kind, folder: folder, home: home)
            }.value
            commands = loaded
        }
    }

    private func pick(_ row: SlashMenu.Row, send: Bool) {
        switch row {
        case .prompt(let prompt):
            prompts.recordUse(prompt.id)
            if PromptTemplate.blanks(in: prompt.text).isEmpty {
                if send {
                    sendText(prompt.text)
                } else {
                    handle.setPlain(prompt.text)
                }
            } else {
                // A prompt with blanks never goes out as is: it comes in to be filled.
                withAnimation(Motion.standard) {
                    fill = PromptFill(name: prompt.name, word: prompt.word)
                }
                handle.insert(template: prompt.text)
                ui.announce("\(prompt.name). \(PromptTemplate.blanks(in: prompt.text).count) blanks. Tab to jump.")
            }
        case .saveLast:
            handle.setPlain("")
            openSave(context.lastMessage() ?? "")
        case .command(let command):
            if send || command.opensHere {
                sendText("/\(command.word)")
                if command.opensInTerminal { ui.setFace(.terminal, for: tab) }
            } else {
                handle.setPlain("/\(command.word) ")
            }
        }
        focusComposer()
    }

    /// Sends `value` now, as if typed and sent.
    private func sendText(_ value: String) {
        handle.setPlain(value)
        text = value
        ui.chats.drafts[tab.id] = value
        send()
    }

    private func editPrompts() {
        SettingsWindowController.shared.show(page: .savedPrompts)
    }

    private func openSave(_ message: String) {
        saveDraft = SavePromptDraft(text: message, projectKey: context.projectKey, projectName: context.projectName)
    }

    // MARK: The @ menu (T5.13, T5.24)

    /// The `@` word at the caret while the menu may show: not over the `/` menu, a prompt's blanks, or after Esc.
    private var fileQuery: FileMenu.Query? {
        guard fill == nil || blanks.count == 0, menuDismissedAt != text,
              SlashMenu.query(for: text) == nil else { return nil }
        return FileMenu.query(in: text, caret: caret)
    }

    /// The project's folder; in Debug, `-SampleFilesFolder` stands in for a sample project's, which has none.
    private var filesFolder: String? {
        #if DEBUG
        if context.folder == nil, let sample = LaunchArgument.string("SampleFilesFolder") { return sample }
        #endif
        return context.folder
    }

    /// The menu while it shows. Its order is the one it was ranked in, so no row moves under the pointer; what each
    /// agent is doing is live.
    private var atMenu: MentionMenu? {
        guard fileQuery != nil, var menu = mentionMenu else { return nil }
        for s in menu.sections.indices {
            for r in menu.sections[s].rows.indices {
                guard case .agent(var row) = menu.sections[s].rows[r], let now = ui.mentionTab(row.id) else { continue }
                row.candidate.tab = now
                menu.sections[s].rows[r] = .agent(row)
            }
        }
        return menu
    }

    private var mentionsOn: Bool { MentionMenu.isOn }

    /// Ranks the agents and the project's files for the word at the caret; the first `@` starts reading the files.
    private func refreshFiles() {
        guard let query = fileQuery else {
            fileResult = nil
            mentionMenu = nil
            return
        }
        refreshFileRows(query)
        mentionMenu = MentionMenu.build(word: query.word, agents: ui.mentionCandidates(tab),
                                        files: filesFolder == nil ? nil : fileResult, expanded: allAgents, isOn: mentionsOn)
        menuSelection = 0
    }

    private func refreshFileRows(_ query: FileMenu.Query) {
        guard let folder = filesFolder else { return }
        if fileEntries == nil || fileResult == nil {
            fileEntries = ProjectFiles.shared.entries(for: folder) { [folder] in
                fileEntries = ProjectFiles.shared.entries(for: folder) {}
            }
        }
        guard let entries = fileEntries else { return }
        var changed: [String: (added: Int, removed: Int)] = [:]
        for file in ui.changes(for: tab)?.session.sets[.thisTurn]?.files ?? [] {
            changed[file.path] = (file.added, file.removed)
        }
        fileResult = FileMenu.result(word: query.word, entries: entries, changed: changed)
    }

    private func pickMention(_ row: MentionMenu.Row) {
        switch row {
        case .file(let file): addFile(file)
        case .agent(let agent): addAgent(agent.candidate.tab)
        case .allAgents:
            allAgents = true
            refreshFiles()
            focusComposer()
        case .turnOn:
            menuDismissedAt = text
            SettingsWindowController.shared.show(page: .agents)
        }
    }

    /// Puts `other` in as a chip in place of the `@` word. Its short id is the host's: asked for when not known yet.
    private func addAgent(_ other: TabItem) {
        guard let query = fileQuery else { return }
        if let mention = ui.mention(of: other.id) { return put(mention, at: query.range) }
        let typed = text
        Task { @MainActor in
            await MentionAliases.shared.refresh()
            // The words may have changed meanwhile: then the pick is made again, never put somewhere else.
            guard text == typed, let query = fileQuery else { return }
            guard let mention = ui.mention(of: other.id) else {
                return ui.showToast(Toast(text: "\(other.shortName) isn't running in that tab yet"))
            }
            put(mention, at: query.range)
        }
    }

    private func put(_ mention: AgentMention, at range: NSRange, spaced: Bool = false) {
        ui.chats.mentions.put([mention], in: tab.id)
        handle.replace(range, with: (spaced ? " " : "") + mention.token + " ")
        ui.announce("\(mention.title) added. \(tab.shortName) can send it one message.")
        focusComposer()
    }

    /// ⌘V of Copy mention's own copy: a chip, when it names another agent here. False pastes its words as words.
    private func pasteMention(_ pasted: AgentMention) -> Bool {
        guard mentionsOn, ui.mentionCandidates(tab).contains(where: { $0.id == pasted.tab }),
              let mention = ui.mention(of: pasted.tab, known: pasted.alias), mention.run == pasted.run,
              let range = handle.selection else { return false }
        // Right after a word it would be part of that word, not a mention.
        let before = range.location > 0 && range.location <= (text as NSString).length
            ? (text as NSString).substring(with: NSRange(location: range.location - 1, length: 1)) : " "
        put(mention, at: range, spaced: before.rangeOfCharacter(from: .whitespacesAndNewlines) == nil)
        return true
    }

    /// The chips in the box, each with its agent as it is now.
    private var agentChips: [ComposerAgentChip] {
        (ui.chats.mentions.boxes[tab.id] ?? []).compactMap { mention in
            guard let other = ui.mentionTab(mention.tab) else { return nil }
            let state = [other.shortName, other.status.sectionTitle.lowercased(), other.branch]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return ComposerAgentChip(mention: mention, kind: other.kind, status: other.status,
                                     tip: "\(state)\n\(tab.shortName) can send it one message")
        }
    }

    /// Puts `row` in as a chip in place of the `@` word.
    private func addFile(_ row: FileMenu.Row) {
        guard let query = fileQuery else { return }
        handle.replace(query.range, with: FileMenu.chip(for: row.entry))
        ui.announce("\(row.entry.name) added")
        focusComposer()
    }

    // MARK: Keys

    /// Keys the menu or the blanks use. True when used; anything else types as usual.
    private func key(_ key: ComposerKey) -> Bool {
        // Only with nothing typed, so no menu is open and no blank waits. Return never sends it unread.
        if let suggestion, key == .tab || key == .right {
            // The agent's own words: a mention in them is never the person's.
            ui.chats.mentions.clearBox(tab.id)
            handle.replace(NSRange(location: 0, length: 0), with: suggestion)
            ui.announce(suggestion)
            return true
        }
        if let menu = atMenu {
            let rows = menu.rows
            switch key {
            case .up, .down:
                guard !rows.isEmpty else { return true }
                let step = key == .down ? 1 : -1
                menuSelection = (min(menuSelection, rows.count - 1) + step + rows.count) % rows.count
                ui.announce(rows[menuSelection].spoken)
                return true
            case .commandUp, .commandDown:
                guard !rows.isEmpty else { return true }
                menuSelection = menu.jump(from: min(menuSelection, rows.count - 1), down: key == .commandDown)
                ui.announce(rows[menuSelection].spoken)
                return true
            case .enter, .tab:
                // Nothing matches: the @ word stays as typed.
                guard !rows.isEmpty else { return key == .tab }
                pickMention(rows[min(menuSelection, rows.count - 1)])
                return true
            case .escape:
                menuDismissedAt = text
                return true
            case .commandEnter, .shiftTab, .right:
                return false
            }
        }
        if let rows = menuRows {
            switch key {
            case .up, .down:
                guard !rows.isEmpty else { return true }
                let step = key == .down ? 1 : -1
                menuSelection = (min(menuSelection, rows.count - 1) + step + rows.count) % rows.count
                ui.announce(rows[menuSelection].spoken)
                return true
            case .enter, .tab, .commandEnter:
                // Nothing matches: the words go to the agent as typed (a command Coral doesn't list).
                guard !rows.isEmpty else { return false }
                pick(rows[min(menuSelection, rows.count - 1)], send: key == .commandEnter)
                return true
            case .escape:
                menuDismissedAt = text
                return true
            case .shiftTab, .right, .commandUp, .commandDown:
                return false
            }
        }
        guard blanks.count > 0 else { return false }
        switch key {
        case .tab, .shiftTab:
            handle.selectNextBlank(backward: key == .shiftTab)
            return true
        case .up, .down:
            guard blanks.current != nil, !picks.isEmpty else { return false }
            let step = key == .down ? 1 : -1
            pickSelection = (pickSelection + step + picks.count) % picks.count
            ui.announce(picks[pickSelection])
            return true
        case .enter:
            guard blanks.unfilled > 0 else { return false }
            if blanks.current != nil, picks.indices.contains(pickSelection) {
                fillCurrent(picks[pickSelection])
            } else {
                handle.selectNextBlank(backward: false)
            }
            return true
        case .commandEnter:
            if blanks.unfilled == 0 { sendNow() }
            return true
        case .escape:
            // The prompt comes back out; the box is as it was before the menu.
            handle.setPlain("")
            withAnimation(Motion.standard) { fill = nil }
            ui.announce("Prompt taken out")
            return true
        case .right, .commandUp, .commandDown:
            return false
        }
    }

    private func sendNow() {
        guard blanks.unfilled == 0 else {
            handle.selectNextBlank(backward: false)
            return
        }
        if let reading {
            guard !sendsWhenRead else { return }
            sendsWhenRead = true
            Task { @MainActor in
                await reading.value
                if self.reading == reading { self.reading = nil }
                sendsWhenRead = false
                sendNow()
            }
            return
        }
        // A level still being picked goes in before the message.
        dial?.commit()
        send()
    }

    // MARK: Images (T5.7)

    /// ⌘V with an image alone on the clipboard: a chip above the text. One that can't be saved adds nothing. A
    /// PNG is kept as it is, at once; anything else is made into one off the main actor and its chip comes when
    /// that is done.
    private func pasteImage(_ data: Data) {
        let (drafts, store, id) = (ui.chats.draftImages, ui.images, tab.id)
        if PastedImageStore.isPNG(data) {
            if drafts.add(data, tab: id, store: store) != nil { ui.announce("Image added") }
            return
        }
        Task { @MainActor [ui] in
            if await drafts.addConverted(data, tab: id, store: store) != nil { ui.announce("Image added") }
        }
    }

    /// A chip's ×: the image leaves the message and is deleted, and a Quick Look that shows it lets go of it.
    private func removeImage(_ image: PastedImage) {
        ui.chats.draftImages.remove(image, store: ui.images)
        ImageQuickLook.prune()
        ui.announce("Image removed")
        focusComposer()
    }

    /// Files dropped on the box, or copied in Finder and pasted: a chip each. A picture goes in as an image does;
    /// one that can't (an SVG, too large) is a file like the rest.
    private func addFiles(_ urls: [URL]) -> Bool {
        let (drafts, store, id) = (ui.chats.draftImages, ui.images, tab.id)
        let pictures = urls.filter { StartFile(file: $0, pasted: nil).isImage }
        addChips(urls.filter { !pictures.contains($0) })
        if !pictures.isEmpty {
            let earlier = reading
            reading = Task { @MainActor in
                await earlier?.value
                for picture in pictures {
                    if await drafts.addDropped(picture, tab: id, store: store) != nil {
                        ui.announce("Image added")
                    } else {
                        addChips([picture])
                    }
                }
            }
        }
        focusComposer()
        return true
    }

    private func addChips(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let (added, refused) = ui.chats.draftFiles.add(urls, tab: tab.id)
        if added > 0 { ui.announce(added == 1 ? "File added" : "\(added) files added") }
        switch refused {
        case .limit: ui.showToast(Toast(text: "Up to \(StartFiles.limit) files"))
        case .name: ui.showToast(Toast(text: "Couldn't add a file: its name has a line break"))
        case nil: break
        }
    }

    private func removeFile(_ file: StartFile) {
        ui.chats.draftFiles.remove(file, tab: tab.id)
        ui.announce("Removed \(file.name)")
        focusComposer()
    }

    /// Backspace in an empty box takes the last chip: the files stand after the images. False with no chip.
    private func removeLastAttached() -> Bool {
        if let file = ui.chats.draftFiles.removeLast(tab: tab.id) {
            ui.announce("Removed \(file.name)")
            return true
        }
        return removeLastImage()
    }

    private func removeLastImage() -> Bool {
        guard ui.chats.draftImages.removeLast(tab: tab.id, store: ui.images) != nil else { return false }
        ImageQuickLook.prune()
        ui.announce("Image removed")
        return true
    }

    private func fillCurrent(_ value: String) {
        handle.fillCurrent(with: value, glow: !reduceMotion)
        focusComposer()
    }

    private func blanksChanged(_ state: BlankState) {
        let moved = state.current != blanks.current
        blanks = state
        if state.count == 0, fill != nil { fill = nil }
        if moved {
            picks = []
            pickSelection = 0
            if let name = state.current { ui.announce("blank, \(name)") }
        }
    }

    private func loadPicks() async {
        guard let name = blanks.current else { return }
        let found = await PromptPicks.picks(for: name, folder: context.folder, branch: context.branch,
                                            changed: context.changedFiles())
        guard !Task.isCancelled, blanks.current == name else { return }
        picks = found
        pickSelection = 0
    }

    private var fillLine: String {
        blanks.unfilled == 1 ? "Fill 1 blank to send" : "Fill \(blanks.unfilled) blanks to send"
    }

    /// Rises 8 pt and fades in, 0.15 s; with Reduce Motion it only fades.
    private var riseTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
}

/// The saved prompt being filled: its name and `/` word for the line above the text.
struct PromptFill: Equatable {
    let name: String
    let word: String
}

/// "Review before merge /review-merge" over the text, and how many blanks are left.
private struct FillHeader: View {
    let fill: PromptFill
    let unfilled: Int

    var body: some View {
        HStack(spacing: 8) {
            Icon(.bookmark, .regular)
                .foregroundStyle(Theme.coralText)
            Text(fill.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Text("/\(fill.word)")
                .font(TypeScale.mono(11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(unfilled == 0 ? "Ready to send" : unfilled == 1 ? "1 blank left · Tab to jump"
                                                               : "\(unfilled) blanks left · Tab to jump")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
                .fixedSize()
        }
        .padding(.bottom, -6)
        .accessibilityElement(children: .combine)
    }
}

/// "branch: main ↵  release/2.0  wt/search-p95": values Coral knows for the blank under the caret. ↑ ↓ move the
/// outlined one, ↵ puts it in; a click does too.
private struct PicksRow: View {
    let blank: String
    let picks: [String]
    let selection: Int
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("\(blank):")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .fixedSize()
            ForEach(Array(picks.enumerated()), id: \.element) { index, value in
                PickChip(value: value, selected: index == selection) { choose(value) }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, -6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Picks for \(blank)")
    }
}

private struct PickChip: View {
    let value: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(value)
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if selected { Keycap("↵").transition(.opacity) }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Theme.overlay(hovering ? 0.10 : 0.07), in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? Theme.coralHairline : Theme.hairline(0.06), lineWidth: 1)
            }
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
        .frame(maxWidth: 220)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: selected)
        .accessibilityLabel(value)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// What goes with the next message from the changes view: each line comment ("query.ts:45 · Cap it at 500")
/// on a coral wash, each undo note on a blue one. × takes one away.
struct ComposerChips: View {
    let state: ChangesState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(state.session.comments) { comment in
                ComposerChip(text: comment.chip, note: false) { state.removeComment(comment.id) }
                    .transition(chipTransition)
            }
            ForEach(state.notes) { note in
                ComposerChip(text: "In your next message: \u{201C}\(note.text)\u{201D}", note: true) {
                    state.removeNote(note.id)
                }
                .transition(chipTransition)
            }
        }
    }

    private var chipTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: .leading))
    }
}

private struct ComposerChip: View {
    let text: String
    /// An undo note (blue); otherwise a line comment (coral).
    let note: Bool
    let remove: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(note ? Theme.workingText : Theme.coralText)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: remove) {
                Text("×")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .tip("Remove")
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 24)
        .background {
            if note {
                RoundedRectangle(cornerRadius: 7).fill(Theme.noteWash)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.noteHairline, lineWidth: 1))
            } else {
                CoralWash(cornerRadius: 7)
            }
        }
    }
}

/// Lays chips out in rows, wrapping to the next row when one doesn't fit; a chip wider than the row shrinks.
/// `trailing`: the rows end at the right edge and the layout is only as wide as its widest row (the images under
/// a sent message, T5.7).
struct ChipFlow: Layout {
    var spacing: CGFloat = 6
    var trailing = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = place(subviews, width: width)
        let maxX = frames.map(\.maxX).max() ?? 0
        let maxY = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width.isFinite && !trailing ? width : maxX, height: maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var frames = place(subviews, width: bounds.width)
        if trailing { frames = Self.endingAt(bounds.width, frames) }
        for (frame, subview) in zip(frames, subviews) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// The same rows, each moved right so that it ends at `width`.
    static func endingAt(_ width: CGFloat, _ frames: [CGRect]) -> [CGRect] {
        var moved = frames
        for row in Set(frames.map(\.minY)) {
            let end = frames.filter { $0.minY == row }.map(\.maxX).max() ?? width
            for i in moved.indices where frames[i].minY == row { moved[i].origin.x += width - end }
        }
        return moved
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if width.isFinite { size.width = min(size.width, width) }
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            row = max(row, size.height)
        }
        return frames
    }
}

/// A plain multi-line text view for the message box: 15 pt on a 20 pt line, growing from one line to six and
/// scrolling after that. Return calls `onReturn`; Shift+Return inserts a line break. `onKey` sees ↑ ↓ ↵ ⌘↵ Tab
/// and Esc first (the `/` menu, the blanks); `onBlanks` hears where the blanks stand after each change.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    /// Bumped to take the keyboard (⌘E to Chat, a click on the bar). -1: never (a split's side that isn't open, T1.2).
    let focusRequest: Int
    /// The tab the box belongs to, so the window can open a split's other side when this box takes the keyboard.
    var tabID: String?
    let onReturn: () -> Void
    var handle: ComposerHandle?
    var onKey: ((ComposerKey) -> Bool)?
    var onBlanks: ((BlankState) -> Void)?
    /// A box that takes images (T5.7): ⌘V with an image alone on the clipboard hands its data here.
    var onImage: ((Data) -> Void)?
    /// A box that takes files: files pasted or dropped hand their URLs here; true when taken.
    /// Taken first, before `onImage`; a box without it pastes a file's name as ever.
    var onFiles: (([URL]) -> Bool)?
    /// A fresh press of Backspace in an empty box: true when it was used (the last image chip went).
    var onBackspaceAtStart: (() -> Bool)?
    /// Where the caret is (UTF-16), after each change or move: the `@` menu reads the word there (T5.13).
    var onCaret: ((Int) -> Void)?
    /// The project's folder: each `@path` naming something in it is drawn as a file chip (T5.13).
    var chipFolder: String?
    /// The agents mentioned here, drawn as chips (T5.24).
    var agentChips: [ComposerAgentChip] = []
    /// A box that takes mentions: Copy mention's own copy pasted here; true when it became a chip.
    var onMention: ((AgentMention) -> Bool)?
    /// A box that answers the window's requests: whether its tab is the open one now. While tabs change, the box that
    /// leaves and the one that comes in both hear a request, and only the open tab's may take the keyboard.
    var isOpen: (@MainActor () -> Bool)?

    static let lineHeight: CGFloat = 20
    static let maxLines: CGFloat = 6
    static let font = NSFont.systemFont(ofSize: 15)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false

        // TextKit 1 with Coral's layout manager, which draws the blanks' pills.
        let storage = NSTextStorage()
        let layout = BlankLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let view = ComposerTextView(frame: .zero, textContainer: container)
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.font = Self.font
        view.textColor = Theme.textPrimaryNS
        view.insertionPointColor = Theme.textPrimaryNS
        let base = ComposerBlanks.baseAttributes()
        // Each line reads the way its first letter does: Hebrew goes right, English stays left.
        view.defaultParagraphStyle = base[.paragraphStyle] as? NSParagraphStyle
        view.typingAttributes = base
        view.string = text
        view.tabID = tabID
        view.setAccessibilityLabel("Message")
        view.keyHandler = { [weak coordinator = context.coordinator] event in
            coordinator?.handle(event) ?? false
        }
        if onImage != nil {
            view.imageHandler = { [weak coordinator = context.coordinator] data in coordinator?.parent.onImage?(data) }
        }
        if onFiles != nil {
            view.filesHandler = { [weak coordinator = context.coordinator] urls in coordinator?.parent.onFiles?(urls) ?? false }
        }
        if onMention != nil {
            view.mentionHandler = { [weak coordinator = context.coordinator] in coordinator?.parent.onMention?($0) ?? false }
        }
        view.isOpenTab = { [weak coordinator = context.coordinator] in coordinator?.parent.isOpen?() }
        view.backspaceAtStart = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onBackspaceAtStart?() ?? false
        }
        scroll.documentView = view
        context.coordinator.view = view
        handle?.view = view
        handle?.coordinator = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        if handle?.view !== view {
            handle?.view = view
            handle?.coordinator = context.coordinator
        }
        if view.string != text {
            // A clear or a restore from outside: its blank report waits for this update to end.
            context.coordinator.updating = true
            context.coordinator.setPlain(text)
            context.coordinator.updating = false
        }
        context.coordinator.restyleAgents()
        view.tabID = tabID
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            // A side that stops being open (its request turns -1) never takes the keyboard.
            guard focusRequest >= 0 else { return }
            // After this update, once the view is in its window.
            DispatchQueue.main.async { [weak view] in
                guard let view, let window = view.window, view.isOpenTab?() != false else { return }
                window.makeFirstResponder(view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
        guard let view = context.coordinator.view, let layout = view.layoutManager, let container = view.textContainer
        else { return CGSize(width: width, height: Self.lineHeight) }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let lines = max(Self.lineHeight, used.rounded(.up))
        return CGSize(width: width, height: min(lines, Self.lineHeight * Self.maxLines))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        weak var view: ComposerTextView?
        var focusRequest: Int
        /// True inside `updateNSView`: SwiftUI state can't change until it returns.
        var updating = false
        /// The last restyle had blanks to draw, so the next one must clear their look even if none are left.
        private var styled = false
        /// The last restyle found file chips, so the next one clears them even if the text has no `@` left.
        private var chipped = false
        /// The agent chips as last drawn, and whether any were: a change of state redraws them.
        private var drawnAgents: [ComposerAgentChip] = []
        private var agentsChipped = false
        private var glowTimer: Timer?

        init(_ parent: ComposerField) {
            self.parent = parent
            // A new field doesn't take the keyboard for an old request; it takes it only when free (below).
            focusRequest = parent.focusRequest
        }

        /// The box's whole text, plain: no blanks left.
        func setPlain(_ value: String) {
            guard let view, let storage = view.textStorage else { return }
            let base = ComposerBlanks.baseAttributes()
            view.typingAttributes = base
            storage.setAttributedString(NSAttributedString(string: value, attributes: base))
            view.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
            changed()
        }

        /// Puts `attributed` in the box (a prompt with blanks, or one kept while the tab was away).
        func setAttributed(_ attributed: NSAttributedString) {
            guard let view, let storage = view.textStorage else { return }
            view.typingAttributes = ComposerBlanks.baseAttributes()
            storage.setAttributedString(attributed)
            view.setSelectedRange(NSRange(location: storage.length, length: 0))
            changed()
            ComposerBlanks.selectNext(in: view)
        }

        /// After any change: the look from the marks, the binding, the blanks' state.
        func changed() {
            guard let view, let storage = view.textStorage else { return }
            // Only while blanks show (or just left), and never under an input method's marked text.
            let hasBlanks = !ComposerBlanks.blanks(in: storage).isEmpty
            if (hasBlanks || styled), !view.hasMarkedText(), storage.length > 0 {
                ComposerBlanks.restyle(storage)
                styled = hasBlanks
            }
            if let folder = parent.chipFolder, !view.hasMarkedText(), chipped || storage.string.contains("@") {
                chipped = ComposerFileChips.restyle(storage, folder: folder)
            }
            drawAgents()
            if parent.text != view.string { parent.text = view.string }
            report()
        }

        private func drawAgents() {
            guard let view, let storage = view.textStorage, !view.hasMarkedText(),
                  agentsChipped || !parent.agentChips.isEmpty else { return }
            drawnAgents = parent.agentChips
            agentsChipped = ComposerAgentChips.restyle(storage, parent.agentChips,
                                                       blanks: !ComposerBlanks.blanks(in: storage).isEmpty)
        }

        /// A mention came, or its agent changed state: the chips are drawn again, the text untouched.
        func restyleAgents() {
            guard parent.agentChips != drawnAgents else { return }
            drawAgents()
            if view?.hasMarkedText() != true { drawnAgents = parent.agentChips }
            view?.needsDisplay = true
        }

        /// The caret never rests inside an agent chip, and a selection takes it whole.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                      toCharacterRange next: NSRange) -> NSRange {
            guard agentsChipped, !textView.hasMarkedText(), let storage = textView.textStorage else { return next }
            return ComposerAgentChips.snapped(next, from: old, in: storage)
        }

        func report() {
            guard let view, let storage = view.textStorage else { return }
            let all = ComposerBlanks.blanks(in: storage)
            let current = ComposerBlanks.blank(at: view.selectedRange(), in: storage)
            (view.layoutManager as? BlankLayoutManager)?.currentMark = current?.mark
            view.needsDisplay = true
            let state = BlankState(count: all.count, unfilled: all.filter { !$0.mark.filled }.count,
                                   current: current.flatMap { $0.mark.filled ? nil : $0.mark.name })
            let caret = view.selectedRange().location
            if updating {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onBlanks?(state)
                    self?.parent.onCaret?(caret)
                }
            } else {
                parent.onBlanks?(state)
                parent.onCaret?(caret)
            }
        }

        func textDidChange(_ notification: Notification) {
            changed()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            report()
        }

        /// Typing right after a filled blank starts plain text instead of growing the pill; inside one it stays in.
        func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any],
                      toAttributes newTypingAttributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            if newTypingAttributes[.coralAgentChip] != nil { return ComposerBlanks.baseAttributes() }
            guard newTypingAttributes[.coralBlank] != nil, let storage = textView.textStorage else {
                return newTypingAttributes
            }
            let caret = textView.selectedRange()
            if let blank = ComposerBlanks.blank(at: caret, in: storage), caret.location > blank.range.location,
               caret.location < NSMaxRange(blank.range) {
                return newTypingAttributes
            }
            var plain = newTypingAttributes
            plain[.coralBlank] = nil
            plain[.kern] = nil
            return plain
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            // ⌥⌫ and its like stop at a word: a chip they cut goes whole, never in pieces.
            if agentsChipped, replacementString == "", range.length > 0, !textView.hasMarkedText(),
               let storage = textView.textStorage {
                let whole = ComposerAgentChips.whole(range, in: storage)
                if whole != range {
                    textView.insertText("", replacementRange: whole)
                    return false
                }
            }
            let (result, filled) = ComposerBlanks.willChange(range, replacement: replacementString, in: textView)
            if let filled { glow(filled) }
            return result == .allow
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onReturn()
            }
            return true
        }

        /// The keys `onKey` may take, from the window's monitor or the view's own keyDown.
        func handle(_ event: NSEvent) -> Bool {
            guard let onKey = parent.onKey, let view, !view.hasMarkedText(), let key = ComposerKey(event) else {
                return false
            }
            return onKey(key)
        }

        /// A short coral glow on a blank that was just filled, fading over 0.6 s.
        func glow(_ mark: BlankMark) {
            guard let view, let layout = view.layoutManager as? BlankLayoutManager else { return }
            glowTimer?.invalidate()
            layout.glowMark = mark
            layout.glow = 1
            view.needsDisplay = true
            let start = Date()
            glowTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepGlow(since: start) }
            }
        }

        private func stepGlow(since start: Date) {
            guard let view, let layout = view.layoutManager as? BlankLayoutManager else {
                glowTimer?.invalidate()
                return
            }
            let t = Date().timeIntervalSince(start) / 0.6
            layout.glow = max(0, 1 - CGFloat(t))
            view.needsDisplay = true
            if t >= 1 {
                layout.glowMark = nil
                glowTimer?.invalidate()
                glowTimer = nil
            }
        }
    }
}

/// The waiting strip (I3.2c): a mod's send held until the agent stops. "Sends when Claude 1 stops", the mod's label,
/// Coral's own count of what it holds ("14 lines · 2 KB"), Show (the exact text) and Cancel. "Sent" for a moment when
/// it goes in; "Not sent" with Dismiss when it gave up. For an agent Coral can't type into, Paste puts it in that
/// tab's prompt (the person's press; nothing moves the keyboard) for the person to send. The buttons have no
/// shortcut, so a stray key can't drop it; Tab stays the message box's. VoiceOver reaches them as the strip's actions,
/// and a right-click on the strip lists them too.
struct AgentSendStrip: View {
    let held: AgentSendQueue.Held
    let agentName: String
    let queue: AgentSendQueue
    let tab: String
    let announce: (String) -> Void

    @State private var showing = false
    @State private var hoveringShow = false
    @State private var hoveringCancel = false
    /// Whether the person can see the strip: its window on screen, its side of a split in view, its own size.
    @Environment(\.splitSideHidden) private var sideHidden
    @State private var hiddenSide = false
    @State private var size: CGSize = .zero
    @State private var window = StripSeen.WindowBox()

    private var done: Bool { held.phase == .sent }

    private var line: String {
        switch held.phase {
        case .held: held.needsPress ? "Ready to paste into \(agentName)" : "Sends when \(agentName) stops"
        case .sending: held.needsPress ? "Pasting into \(agentName)" : "Sending to \(agentName)"
        case .sent: held.needsPress ? "Pasted" : "Sent"
        case .failed, .leaving: "Not sent"
        }
    }

    /// Coral's words only: the first line of what goes in, and Coral's counts. The mod's own label never shows here.
    private var firstLine: String? { held.send.preview.split(separator: "\n").first.map(String.init) }
    private var counts: String { ModSendWords.counts(lines: held.send.lines, bytes: held.send.bytes) }
    private var detail: String { firstLine.map { "\($0) · \(counts)" } ?? counts }

    /// The tab's other sends, behind this one.
    private var others: [AgentSendQueue.Held] { queue.others(for: tab) }

    /// How the menu and VoiceOver name one of them: its first line.
    private func named(_ entry: AgentSendQueue.Held) -> String {
        let first = entry.send.preview.split(separator: "\n").first.map(String.init) ?? entry.send.sender.name
        return first.count > 48 ? String(first.prefix(47)) + "…" : first
    }

    private func drop(_ entry: AgentSendQueue.Held) {
        if entry.phase == .failed { queue.dismiss(entry.id, tab: tab) } else { queue.cancel(entry.id, tab: tab) }
    }

    var body: some View {
        let send = held.send
        HStack(spacing: 10) {
            ModSendGlyph(sender: send.sender, size: 14)
                .frame(width: 20, height: 20)
                .background(Theme.overlay(0.1), in: Circle())
            ZStack {
                if done {
                    Icon(.tick, size: 13, lineWidth: 1.75)
                        .foregroundStyle(Theme.doneText)
                        .transition(.opacity)
                } else {
                    WaitingGlyph()
                        .stroke(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .transition(.opacity)
                }
            }
            .frame(width: 13, height: 13)
            Text(line)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textStrong)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.opacity)
            // The first line gives way; Coral's counts always show in full.
            if let firstLine {
                Text(firstLine)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(counts)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            if !others.isEmpty {
                // More waiting behind this one: each is in the strip's menu.
                Menu {
                    ForEach(others) { entry in
                        Button("\(entry.phase == .failed ? "Dismiss" : "Cancel") \(named(entry))") { drop(entry) }
                    }
                } label: {
                    Text("+\(others.count) more")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("\(others.count) more waiting")
            }
            Button(action: show) {
                Text("Show")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hoveringShow ? Theme.textStrong : Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.overlay(hoveringShow ? 0.06 : 0), in: .rect(cornerRadius: 8))
                    .contentShape(.rect(cornerRadius: 8))
            }
            .buttonStyle(PressStyle())
            .onHover { over in withAnimation(Motion.hover) { hoveringShow = over } }
            .accessibilityHint("Shows the exact text")
            .popover(isPresented: $showing, arrowEdge: .top) {
                ModSendText(title: title, detail: "From \(PreviewPolicy.agentWord(send.sender.name)) · "
                                + ModSendWords.counts(lines: send.lines, bytes: send.bytes, hidden: send.hidden),
                            text: send.text)
            }
            if held.needsPress, held.phase == .held {
                stripButton("Paste into \(agentName)", action: paste)
                    .accessibilityHint("Puts the text in \(agentName)'s prompt for you to send")
            }
            stripButton(held.phase == .failed ? "Dismiss" : "Cancel", action: cancel)
                .disabled(held.phase != .held && held.phase != .failed)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .floatingCard(cornerRadius: 12, shadowRadius: 8, shadowY: 4)
        .animation(Motion.standard, value: held.phase)
        .contextMenu {
            Button("Show", action: show)
            if held.needsPress, held.phase == .held { Button("Paste into \(agentName)", action: paste) }
            Button(held.phase == .failed ? "Dismiss" : "Cancel", action: cancel)
            if !others.isEmpty {
                Divider()
                ForEach(others) { entry in
                    Button("\(entry.phase == .failed ? "Dismiss" : "Cancel") \(named(entry))") { drop(entry) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(held.needsPress ? "Ready to paste into" : "Waiting to send to") \(agentName): \(detail)"
            + (others.isEmpty ? "" : ", \(others.count) more waiting"))
        .accessibilityAction(named: "Show", show)
        .accessibilityAction(named: held.phase == .failed ? "Dismiss" : "Cancel", cancel)
        .accessibilityActions {
            ForEach(others) { entry in
                Button("\(entry.phase == .failed ? "Dismiss" : "Cancel") \(named(entry))") { drop(entry) }
            }
        }
        .background(StripSeen.WindowReader(box: window))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: sideHidden, initial: true) { _, hidden in hiddenSide = hidden }
        // Shown only once it was in view for `StripSeen.dwell`: only then may it go.
        .task(id: held.id) {
            var dwell = StripSeen.Dwell()
            while !Task.isCancelled {
                let seen = StripSeen.visible(windowVisible: window.window?.isVisible == true,
                                             occlusionVisible: window.window?.occlusionState.contains(.visible) == true,
                                             sideHidden: hiddenSide, size: size)
                if dwell.update(seen, now: Date()) {
                    queue.shown(held.id, tab: tab)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onAppear {
            // Once for each send, not on every return to the tab.
            if held.phase == .held, queue.firstShow(held.id) {
                announce(held.needsPress ? "Ready to paste into \(agentName)" : "Waiting to send to \(agentName)")
            }
        }
        .onChange(of: held.phase) { _, phase in
            switch phase {
            case .sent: announce(held.needsPress ? "Pasted into \(agentName)" : "Sent to \(agentName)")
            case .failed, .leaving: announce("Not sent")
            case .held, .sending: break
            }
        }
    }

    private var title: String {
        switch held.phase {
        case .sent: held.needsPress ? "Pasted for \(agentName)" : "Sent to \(agentName)"
        case .failed, .leaving: "Not sent to \(agentName)"
        default: held.needsPress ? "Pastes into \(agentName) when you press Paste" : "Sends to \(agentName) when it stops"
        }
    }

    private func show() { showing.toggle() }

    private func cancel() {
        if held.phase == .failed { queue.dismiss(held.id, tab: tab) } else { queue.cancel(held.id, tab: tab) }
    }

    private func paste() {
        Task { @MainActor in
            if await queue.paste(held.id, tab: tab) == .notReady {
                announce("\(agentName) isn't in front in its tab. Nothing was pasted.")
            }
        }
    }

    private func stripButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textStrong)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.overlay(hoveringCancel ? 0.1 : 0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hoveringCancel = over } }
    }
}

/// When the waiting strip counts as seen (I3): its window is on screen and not covered, its side of a split isn't the
/// one out of view, it has a size, and all of that held for `dwell`. Anything that stops holding starts it over.
enum StripSeen {
    static let dwell: TimeInterval = 1.5

    static func visible(windowVisible: Bool, occlusionVisible: Bool, sideHidden: Bool, size: CGSize) -> Bool {
        windowVisible && occlusionVisible && !sideHidden && size.width > 0 && size.height > 0
    }

    struct Dwell {
        private var since: Date?

        /// True once seen without a break for `dwell`.
        mutating func update(_ seen: Bool, now: Date) -> Bool {
            guard seen else {
                since = nil
                return false
            }
            let start = since ?? now
            since = start
            return now.timeIntervalSince(start) >= StripSeen.dwell
        }
    }

    /// The window the strip is in, for the checks.
    @MainActor
    final class WindowBox {
        weak var window: NSWindow?
    }

    struct WindowReader: NSViewRepresentable {
        let box: WindowBox

        final class Probe: NSView {
            var box: WindowBox?
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                box?.window = window
            }
        }

        func makeNSView(context: Context) -> Probe {
            let view = Probe()
            view.box = box
            return view
        }

        func updateNSView(_ view: Probe, context: Context) {
            view.box = box
            box.window = view.window
        }
    }
}

/// The strip's clock (Figma I3.2c "waiting"): a circle and two hands, on a 13 pt square.
struct WaitingGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 13
        var p = Path(ellipseIn: CGRect(x: rect.minX + 1.42 * s, y: rect.minY + 1.42 * s, width: 10.16 * s, height: 10.16 * s))
        p.move(to: CGPoint(x: rect.minX + 6.5 * s, y: rect.minY + 3.9 * s))
        p.addLine(to: CGPoint(x: rect.minX + 6.5 * s, y: rect.minY + 6.5 * s))
        p.addLine(to: CGPoint(x: rect.minX + 8.29 * s, y: rect.minY + 7.64 * s))
        return p
    }
}

/// The keys the `/` menu and the blanks may use.
enum ComposerKey: Equatable {
    case up, down, enter, commandEnter, escape, tab, shiftTab, right, commandUp, commandDown

    /// ↑ ↓ → ↵ ⌘↵ Esc Tab ⇧Tab with no other modifiers (⇧↵ stays a new line); nil for anything else.
    init?(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, mods) {
        case (126, []): self = .up
        case (125, []): self = .down
        case (126, .command): self = .commandUp
        case (125, .command): self = .commandDown
        case (124, []): self = .right
        case (36, []), (76, []): self = .enter
        case (36, .command), (76, .command): self = .commandEnter
        case (53, []): self = .escape
        case (48, []): self = .tab
        case (48, .shift): self = .shiftTab
        default: return nil
        }
    }
}

/// Where the blanks stand: how many, how many still empty, and the empty one under the caret.
struct BlankState: Equatable {
    var count = 0
    var unfilled = 0
    var current: String?
}

/// The bar's way into its text view: put a prompt in, move between blanks, fill one.
@MainActor
final class ComposerHandle {
    weak var view: ComposerTextView?
    weak var coordinator: ComposerField.Coordinator?

    /// A tab's prompt being filled while the tab is away, by tab id: the box gets its blanks back on return.
    static var kept: [String: (fill: PromptFill, text: NSAttributedString)] = [:]

    var snapshot: NSAttributedString? { view?.textStorage.map { NSAttributedString(attributedString: $0) } }

    func insert(template: String) {
        coordinator?.setAttributed(ComposerBlanks.attributed(template: template))
    }

    func restore(_ attributed: NSAttributedString) {
        coordinator?.setAttributed(attributed)
    }

    func setPlain(_ value: String) {
        coordinator?.setPlain(value)
    }

    /// Puts `value` in place of `range` as typing would (undo sees it), the caret after it.
    func replace(_ range: NSRange, with value: String) {
        guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
        view.typingAttributes = ComposerBlanks.baseAttributes()
        view.insertText(value, replacementRange: range)
    }

    var selection: NSRange? { view?.selectedRange() }

    func selectNextBlank(backward: Bool) {
        guard let view else { return }
        ComposerBlanks.selectNext(in: view, backward: backward)
    }

    /// Fills the empty blank under the caret with `value`, then goes to the next empty one.
    func fillCurrent(with value: String, glow: Bool) {
        guard let view, let storage = view.textStorage,
              let blank = ComposerBlanks.blank(at: view.selectedRange(), in: storage), !blank.mark.filled,
              let mark = ComposerBlanks.fill(blank, with: value, in: view) else { return }
        if glow { coordinator?.glow(mark) }
        if ComposerBlanks.unfilledCount(in: storage) > 0 { ComposerBlanks.selectNext(in: view) }
    }
}

/// Takes the keyboard when it joins a window that has nobody typing (the terminal face just left). `keyHandler`
/// sees each key first; the window's key monitor asks it too (`takesKey`), before an ask card would.
final class ComposerTextView: NSTextView {
    var keyHandler: ((NSEvent) -> Bool)?
    /// The tab whose message box this is (`ComposerField.tabID`).
    var tabID: String?
    /// Set in a box that takes images (T5.7): gets the data of an image pasted alone.
    var imageHandler: ((Data) -> Void)?
    /// Set in a box that takes files: gets the files pasted or dropped; true when it took them.
    var filesHandler: (([URL]) -> Bool)?
    /// `ComposerField.isOpen`; nil: a box the window's requests don't reach.
    var isOpenTab: (@MainActor () -> Bool?)?
    /// Asked on a fresh press of Backspace in an empty box; true when it used the key.
    var backspaceAtStart: (() -> Bool)?

    /// Set in a box that takes mentions (T5.24): gets the agent Copy mention copied; true when it became a chip.
    var mentionHandler: ((AgentMention) -> Bool)?

    private func pasteMention() -> Bool {
        guard let mentionHandler, let mention = MentionPasteboard.read() else { return false }
        return mentionHandler(mention)
    }

    /// The file URLs on a pasteboard (Finder's copy, a drag), local files only.
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls ?? []
    }

    /// ⌘V or a drop of files, in a box that takes them: they go to `filesHandler`, else an image alone goes to
    /// `imageHandler`. False when neither took it: the text view does as it always did.
    private func takeFilesOrImage(from pasteboard: NSPasteboard) -> Bool {
        if let filesHandler {
            let files = Self.fileURLs(on: pasteboard)
            if !files.isEmpty { return filesHandler(files) }
        }
        return pasteImage(from: pasteboard)
    }

    /// ⌘V with an image alone on the clipboard, in a box that takes images: the image goes to `imageHandler` and
    /// nothing is typed. False for any other clipboard (text, a file, nothing), which pastes as it always did.
    func pasteImage(from clipboard: some PasteClipboard) -> Bool {
        guard let imageHandler, let data = ImagePaste.image(on: clipboard) else { return false }
        imageHandler(data)
        return true
    }

    /// Whether Paste has something to do that a plain text view wouldn't know of: a picture on the clipboard, in a
    /// box that takes images. Only the clipboard's kinds are read here, never the picture.
    func offersImagePaste(from clipboard: some PasteClipboard) -> Bool {
        guard imageHandler != nil, let types = clipboard.types else { return false }
        return types.contains(.png) || types.contains(.tiff)
    }

    override func paste(_ sender: Any?) {
        if pasteMention() || takeFilesOrImage(from: NSPasteboard.general) { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if pasteMention() || takeFilesOrImage(from: NSPasteboard.general) { return }
        super.pasteAsPlainText(sender)
    }

    /// A drop of files (or a picture dragged from a browser) on a box that takes them becomes chips, not text.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if filesHandler != nil || imageHandler != nil, takeFilesOrImage(from: sender.draggingPasteboard) { return true }
        return super.performDragOperation(sender)
    }

    /// Edit › Paste (and so ⌘V) stays on for a picture: a text view alone turns it off when the clipboard has no
    /// text.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if pastesImage(item.action) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if pastesImage(menuItem.action) { return true }
        return super.validateMenuItem(menuItem)
    }

    private func pastesImage(_ action: Selector?) -> Bool {
        guard isEditable, action == #selector(paste(_:)) || action == #selector(pasteAsPlainText(_:)) else { return false }
        return offersImagePaste(from: NSPasteboard.general)
    }

    override func deleteBackward(_ sender: Any?) {
        // Only a key event can say whether it repeats.
        let repeating = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
        if DraftImages.backspaceTakesImage(empty: string.isEmpty, repeating: repeating, composing: hasMarkedText()),
           backspaceAtStart?() == true { return }
        // One press takes an agent's chip whole.
        if deleteChip(textStorage.flatMap { ComposerAgentChips.chip(endingAt: selectedRange().location, in: $0) }) { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if deleteChip(textStorage.flatMap { ComposerAgentChips.chip(startingAt: selectedRange().location, in: $0) }) { return }
        super.deleteForward(sender)
    }

    private func deleteChip(_ chip: NSRange?) -> Bool {
        guard let chip, selectedRange().length == 0, !hasMarkedText() else { return false }
        insertText("", replacementRange: chip)
        return true
    }

    /// Whether the box's menu or blanks used this key. The window calls it before it routes keys elsewhere.
    func takesKey(_ event: NSEvent) -> Bool {
        keyHandler?(event) ?? false
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.isKeyWindow, canTakeKeyboard(from: window.firstResponder) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, self.canTakeKeyboard(from: window.firstResponder) else { return }
            window.makeFirstResponder(self)
        }
    }

    /// A box that just came in takes the keyboard from anything but text someone types in. The message box of the tab
    /// that was open before counts as free: it is on its way out.
    private func canTakeKeyboard(from responder: NSResponder?) -> Bool {
        guard responder is NSText else { return true }
        guard isOpenTab?() == true, let box = responder as? ComposerTextView, box !== self else { return false }
        return box.isOpenTab?() == false
    }
}

/// What the open effort line or model list follows, apart from the message box's own handlers.
private struct DialEvents: ViewModifier {
    let dial: ModelDial?
    let ui: WorkspaceUI
    let tabID: String
    let talking: Bool
    let keys: @MainActor (NSEvent) -> Bool
    let remake: @MainActor () -> Void

    private var isOpen: Bool { dial?.open == true || dial?.panel != nil }
    private var isHeld: Bool { dial?.open == true || dial?.pending != nil }
    private var isAsking: Bool { dial?.isAsking == true }

    func body(content: Content) -> some View {
        content
            .onChange(of: isOpen) { _, open in ui.dialKeys = open ? keys : nil }
            // What the agent's file said while the line was open, or a change was on its way, counts now.
            .onChange(of: isHeld) { _, held in if !held { remake() } }
            .onChange(of: ui.modelAsks[tabID]) { _, ask in
                if let ask { dial?.ask(ask) }
            }
            .onChange(of: isAsking) { _, asking in
                if !asking { ui.modelAsks[tabID] = nil }
            }
            .onChange(of: talking) { _, talking in
                if talking { dial?.leave() }
            }
    }
}
