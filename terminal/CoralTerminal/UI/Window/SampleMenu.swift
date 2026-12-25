import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Sample menu (Debug builds only): debug controls for U, acting on the key workspace window. Appearance, state cycling
/// (U.2), a new agent filing itself (screen 2), pointing a tab's Chat face at another session file (U.3), the
/// agent mark and ask card galleries, an ask on the open tab (U.4), the agent editing again while you review
/// its changes (U.6), Hebrew samples (U.7), the six states of dragging a tab between groups (U.5), the sample
/// Connections (T6.5) and a reset.
@MainActor
final class SampleMenu: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private static let shared = SampleMenu()
    /// Whether the window shows the big "Many projects" sample; Reset keeps it.
    private static var busy = SampleWorkspace.launchesBusy
    private var autoCycle: Timer?
    private var galleryWindow: NSWindow?
    private var askGalleryWindow: NSWindow?

    /// Adds the menu once, before Window.
    static func install() {
        guard let main = NSApp.mainMenu, main.item(withTitle: "Sample") == nil else { return }
        let menu = NSMenu(title: "Sample")
        let appearance = NSMenu(title: "Appearance")
        for (title, tag) in [("System", 0), ("Light", 1), ("Dark", 2)] {
            appearance.addItem(shared.item(title, #selector(setAppearance(_:)), tag: tag))
        }
        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appearanceItem.submenu = appearance
        menu.addItem(appearanceItem)
        menu.addItem(.separator())
        menu.addItem(shared.item("Cycle states", #selector(cycleStates), key: "s", mods: [.control, .option]))
        menu.addItem(shared.item("Auto-cycle states", #selector(toggleAutoCycle)))
        menu.addItem(shared.item("New agent in another project", #selector(newAgent)))
        menu.addItem(shared.item("Open session file…", #selector(openSessionFile)))
        menu.addItem(.separator())
        menu.addItem(shared.item("Agent marks…", #selector(showGallery)))
        menu.addItem(shared.item("Ask cards…", #selector(showAskGallery)))
        let asks = NSMenu(title: "Ask on this tab")
        for (i, fixture) in AskFixtures.shown(hebrew: HebrewSamples.State.shared.on).enumerated() {
            asks.addItem(shared.item(fixture.title, #selector(putAsk(_:)), tag: i))
        }
        // Titles follow "Hebrew samples" ("Q3 · Choices with a sketch · Hebrew").
        asks.delegate = shared
        let asksItem = NSMenuItem(title: "Ask on this tab", action: nil, keyEquivalent: "")
        asksItem.submenu = asks
        menu.addItem(asksItem)
        menu.addItem(shared.item("Clear ask", #selector(clearAsk)))
        menu.addItem(shared.item("Agent edits again", #selector(agentEditsAgain)))
        menu.addItem(shared.item("Hebrew samples", #selector(toggleHebrew)))
        let demo = NSMenu(title: "Drag demo")
        for (i, title) in dragDemoSteps.enumerated() {
            demo.addItem(shared.item(title, #selector(startDragDemo(_:)), tag: i + 1))
        }
        demo.addItem(.separator())
        demo.addItem(shared.item("Stop demo", #selector(stopDragDemo)))
        let demoItem = NSMenuItem(title: "Drag demo", action: nil, keyEquivalent: "")
        demoItem.submenu = demo
        menu.addItem(demoItem)
        #if DEBUG
        menu.addItem(shared.item("Sample connections", #selector(toggleSampleConnections)))
        menu.addItem(shared.item("Sample images", #selector(toggleSampleImages)))
        menu.addItem(PartsMenu.item())
        #endif
        menu.addItem(.separator())
        menu.addItem(shared.item("Many projects", #selector(toggleBusy)))
        menu.addItem(shared.item("Reset sample", #selector(reset)))

        let item = NSMenuItem(title: "Sample", action: nil, keyEquivalent: "")
        item.submenu = menu
        let window = main.items.firstIndex { $0.submenu === NSApp.windowsMenu } ?? main.items.count
        main.insertItem(item, at: window)

        #if DEBUG
        // `-SampleDragDemo N` opens frozen in drag state N, for screenshots taken without any input.
        if let step = LaunchArgument.integer("SampleDragDemo"), (1...dragDemoSteps.count).contains(step) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    controller.ui.sidebarDrag.startDemo(step, actions: controller.actions, ui: controller.ui)
                }
            }
        }
        // `-SampleSearch p95` opens with the search box showing that query (`find:p95` as ⇧⌘F opens it, with no
        // actions; `-SampleSearchStep tab.file` with that action's second step, P0.2); `-SampleTopMenu needs|servers|usage|updates` with
        // that dropdown open (`more` and `projects`: the tab strip's, with `-SampleLayout tabs-on-top`; `switch`: its chip's);
        // `-SampleConnectionsPage 1` with the Connections page, filtered to one agent tab with
        // `-SampleConnectionsAgent claude-1`. `-SampleConnectionsAsk 1` forgets the yes to Connections for this run
        // only, so the first-time ask (C4) shows (read where `WorkspaceUI` makes its store, before anything can
        // check); `-SampleConnections 1` uses the sample connections. Screenshots only.
        let search = LaunchArgument.string("SampleSearch")
        let topMenu = LaunchArgument.string("SampleTopMenu")
        let connectionsPage = LaunchArgument.integer("SampleConnectionsPage") == 1
        // `-SampleConnectionsTool tool:supabase` (or `login:vercel`, `tool:linear`, `secret:GEMINI_API_KEY`) opens
        // that item's permissions page (C2) over the Connections page. With the sample connections, a secret's
        // `#edit`, `#remove` or `#removed` opens C2e, C2f or C2g (read by `PermissionsPage`). `terminal-settings`
        // opens the terminal settings (T1), and its `#text`, `#add` or `#edit-secret` T2, T3 or a secret's inline
        // field (read by `TerminalSettingsPage`).
        let connectionsTool = LaunchArgument.string("SampleConnectionsTool")
        // `-SampleHebrew 1` (or `Q8`) opens with the Hebrew samples on: Claude 1's Chat face reads the Hebrew
        // conversation and its ask is the Hebrew Q8; `-SampleHebrew Q3` or `P1` asks that card instead.
        // `-SampleAskGallery Q3` opens the Ask cards window on that card (in Hebrew too with `-SampleHebrew`).
        let hebrew = HebrewSamples.State.shared.on ? LaunchArgument.string("SampleHebrew") : nil
        let askGallery = LaunchArgument.string("SampleAskGallery")
        if hebrew != nil || askGallery != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    if let hebrew { shared.showHebrew(ask: HebrewSamples.fixture(hebrew)?.id ?? "Q8") }
                    if let askGallery { shared.openAskGallery(initial: askGallery) }
                }
            }
        }
        #if MISSIONS
        // `-SampleMissionCard 1` opens the mission live card (MS3.1, Figma M1) in a Dark and a Light window.
        // `2` its edit form (M1.2), `3` the card after a change in words (M1.3), `4` that card with version 1 shown and
        // a version waiting for keep or clean.
        // `5` the plan's reading pane (M1.4), `6` an Ask first plan waiting for Start (M1.5), `7` paused at its limit (M5),
        // `8` right after Undo split (M1.6).
        if let n = LaunchArgument.integer("SampleMissionCard"), (1...8).contains(n) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    if n == 5 { MissionCardSample.openPlan() }
                    else if n == 6 { MissionCardSample.open(waiting: true) }
                    else if n == 7 { MissionCardSample.open(paused: true) }
                    else if n == 8 { MissionCardSample.open(undone: true) }
                    else { MissionCardSample.open(edit: n == 2, changed: n >= 3, expanded: n == 4) }
                }
            }
        }
        #endif
        // `-SampleImages 1` opens with three made-up screenshots pasted into the open tab, numbered 1 to 3 (T5.7),
        // as Sample › Sample images does: the hover card, the inspector's Images and Chat's thumbnails show with no
        // agent.
        if LaunchArgument.integer("SampleImages") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID
                    else { return }
                    SampleImages.fill(controller.ui.images, tab: tab)
                    SampleImages.chatFile(for: tab)
                }
            }
        }
        // `-SampleStarted YES` (Agents start agents, Figma AS1 and AS13) opens on the lead of core-api's Login redirect
        // fix, with three PR pills in Audit the three open PRs; `audit` opens on that group's lead, `hover` shows Run
        // e2e on Linux's hover card (AS6), `stop` the stop sheet (AS7), `close` the close sheet. Sample data only.
        if let started = LaunchArgument.string("SampleStarted") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    for (tab, number) in SampleWorkspace.startedPRs { StartedPR.shared.set(number, for: tab) }
                    _ = controller.actions.perform(.tabFocus(started.lowercased() == "audit" ? "au-lead" : "as-lead"))
                    switch started.lowercased() {
                    case "hover": controller.ui.showCardFromKeys("as-c8")
                    case "stop": controller.askToStopTree("as-lead", closing: false)
                    case "close": controller.askToStopTree("as-lead", closing: true)
                    default: break
                    }
                }
            }
        }
        // `-SampleStartFailed 1` opens on a tab whose Claude Code didn't start (S5); `-SampleCloseWorktree 1` on
        // closing a tab in its own worktree (S6). Sample data only: nothing is written, run or removed.
        let startFailed = LaunchArgument.integer("SampleStartFailed") == 1
        let closeWorktree = LaunchArgument.integer("SampleCloseWorktree") == 1
        if startFailed || closeWorktree {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let starter = WorkspaceWindowController.current?.starter else { return }
                    if startFailed { starter.showSampleFailure() } else { starter.showSampleCloseWorktree() }
                }
            }
        }
        // `-SampleChatFile PATH` opens with the selected tab's Chat face reading that transcript (Claude Code or Codex):
        // renders of any conversation, without an agent. `-SampleChatFace terminal` keeps the Terminal face (what reads
        // the transcript there, AL1's pill).
        if let path = LaunchArgument.string("SampleChatFile") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current,
                          let tab = controller.model.tabs.first(where: { $0.id == controller.model.selectedTabID })
                    else { return }
                    controller.ui.chats.open(URL(fileURLWithPath: path), for: tab)
                    controller.ui.setFace(LaunchArgument.string("SampleChatFace") == "terminal" ? .terminal : .chat,
                                          for: tab)
                    #if DEBUG
                    // `-SampleFileAdd 1` presses Add on the newest reply's first lines-to-add (FE1), for renders.
                    if LaunchArgument.integer("SampleFileAdd") == 1 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            MainActor.assumeIsolated {
                                if let add = controller.ui.allowAsks.adds(in: tab.id).last {
                                    controller.addToFile(add, tab: tab.id)
                                }
                            }
                        }
                    }
                    #endif
                }
            }
        }
        // `-SampleComposerText TEXT` opens with the selected tab's Chat face and TEXT in its message box, the caret at the
        // end (T5.13: "@que" shows the @ menu; `-SampleFilesFolder PATH` lists that folder's files;
        // `-SampleComposerTab ID` picks the tab). Renders only.
        if let text = LaunchArgument.string("SampleComposerText") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    if let id = LaunchArgument.string("SampleComposerTab"), controller.model.tabs.contains(where: { $0.id == id }) {
                        controller.actions.perform(.tabFocus(id))
                    }
                    guard let tab = controller.model.tabs.first(where: { $0.id == controller.model.selectedTabID })
                    else { return }
                    controller.ui.setFace(.chat, for: tab)
                    controller.ui.chats.drafts[tab.id] = ""
                    // `-SampleDraftEdit 1`: the chat's first copy card with a word changed, so its chip shows (CC6).
                    if LaunchArgument.integer("SampleDraftEdit") == 1 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            MainActor.assumeIsolated {
                                let session = controller.ui.chats.session(for: tab, in: controller.model.tabs)
                                let drafts = session.items.flatMap { item in
                                    item.blocks.enumerated().compactMap { i, block in
                                        if case .draft(let d) = block { (draft: d, place: "\(item.id)#\(i)") } else { nil }
                                    }
                                }
                                guard let chat = controller.ui.chats.draftsKey(for: tab.id), let first = drafts.first else { return }
                                var mine = first.draft
                                mine.body = mine.body.replacingOccurrences(of: "You were right", with: "Good catch")
                                DraftEdits.shared.set(mine, for: first.draft, session: chat, place: first.place)
                            }
                        }
                    }
                    controller.ui.restoreComposer(tab.id, text: text)
                    controller.ui.focusComposer()
                }
            }
        }
        // T5.24, renders only: `-SampleMentionsOn 1` lets the @ menu list the sample's agents (with `-SampleComposerText
        // "@"`); `-SampleMention chip|waiting|sent|incoming|off` shows a chip in the box, a receipt, or the other chat's bubble.
        if let kind = LaunchArgument.string("SampleMention") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated { WorkspaceWindowController.current?.showSampleMention(kind) }
            }
        }
        // `-SampleFile PATH` opens that file in the pane on the right of the selected tab (`-SampleFileSource 1`: its
        // source); `-SampleAllCode 1` opens All code over its Chat (with `-SampleChatFile`). Screenshots only (P0.4).
        if LaunchArgument.string("SampleFile") != nil || LaunchArgument.integer("SampleAllCode") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current,
                          let tab = controller.model.tabs.first(where: { $0.id == controller.model.selectedTabID })
                    else { return }
                    if let path = LaunchArgument.string("SampleFile") {
                        controller.ui.toggleFile(path, for: tab)
                        if LaunchArgument.integer("SampleFileSource") == 1 {
                            controller.ui.fileShown[tab.id]?.mode = .source
                        }
                        // `-SampleFileDraft TEXT` opens it in the editor with TEXT added at the end, unsaved (FE2).
                        if let added = LaunchArgument.string("SampleFileDraft"), let doc = controller.ui.fileShown[tab.id] {
                            Task {
                                guard await doc.startEditing() == nil else { return }
                                doc.draft = doc.base + added.replacingOccurrences(of: "\\n", with: "\n")
                            }
                        }
                    }
                    if LaunchArgument.integer("SampleAllCode") == 1 { controller.ui.toggleAllCode(for: tab) }
                }
            }
        }
        #if DEBUG
        // FE5: `-SampleEditorFile PATH` opens PATH beside the selected tab as a `coral-edit` request does (Done and
        // Cancel answer nobody). Renders only.
        if let path = LaunchArgument.string("SampleEditorFile") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID,
                          let doc = controller.openForEditor(path, tab: tab) else { return }
                    doc.waiter = "0000000000000000"
                    Task {
                        guard await doc.startEditing() == nil else { return }
                        doc.focusStart()
                    }
                }
            }
        }
        #endif
        #if DEBUG
        // T5.21: `-SamplePreview URL` opens that page in the preview beside the selected tab; `-SamplePreviewFocus 1`
        // gives it the canvas (S2). Renders only.
        if let link = LaunchArgument.string("SamplePreview"), let url = URL(string: link) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    controller.ui.showPreview(url, project: tab.projectID, for: tab)
                    if LaunchArgument.integer("SamplePreviewFocus") == 1 { controller.ui.togglePreviewFocus(for: tab) }
                    // `-SamplePreviewDrawer network|console`: the drawer open on that tab (S3), the first failure opened.
                    if let drawer = LaunchArgument.string("SamplePreviewDrawer"), let preview = controller.ui.previewShown[tab.id] {
                        preview.toggleDrawer()
                        preview.drawerTab = drawer == "console" ? .console : .network
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            MainActor.assumeIsolated {
                                preview.drawerRow = drawer == "console" ? preview.log.lines.first { $0.level == .error }?.id
                                    : preview.log.requests.first(where: \.failed)?.id
                            }
                        }
                    }
                    // `-SamplePreviewMark SELECTOR`: that element picked, its ask open (LP3).
                    if let selector = LaunchArgument.string("SamplePreviewMark") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            MainActor.assumeIsolated { controller.ui.previewShown[tab.id]?.samplePick(selector) }
                        }
                    }
                }
            }
        }
        // EF1 to EF4: `-SampleModel closed|open|top|list|ask` shows the model and effort of the selected tab's box that way;
        // `-SampleModelShot PATH.png` then draws the window into a picture. Renders only.
        if let state = LaunchArgument.string("SampleModel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    controller.ui.setFace(.chat, for: tab)
                    controller.actions.updateTab(tab.id) { $0.model = "Opus 5.6"; $0.effort = state == "top" ? "max" : "medium" }
                    controller.ui.sampleDial = state
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated {
                            guard let path = LaunchArgument.string("SampleModelShot"), path.hasPrefix("/"), path.hasSuffix(".png"),
                                  let view = controller.window.contentView,
                                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        }
                    }
                }
            }
        }
        // `-SampleSuggestion TEXT` draws Claude Code's prompt box with TEXT suggested in it on a Claude tab's terminal, so
        // its Chat offers it the way a live one does; `-SampleSuggestionDraft 1` puts the cursor after TEXT, as in a
        // draft, and nothing is offered; `-SampleSuggestionShot PATH.png` then draws the window. Renders only.
        if let words = LaunchArgument.string("SampleSuggestion") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current,
                          let tab = controller.model.tabs.first(where: { $0.kind == .claudeCode && controller.model.ask(for: $0.id) == nil })
                    else { return }
                    controller.actions.perform(.tabFocus(tab.id))
                    controller.ui.setFace(.chat, for: tab)
                    let rule = String(repeating: "\u{2500}", count: 40)
                    let column = LaunchArgument.integer("SampleSuggestionDraft") == 1 ? 3 + words.count : 3
                    let surface = controller.store.surface(for: tab.id)
                    // Once the tab's own shell has drawn its prompt, which would go over the box.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated {
                            surface?.showSampleOutput(
                                "\u{1B}[2J\u{1B}[HShould I fix it?\r\n\r\n\(rule)\r\n\u{276F} \u{1B}[38;5;240m\(words)\u{1B}[39m\r\n\(rule)\r\n  ? for shortcuts\u{1B}[4;\(column)H")
                        }
                    }
                    controller.ui.suggestionOnScreen = { [weak controller] id in
                        guard let surface = controller?.store.existing(id), let cursor = surface.cursorCell,
                              let screen = surface.activeText() else { return nil }
                        return ChatLive.suggestion(.claudeCode, screen: screen, cursor: cursor)
                    }
                    controller.ui.focusComposer()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        MainActor.assumeIsolated {
                            guard let path = LaunchArgument.string("SampleSuggestionShot"), path.hasPrefix("/"), path.hasSuffix(".png"),
                                  let view = controller.window.contentView,
                                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        }
                    }
                }
            }
        }
        // MC2 to MC5: `-SampleMCP list|ask|browser|done` shows the /mcp card in the selected tab. Renders only.
        if let state = LaunchArgument.string("SampleMCP") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    controller.ui.setFace(.chat, for: tab)
                    let card = MCPCard(tab: tab.id, agent: tab.shortName, seams: MCPSeams(
                        list: { nil }, signIn: { _ in false }, signOut: { _ in false }, state: { _ in nil }, reconnect: { _, _ in nil },
                        openInTerminal: {}, announce: { _ in }))
                    let posthog = "plugin:posthog:posthog"
                    let list = [("github", MCPServerInfo.State.connected), (posthog, .connected), ("linear", .needsSignIn),
                                ("playwright", .failed), ("supabase", .connected), ("claude.ai Google Drive", .connected),
                                ("figma", .connected), ("sentry", .connected), ("stripe", .connected)]
                        .map { MCPServerInfo(name: $0.0, state: $0.1, signsOut: $0.0 != "playwright") }
                    switch state {
                    case "ask": card.sample(list, doing: [posthog: .asking(.switchAccount)])
                    case "browser": card.sample(list, doing: [posthog: .inBrowser])
                    case "done": card.sample(list, folded: posthog)
                    default: card.sample(list)
                    }
                    MCPCards.shared.open(card)
                    controller.ui.chats.showCard(tab.id)
                }
            }
        }
        // SQ2 to SQ7: `-SampleSQL editor|rows|danger|error|login` opens the SQL editor in that state beside the selected
        // tab. Renders only: nothing is asked of Supabase.
        if let state = LaunchArgument.string("SampleSQL") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    let sql = "update public.manufacturers\nset company_website = 'https://example.com',\n    contract_status = 'confirmed'\nwhere slug = 'acme'\nreturning slug, company_website, contract_status;"
                    controller.ui.showSQL(state == "danger" ? "delete from public.manufacturers;" : sql, folder: nil, for: tab)
                    guard let model = controller.ui.sqlShown[tab.id] else { return }
                    let target = SQLTarget.project(ref: String(repeating: "a", count: 20), name: "vesta-app", production: true)
                    switch state {
                    case "rows":
                        model.sample(target, result: .rows(SQLRows(columns: ["slug", "company_website", "contract_status"],
                            rows: [["acme", "https://example.com", "confirmed"]], total: 1), target, seconds: 0.3, statements: 1))
                    case "danger":
                        model.sample(target, ask: SQLScan.danger(model.text).map { .danger($0, sql: model.text, lineOffset: 0, target: target) })
                    case "error":
                        model.sample(target, result: .problem("ERROR:  42P01: relation \"public.manufacturers\" does not exist\nLINE 1: update public.manufacturers", line: 1))
                    case "login": model.sample(nil, setup: .notSignedIn)
                    default: model.sample(target)
                    }
                }
            }
        }
        // EV1 to EV9: `-SampleEnv FOLDER` opens that folder's environment variables beside the selected tab;
        // `-SampleEnvAdd KEY` then Add variable for that Needed key (any other word: an empty one); `-SampleEnvWarn 1`
        // presses Save so the .gitignore card shows; `-SampleEnvShot PATH.png` draws the window into a picture.
        // Renders only.
        if let folder = LaunchArgument.string("SampleEnv"), folder.hasPrefix("/") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    controller.ui.showEnv(root: folder, project: (folder as NSString).lastPathComponent, for: tab)
                    guard let env = controller.ui.envShown[tab.id] else { return }
                    Task { @MainActor in
                        await env.refresh()
                        if let key = LaunchArgument.string("SampleEnvAdd") {
                            env.startAdd(need: env.needed.first { $0.key == key })
                            if LaunchArgument.integer("SampleEnvWarn") == 1 {
                                env.add?.rows[0].value = "sample-value"
                                _ = await env.save()
                            }
                        }
                        try? await Task.sleep(for: .seconds(1.5))
                        if let path = LaunchArgument.string("SampleEnvShot"), path.hasPrefix("/"), path.hasSuffix(".png"),
                           let view = controller.window.contentView,
                           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        }
                    }
                }
            }
        }
        // T5.21 phase 4 (Figma LP9): `-SampleScreenshot PICTURE.png` draws the Screenshot card for that picture, with a
        // Rectangle, an Arrow, a Blur and a note, into `-SampleScreenshotShot PATH.png`, in a window never on screen.
        // Renders only: nothing reads the screen and nothing is sent.
        if let picture = LaunchArgument.string("SampleScreenshot"), picture.hasPrefix("/"),
           let out = LaunchArgument.string("SampleScreenshotShot"), out.hasPrefix("/"), out.hasSuffix(".png") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated { ScreenshotFlow.renderSample(picture: picture, to: out) }
            }
        }
        // T5.21 phase 5 (Figma LP5, LP6): `-SamplePreviewDraw PATH.png`, see `PreviewDrawSample`.
        if let out = LaunchArgument.string("SamplePreviewDraw"), out.hasPrefix("/"), out.hasSuffix(".png") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated { PreviewDrawSample.render(to: out) }
            }
        }
        // T2.14 (Figma SC1 to SC9): `-SampleCommands pane|save|taken|run|offer` shows saved commands for the open
        // project: the pane, Save filled in, Save with a taken alias, the Run box, or the offer bar.
        // `-SampleCommandsShot PATH.png` then draws the window into a picture. Renders only: nothing runs or saves.
        if let mode = LaunchArgument.string("SampleCommands") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    let named = LaunchArgument.string("SampleCommandsProject")
                    let project = controller.model.projects.first { $0.name == named } ?? controller.model.selectedProject
                    if let project, controller.model.selectedProjectID != project.id {
                        _ = controller.actions.perform(.projectSwitch(project.id))
                    }
                    switch mode {
                    case "run": _ = controller.actions.perform(.commandRun)
                    case "offer":
                        if controller.model.selectedTab?.projectID != project?.id, let id = project?.id {
                            _ = controller.actions.perform(.tabNewIn(project: id, terminal: true))
                        }
                        guard let tab = controller.model.selectedTab else { return }
                        controller.ui.commandOffer = .init(tab: tab.id, text: "./run_bot.sh restart",
                                                           project: project?.folder ?? "/")
                    case "save":
                        controller.openCommands(project: project?.id, draft: .init(
                            name: "Run bot, awake", alias: "botw",
                            command: "source venv/bin/activate && caffeinate -dims python main.py"))
                    case "taken":
                        controller.openCommands(project: project?.id, draft: .init(
                            name: "List bot logs", alias: "ls", command: "ls -lt logs | head"))
                    case "do":
                        // Runs the saved command named by `-SampleCommandsRun NAME` the way Run does, then shows the
                        // pane, so Running and the new tab can be seen. Only for a seeded, harmless command.
                        let name = LaunchArgument.string("SampleCommandsRun")
                        SavedCommandsStore.shared.loadIfNeeded()
                        if let command = SavedCommandsStore.shared.all.first(where: { $0.name == name }) {
                            controller.runSaved(command, here: false)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { controller.openCommands(project: project?.id) }
                    default: controller.openCommands(project: project?.id)
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(mode == "do" ? 5 : 1.5))
                        if let path = LaunchArgument.string("SampleCommandsShot"), path.hasPrefix("/"), path.hasSuffix(".png"),
                           let view = controller.window.contentView,
                           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        }
                    }
                }
            }
        }
        #endif
        // `-SamplePart ID` opens with that Part (`Parts/parts/ID`) in the pane on the right of the selected tab (P2.6).
        if let part = LaunchArgument.string("SamplePart"), PartFiles.isID(part) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return }
                    if controller.ui.partShown[tab.id] != part { controller.ui.togglePart(part, for: tab) }
                }
            }
        }
        #if DEBUG
        // A view in every place (P4.1), for renders: `-SamplePlaces 1` writes the five samples and puts each in its slot
        // (Sample › Parts › New Samples: One in Every Place); `-SampleYours ID` then brings one forward as ⌘K's
        // "Show a view of yours" does (a chip opens, a whole tab takes the canvas).
        if LaunchArgument.integer("SamplePlaces") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.placeSamples() }
            }
        }
        // `-SampleBlocks 1` writes the view in three blocks and its layout (Sample › Parts › New Sample: One View in
        // Three Blocks), for renders (P4.2 L3).
        if LaunchArgument.integer("SampleBlocks") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.placeBlocksSample() }
            }
        }
        // `-SampleFramed 1` writes the view that the `framed` layout draws as every side's header (L8), for renders:
        // with `-SampleLayout framed` the window starts on the layout and nothing is swapped after launch.
        if LaunchArgument.integer("SampleFramed") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.writeFramedView() }
            }
        }
        // `-SampleFloating 1` writes the mod the `floating` layout floats over the canvas (L10), for renders: with
        // `-SampleLayout floating` the window starts on the layout.
        if LaunchArgument.integer("SampleFloating") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.writeFloatingView() }
            }
        }
        // `-SampleTabBarBack 1` (P4.6 c): once the strip is drawn from the person's edited copy, "Back to Coral's tab bar"
        // runs as the strip's right-click runs it (the same named action), for renders of the way back.
        if LaunchArgument.integer("SampleTabBarBack") == 1 {
            func tryBack(_ left: Int) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    MainActor.assumeIsolated {
                        guard let controller = WorkspaceWindowController.current else { return }
                        if TabStripPiece.editedInUse(controller.ui, model: controller.actions.workspace) {
                            controller.actions.perform(.tabBarBack)
                        } else if left > 0 {
                            tryBack(left - 1)
                        }
                    }
                }
            }
            tryBack(40)
        }
        // `-SampleStripTab N` (P4.6): a window 1080 wide, every group open and tabs on top's Nth tab open (the last one
        // past the end), so the first ones scroll out of sight into "N more", for renders of its amber dot.
        if let open = LaunchArgument.integer("SampleStripTab"), open >= 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    let model = controller.actions.workspace
                    controller.window.setContentSize(NSSize(width: 1080, height: controller.window.contentLayoutRect.height))
                    for group in model.groups(in: model.selectedProjectID) { controller.actions.setCollapsed(group.id, false) }
                    let tabs = TabStrip.items(project: model.selectedProjectID, model: model).compactMap(\.tabID)
                    guard !tabs.isEmpty else { return }
                    controller.actions.perform(.tabFocus(tabs[min(open, tabs.count) - 1]))
                }
            }
        }
        // `-SampleMenu 1` writes the mod the `menu` layout draws its terminal menu and notices with (L11), for renders:
        // with `-SampleLayout menu` the window starts on the layout. `-SampleMenuOpen 1` then opens the menu on the
        // open tab's terminal, and `-SampleNotice plain` or `own` shows a notice, nothing pressed.
        // `-SampleAgentPick N` (L12): the Nth agent of the list (from 1) in a layout's agent block, as a list mod's
        // `agent.focus` picks one, for renders with `-SampleLayout agents`. With it, `-SampleAgentFace chat` and
        // `-SampleOpenTab N` (below).
        if let place = LaunchArgument.integer("SampleAgentPick"), place >= 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    let agents = controller.actions.workspace.scopeTabs().filter(\.isAgent)
                    guard place <= agents.count else { return }
                    controller.actions.perform(.agentFocus(agents[place - 1].id))
                    // `-SampleAgentFace chat`: the picked agent on its Chat face, where its ask card shows.
                    if LaunchArgument.string("SampleAgentFace") == "chat" { controller.ui.setFace(.chat, for: agents[place - 1]) }
                    // `-SampleOpenTab N`: the list's Nth tab on the canvas, so the picked agent isn't the open one.
                    if let open = LaunchArgument.integer("SampleOpenTab"), open >= 1 {
                        let tabs = controller.actions.workspace.scopeTabs()
                        if open <= tabs.count { controller.actions.perform(.tabFocus(tabs[open - 1].id)) }
                    }
                }
            }
        }
        if LaunchArgument.integer("SampleMenu") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.writeMenuView() }
            }
        }
        if LaunchArgument.integer("SampleMenuOpen") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let surface = openSurface("SampleMenuOpen") else { return }
                    controller.openSampleMenu(on: surface)
                }
            }
        }
        if let kind = LaunchArgument.string("SampleNotice") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                MainActor.assumeIsolated {
                    let toast = kind == "own" ? Toast(text: "Allowed once", seconds: 120)
                        : Toast(text: "Moved to Search speed", action: "Undo", key: "⌘Z", seconds: 120, plain: true)
                    WorkspaceWindowController.current?.actions.showToast(toast)
                }
            }
        }
        // P2.5: `-SampleModConsent first` (or `more`) puts up the consent card for a sample mod, for renders (Figma B2,
        // S3); nothing is stored, whatever it is answered. `-SampleModConsentAnswer allow` (or `deny`) puts that sample
        // card away after `-SampleModConsentAnswerAt` seconds (8), through the model: it never answers a real card,
        // and no key or click is ever posted.
        if let kind = LaunchArgument.string("SampleModConsent") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    let folder = WorkspaceWindowController.current?.model.selectedProject?.folder ?? NSHomeDirectory()
                    if let ask = ModConsentSample.ask(kind, project: folder) { ModConsent.shared.showSample(ask) }
                }
            }
        }
        // P8.8: `-SampleHerdr sheet` (or `layout`, `recipe`, `room`) puts up Bring in from herdr's sheet or a card, or
        // opens a sample closed-in tab, for renders (Figma D17): a sample share on disk, nothing fetched, no agent.
        if let kind = LaunchArgument.string("SampleHerdr") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    HerdrSample.show(kind, controller: controller)
                }
            }
        }
        // P8.2: `-SampleShare ready` (or `blocked`, `checking`, `shared`) puts up the share sheet for a sample PR board,
        // for renders (Figma D16.1): no copy, no gh, and its Share pushes nothing (`ShareSample`).
        if let kind = LaunchArgument.string("SampleShare") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui, let ask = ShareSample.ask(kind) else { return }
                    ask.cancel = { [weak ui] in ui?.shareAsk = nil }
                    ui.shareAsk = ask
                }
            }
        }
        if let answer = LaunchArgument.string("SampleModConsentAnswer") {
            let seconds = min(max(LaunchArgument.double("SampleModConsentAnswerAt") ?? 8, 1), 60)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                MainActor.assumeIsolated { ModConsent.shared.answerSample(allow: answer == "allow") }
            }
        }
        // `-SamplePieces 1` writes the view that the layouts with a bar in pieces hold (L5), for renders: with
        // `-SampleLayout pieces-bar` (or `pieces-rail`, `pieces-strip`) the window starts on the layout.
        if LaunchArgument.integer("SamplePieces") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.writeCrewView() }
            }
        }
        // `-SampleThemes 1` writes the themes that the layouts with a look name (L7), for renders: with
        // `-SampleLayout themed` the window starts on the layout. At once, so its first frame is in the theme.
        if LaunchArgument.integer("SampleThemes") == 1 { PartsMenu.shared.writeSampleThemes() }
        // `-SampleThemed 1` writes those themes and the layouts with a look into the list (Sample › Parts › New
        // Samples: Layouts with a Look), without choosing one: `-SampleLayoutDo "layout.use themed"` does.
        if LaunchArgument.integer("SampleThemed") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.placeThemedSamples() }
            }
        }
        // `-SampleTerminalText 1` draws a few lines of a program's output in the open tab's terminal, in the 16 colors
        // (L7), for renders: nothing is typed and nothing reaches the shell.
        /// The open tab's terminal, for the two switches below; says which was missing when there is none.
        @MainActor func openSurface(_ switchName: String) -> SurfaceView? {
            guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID else {
                NSLog("Coral Terminal: %@ found no open tab", switchName)
                return nil
            }
            guard let surface = controller.store.surface(for: tab) else {
                NSLog("Coral Terminal: %@ found no terminal for the open tab", switchName)
                return nil
            }
            return surface
        }
        // T1.9: `-SampleShellType TEXT` types TEXT, with no Return, into the open tab's shell once it has drawn its
        // prompt, through the surface itself (never a posted key), so its suggestion shows for a render.
        if let text = LaunchArgument.string("SampleShellType") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated { openSurface("-SampleShellType")?.typeSample(text) }
            }
        }
        if LaunchArgument.integer("SampleTerminalText") == 1 {
            // Late enough for a cold start's shell to have drawn its first screen: that draw clears what is there.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated { openSurface("-SampleTerminalText")?.showSampleOutput(SurfaceView.sampleOutput) }
            }
        }
        // `-SampleTerminalDump PATH` writes the open tab's terminal as text, scrollback and screen, to PATH.<seconds>.txt
        // at each of `-SampleTerminalDumpAt "5,12"`, for checks of what a change of size leaves of the lines above a
        // prompt: a capture shows the screen alone. Nothing is typed. One at the second of a `-SampleLayoutDo` is
        // taken before it.
        if let path = LaunchArgument.string("SampleTerminalDump") {
            let times = (LaunchArgument.string("SampleTerminalDumpAt") ?? "8").split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.filter { (0...60).contains($0) }
            for seconds in times.prefix(8) {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                    MainActor.assumeIsolated {
                        guard let surface = openSurface("-SampleTerminalDump") else { return }
                        let name = "\(path).\(String(format: "%g", seconds)).txt"
                        do {
                            try surface.sampleDump().write(toFile: name, atomically: true, encoding: .utf8)
                        } catch {
                            NSLog("Coral Terminal: -SampleTerminalDump couldn't write %@", name)
                        }
                    }
                }
            }
        }
        // `-SampleLineDrag "0,68;1,-52"` drags the layout's first line 68 points and its second 52 back, each as a
        // person's drag does and with no pointer (L4), for renders: the sizes are kept beside the layouts, so the
        // next launch on the same folder opens with them.
        if let drags = LaunchArgument.string("SampleLineDrag") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui else { return }
                    for drag in drags.split(separator: ";").prefix(8) {
                        let words = drag.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                        guard words.count == 2, let index = Int(words[0]), let points = Double(words[1]), points.isFinite else { continue }
                        ui.sampleDragLine(index, by: CGFloat(points))
                    }
                }
            }
        }
        // `-SampleLayouts 1` writes three layouts into the list (Sample › Parts › New Samples: Layouts in the List), and
        // `-SampleLayoutList N` opens the list over the window with its Nth row lit (L9, Figma Z2), for renders.
        if LaunchArgument.integer("SampleLayouts") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { PartsMenu.shared.placeLayoutSamples() }
            }
        }
        if let row = LaunchArgument.integer("SampleLayoutList") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui else { return }
                    ui.openLayoutList()
                    ui.selectLayoutRow(row)
                }
            }
        }
        // `-SampleLayoutDo "layout.select board shift"` runs one of the layout's commands by name once the window is up,
        // as a view's button or a key would (P4.2 L3), for renders; several with `;` between them. `layout.use <name>`
        // too, which asks with Coral's card for a layout from someone else (Figma Z3). `-SampleLayoutDoAt 9` runs it that
        // many seconds in, after `-SampleTerminalText` has drawn: a switch over a terminal with lines in it.
        if let line = LaunchArgument.string("SampleLayoutDo") {
            let after = LaunchArgument.double("SampleLayoutDoAt").map { min(max($0, 0), 60) } ?? 3.2
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    for command in line.split(separator: ";") {
                        let words = command.split(separator: " ").map(String.init)
                        guard let name = words.first, name.hasPrefix("layout."),
                              let action = try? CoralAction(name: name, arguments: Array(words.dropFirst())) else { continue }
                        _ = controller.run(action)
                    }
                }
            }
        }
        if let id = LaunchArgument.string("SampleYours"), PartFiles.isID(id) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    controller.ui.showYours(id, tab: controller.model.selectedTab)
                }
            }
        }
        // `-SampleDrag ID` with `-SampleDragAt X,Y` (window points) shows that view carried with the pointer there (D16):
        // the lit places, the one under the point filled. Nothing is dropped.
        if let id = LaunchArgument.string("SampleDrag"), PartFiles.isID(id) {
            let at = (LaunchArgument.string("SampleDragAt") ?? "700,420").split(separator: ",").compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui, at.count == 2 else { return }
                    ui.dragYours(id, at: CGPoint(x: at[0], y: at[1]))
                }
            }
        }
        // Make it yours (P3.3), for renders: `-SamplePick 1` turns pick mode on once the pane shows; `-SampleAsk part`
        // opens the request box beside the pane's view and `-SampleAsk new` centered, with `-SampleAskWords TEXT` in
        // it; `-SampleSkillOffer 1` shows the skill offer. Nothing is sent or written unless a person presses a button.
        let sampleAsk = LaunchArgument.string("SampleAsk")
        if LaunchArgument.integer("SamplePick") == 1 || sampleAsk != nil || LaunchArgument.integer("SampleSkillOffer") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui else { return }
                    if LaunchArgument.integer("SampleSkillOffer") == 1 { SkillOfferFlow.shared.showSample() }
                    let words = LaunchArgument.string("SampleAskWords") ?? ""
                    if sampleAsk == "new" {
                        ui.openAsk(.new, anchor: nil, words: words)
                    } else if sampleAsk == "part", let target = ui.pickTargets.first {
                        ui.pick(target)
                        ui.partAsk?.words = words
                    }
                    if LaunchArgument.integer("SamplePick") == 1 { ui.togglePick() }
                }
            }
        }
        #endif
        // `-SampleHostStop warn|handing|handed|stopped` opens with the Login Items card in that state (T0.13), with no
        // host behind it: its buttons answer nothing.
        if let state = LaunchArgument.string("SampleHostStop") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated { HostStop.shared.showSample(state) }
            }
        }
        // `-SampleLayoutFlip SECONDS` swaps side and top that long after launch, as Settings › Appearance › Tabs
        // does, without saving the setting: renders of the switch's motion (T2.8).
        if let delay = LaunchArgument.string("SampleLayoutFlip").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui else { return }
                    ui.setLayout(ui.layout.tabbar.isEmpty ? .tabsOnTop : .coral)
                }
            }
        }
        // `-SampleAppearance dark|light` is applied with Settings' theme, before the first window (`SettingsEffects`).
        #if DEBUG
        // K10: `-SampleModStart message|first` shows Coral's composer filled by a made-up mod (Figma K10b.1, K10b.2);
        // `-SampleModStartShot PATH.png` draws the window into a picture then.
        if let start = LaunchArgument.string("SampleModStart") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated { ModAgentStarts.showSample(firstUse: start == "first") }
            }
        }
        // AC1, AC2: `-SampleAskedCommand "git pull"` opens the open terminal's card for that command on its fourth
        // row, as a resting pointer would. Screenshots only: the card's Run asks the real agent, so try it on a sample.
        if let text = LaunchArgument.string("SampleAskedCommand") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID,
                          let surface = controller.store.surface(for: tab), let grid = surface.grid else { return }
                    let spot = LinkHover.Spot(link: .command(AskedCommand(text)),
                                              rect: SurfaceView.rect(row: 3, columns: 2..<(4 + text.count), cell: grid.cell))
                    surface.setHovered(spot)
                    surface.links.revealCard(for: spot)
                }
            }
        }
        #endif
        // T2.11: `-SampleClone LINK` opens Add project with LINK in its field (Figma K4), cloning into
        // `-SampleCloneInto PATH` (absolute) instead of Home's start folder; `-SampleCloneRun 1` presses Clone two seconds
        // later (K5), with no key posted. Screenshots and live checks only.
        if let link = LaunchArgument.string("SampleClone") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    controller.showAddProject()
                    guard let ask = controller.ui.cloneAsk else { return }
                    ask.text = link
                    if let into = LaunchArgument.string("SampleCloneInto"), into.hasPrefix("/") { ask.parent = into }
                    guard LaunchArgument.integer("SampleCloneRun") == 1 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated { ask.clone(ask) }
                    }
                }
            }
        }
        // `-SampleSnooze 1` opens core-api with snoozed, put-away and woke tabs and their folds open (AS9,
        // `CoralActions.sampleSnooze`); with `-SampleUsage out` the open Claude tab shows the limit card, and with
        // `-SampleAll byState` All's Snoozed section. Screenshots only.
        #if DEBUG
        if LaunchArgument.integer("SampleSnooze") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated { WorkspaceWindowController.current?.actions.sampleSnooze() }
            }
        }
        #endif
        // `-SampleAll byProject|byState|list` opens with All in that sort (Figma "All · 1" to "All · 3"); `home` opens
        // All with a new Terminal in the home folder, as ⌘T does there; `overview` opens All's Overview (AO1).
        // Screenshots only.
        if let all = LaunchArgument.string("SampleAll") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    controller.actions.perform(.projectAll)
                    if let sort = AllSort(rawValue: all) { controller.actions.perform(.sidebarAll(sort)) }
                    if all == "home" { controller.actions.perform(.terminalNew) }
                    if all == "overview" { controller.ui.showHome() }
                }
            }
        }
        // `-SampleBackground 1` opens data-pipeline on Backfill March events, whose turn ended with work still running
        // (Figma BG-A); `2` also shows its card with the list, as → does. Screenshots only.
        if let background = LaunchArgument.integer("SampleBackground"), background >= 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let controller = WorkspaceWindowController.current else { return }
                    controller.actions.perform(.projectSwitch("data-pipeline"))
                    controller.actions.perform(.tabFocus("claude-4"))
                    controller.ui.takeListKeys(.tabs)
                    // Once the switched project's rows are in place: the card floats next to its row.
                    guard background == 2 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        MainActor.assumeIsolated { controller.ui.showCardFromKeys("claude-4") }
                    }
                }
            }
        }
        // `-SampleSplit new` opens with the open tab split, as ⌘D does (T1.2, Figma C1): a new Terminal beside it.
        // `asks` splits a tab that needs you, so its side waits with the amber edge (C3); `left` then opens the left
        // side; `zoom` shows one side (⇧⌘↩); `swap` swaps the sides a moment later. Screenshots only.
        if let split = LaunchArgument.string("SampleSplit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let actions = WorkspaceWindowController.current?.actions else { return }
                    let model = actions.workspace
                    var tab = model.selectedTabID ?? model.sidebarOrder(model.selectedProjectID).first?.id
                    if split == "asks" {
                        tab = model.sidebarOrder(model.selectedProjectID).first { $0.status == .needsYou }?.id ?? tab
                    }
                    actions.perform(.splitNew(tab))
                    if split == "left" { actions.perform(.splitFocusLeft) }
                    if split == "zoom" { actions.perform(.splitZoom(nil)) }
                    if split == "swap", let open = model.selectedTabID {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            MainActor.assumeIsolated { _ = actions.perform(.splitSwap(open)) }
                        }
                    }
                }
            }
        }
        // `-SampleConfigFolder PATH` keeps `keys.json` and `layout.json` in `PATH/Config` (read by `ConfigFolder.app`),
        // never the person's own folder.
        // `-SampleListKeys 1` opens with the sidebar's tab list holding the keys, as after a click on a row: its
        // ring on the open tab, the open tab's card without one (5k). Screenshots only.
        if LaunchArgument.integer("SampleListKeys") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated { WorkspaceWindowController.current?.ui.takeListKeys(.tabs) }
            }
        }
        if search != nil || topMenu != nil || connectionsPage || connectionsTool != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    guard let ui = WorkspaceWindowController.current?.ui else { return }
                    if let search {
                        let find = search.hasPrefix("find:")
                        ui.openSearch(commands: !find)
                        if let step = LaunchArgument.string("SampleSearchStep").flatMap(CoralAction.Name.init(rawValue:))
                            .flatMap(CommandList.entry(for:)), step.pick != nil {
                            ui.setSearchStep(step)
                        }
                        ui.searchQuery = find ? String(search.dropFirst(5)) : search
                    } else if topMenu == "needs" {
                        ui.toggleTopMenu(.needs)
                    } else if topMenu == "servers" {
                        ui.toggleTopMenu(.servers)
                    } else if topMenu == "usage" {
                        ui.toggleTopMenu(.usage)
                    } else if topMenu == "updates" {
                        ui.toggleTopMenu(.updates)
                    } else if topMenu == "more" {
                        ui.toggleTopMenu(.moreTabs)
                    } else if topMenu == "projects" {
                        ui.toggleTopMenu(.switcher)
                    } else if topMenu == "switch" {
                        // The tab strip's chip or square (L5), with `-SampleLayout pieces-strip`.
                        ui.toggleTopMenu(.switchList)
                    } else if let connectionsTool {
                        ui.showConnectionDetail(String(connectionsTool.prefix { $0 != "#" }))
                    } else if connectionsPage {
                        ui.showConnections(agent: LaunchArgument.string("SampleConnectionsAgent"))
                    }
                }
            }
        }
        #endif
    }

    /// The six states of the Figma "Drag tabs between groups" frames.
    private static let dragDemoSteps = [
        "1 · Pick up", "2 · Move inside the group", "3 · Over a closed group", "4 · Pick the spot", "5 · Dropped",
        "6 · Start a new group",
    ]

    private func item(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = [],
                      tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        item.tag = tag
        return item
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setAppearance(_:)):
            let name = NSApp.appearance?.bestMatch(from: [.aqua, .darkAqua])
            let tag = name == nil ? 0 : name == .darkAqua ? 2 : 1
            item.state = item.tag == tag ? .on : .off
            return true
        #if DEBUG
        case #selector(toggleSampleConnections):
            item.state = WorkspaceWindowController.current?.ui.connections.source is SampleConnections ? .on : .off
            return WorkspaceWindowController.current != nil
        case #selector(toggleSampleImages):
            let tab = WorkspaceWindowController.current?.model.selectedTabID
            item.state = tab.map(SampleImages.State.shared.tabs.contains) == true ? .on : .off
            return tab != nil
        #endif
        case #selector(toggleBusy):
            item.state = Self.busy ? .on : .off
            return WorkspaceWindowController.current != nil
        case #selector(toggleAutoCycle):
            item.state = autoCycle == nil ? .off : .on
            return !WorkspaceWindowController.all.isEmpty
        case #selector(showGallery):
            return true
        case #selector(showAskGallery):
            return true
        case #selector(toggleHebrew):
            item.state = HebrewSamples.State.shared.on ? .on : .off
            return true
        case #selector(putAsk(_:)):
            let controller = WorkspaceWindowController.current
            return controller?.model.selectedTab?.isAgent == true && controller?.ui.homeShown == false
        case #selector(clearAsk):
            guard let controller = WorkspaceWindowController.current else { return false }
            return controller.model.ask(for: controller.model.selectedTabID) != nil
        case #selector(agentEditsAgain):
            guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else {
                return false
            }
            return controller.ui.changes(for: tab) != nil && SampleChanges.nextEdit(for: tab.id) != nil
        case #selector(stopDragDemo):
            return WorkspaceWindowController.current?.ui.sidebarDrag.frozen == true
        case #selector(openSessionFile):
            return WorkspaceWindowController.current?.model.selectedTab?.isAgent == true
        default:
            return WorkspaceWindowController.current != nil
        }
    }

    /// The same choice as Settings › Appearance › Theme (0 Match Mac, 1 Light, 2 Dark).
    @objc private func setAppearance(_ sender: NSMenuItem) {
        TerminalSettings.shared.theme = switch sender.tag {
        case 1: .light
        case 2: .dark
        default: .matchMac
        }
        // After the choice is stored: applies it now even when it equals the stored one.
        SettingsEffects.dropThemeOverride()
    }

    @objc private func cycleStates() {
        WorkspaceWindowController.current?.actions.cycleAllStates()
    }

    @objc private func toggleAutoCycle() {
        if let autoCycle {
            autoCycle.invalidate()
            self.autoCycle = nil
            return
        }
        autoCycle = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                for controller in WorkspaceWindowController.all { controller.actions.cycleAllStates() }
            }
        }
    }

    @objc private func newAgent() {
        WorkspaceWindowController.current?.actions.simulateNewAgent()
    }

    /// Points the selected agent tab's Chat face at a session file the user picks (read only, in memory only).
    @objc private func openSessionFile() {
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab, tab.isAgent
        else { return }
        let panel = NSOpenPanel()
        panel.title = "Open session file"
        panel.message = "Pick a Claude Code or Codex session (.jsonl). It's only read."
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects")
        TrustSheets.run(panel, on: controller.window) { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                controller.ui.chats.open(url, for: tab)
                controller.ui.setFace(.chat, for: tab)
            }
        }
    }

    @objc private func reset() {
        WorkspaceWindowController.current?.actions.reload(from: SampleWorkspace(busy: Self.busy))
    }

    #if DEBUG
    /// Swaps the window's connections between the sample (C1's cast) and this Mac. Every report goes.
    @objc private func toggleSampleConnections() {
        guard let store = WorkspaceWindowController.current?.ui.connections else { return }
        store.setSource(store.source is SampleConnections ? ConnectionsReader() : SampleConnections())
    }

    /// Puts the three sample screenshots on the open tab as images 1 to 3 (T5.7), or takes them off it again.
    @objc private func toggleSampleImages() {
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID else { return }
        if SampleImages.State.shared.tabs.contains(tab) {
            SampleImages.clear(controller.ui.images, tab: tab)
        } else {
            SampleImages.fill(controller.ui.images, tab: tab)
        }
        // The tab's sample conversation gains or loses its message with images; an open Chat reads it again.
        SampleImages.chatFile(for: tab)
    }
    #endif

    /// Swaps the window between the four-project sample and the 14-project one.
    @objc private func toggleBusy() {
        guard let actions = WorkspaceWindowController.current?.actions else { return }
        Self.busy.toggle()
        actions.reload(from: SampleWorkspace(busy: Self.busy))
    }

    /// Puts the picked fixture on the open agent tab, as that tab's agent: it needs you and the card rises in.
    @objc private func putAsk(_ sender: NSMenuItem) {
        let fixtures = AskFixtures.shown(hebrew: HebrewSamples.State.shared.on)
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab, tab.isAgent,
              fixtures.indices.contains(sender.tag) else { return }
        controller.actions.putAsk(fixtures[sender.tag].request, on: tab.id)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let fixtures = AskFixtures.shown(hebrew: HebrewSamples.State.shared.on)
        for item in menu.items where fixtures.indices.contains(item.tag) {
            item.title = fixtures[item.tag].title
        }
    }

    // MARK: Hebrew samples (U.7)

    /// The tab the Hebrew conversation and asks go on.
    private static let hebrewTab = "claude-1"

    /// On: Q3, P1 and Q8 turn Hebrew everywhere, and Claude 1 shows the Hebrew conversation with the Hebrew Q8.
    /// Off: Claude 1 reads its own session again and the sample asks come back.
    @objc private func toggleHebrew() {
        if HebrewSamples.State.shared.on {
            HebrewSamples.State.shared.on = false
            guard let controller = WorkspaceWindowController.current else { return }
            controller.ui.chats.closeOverride(for: Self.hebrewTab)
            controller.actions.reload(from: SampleWorkspace(busy: Self.busy))
        } else {
            HebrewSamples.State.shared.on = true
            showHebrew(ask: "Q8")
        }
    }

    /// Opens Claude 1 on its Chat face with the Hebrew conversation and the Hebrew card `ask` ("Q3", "P1", "Q8").
    private func showHebrew(ask: String) {
        guard let controller = WorkspaceWindowController.current,
              let tab = controller.model.tabs.first(where: { $0.id == Self.hebrewTab }) else { return }
        controller.actions.perform(.tabFocus(tab.id))
        if let fixture = HebrewSamples.fixture(ask) { controller.actions.putAsk(fixture.request, on: tab.id) }
        if let url = try? HebrewSamples.conversationFile() { controller.ui.chats.open(url, for: tab) }
        controller.ui.setFace(.chat, for: tab)
    }

    @objc private func clearAsk() {
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTabID else { return }
        controller.actions.clearAsk(for: tab)
    }

    /// The open tab's agent writes its next sample hunk into This turn: the diff grows and the hunk glows.
    @objc private func agentEditsAgain() {
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab,
              let state = controller.ui.changes(for: tab), let edit = SampleChanges.nextEdit(for: tab.id) else { return }
        state.agentEdited(edit.path, adding: edit.hunk, in: .thisTurn)
    }

    /// Freezes the sidebar in one drag state on core-api; Esc or Stop demo ends it.
    @objc private func startDragDemo(_ sender: NSMenuItem) {
        guard let controller = WorkspaceWindowController.current else { return }
        controller.ui.sidebarDrag.startDemo(sender.tag, actions: controller.actions, ui: controller.ui)
    }

    @objc private func stopDragDemo() {
        guard let controller = WorkspaceWindowController.current else { return }
        controller.ui.sidebarDrag.stopDemo(actions: controller.actions)
    }

    @objc private func showAskGallery() { openAskGallery(initial: nil) }

    /// The Ask cards window, opened on the fixture `initial` ("Q3") when it isn't open yet.
    private func openAskGallery(initial: String?) {
        if let askGalleryWindow {
            askGalleryWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Ask cards"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AskGallery(initial: initial))
        window.center()
        askGalleryWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func showGallery() {
        if let galleryWindow {
            galleryWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Agent marks"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AgentMarkGallery())
        window.center()
        galleryWindow = window
        window.makeKeyAndOrderFront(nil)
    }
}
