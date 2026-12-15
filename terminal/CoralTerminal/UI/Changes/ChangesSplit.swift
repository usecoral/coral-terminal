import AppKit
import CoralKit
import SwiftUI

extension ChangesPresentation {
    /// What the tab's canvas shows for a stored presentation: the pane beside the chat when both fit, else
    /// Changes full width (without changing what is stored, so widening the window brings the pane back).
    /// nil: the face alone (no changes shown, or they are in their own window).
    static func inTab(_ stored: ChangesPresentation?, canvas: CGFloat) -> ChangesPresentation? {
        switch stored {
        case .pane?: ChangesSplitMath.fits(canvas: canvas) ? .pane : .full
        case .full?: .full
        case .window?, nil: nil
        }
    }
}

/// The tab's canvas below the header (Figma "A ↔ B", 751:2659): the face and its bar on the left, the
/// changes pane on the right, a draggable divider between them. Dragging the chat past its smallest width
/// and letting go makes Changes full width (B), with a "Chat" strip at the left edge to come back.
///
/// The face is always the same child here, whatever shows: only its width changes, so the terminal's surface
/// and the composer's typing live on when the pane opens and closes.
struct ChangesSplit<Content: View>: View {
    let tab: TabItem
    let ui: WorkspaceUI
    /// What a Part on the right reads (`PartData.snapshot`); null while none shows.
    var partData: JSONValue = .null
    /// The tab's header, drawn over the chat's column only while a preview shows (S1): the preview then has the
    /// canvas's full height and its own header on the same line.
    var header: AnyView? = nil
    /// This project's running servers, for the preview's address menu.
    var servers: [ServerItem] = []
    @ViewBuilder let content: Content

    @State private var drag: ChangesSplitMath.Drag?
    @State private var dragStart: CGFloat?
    @State private var hoveringDivider = false
    @State private var cursorPushed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// B's strip at the left edge.
    static var strip: CGFloat { 22 }
    /// The divider's invisible hit area.
    static var hitWidth: CGFloat { 8 }

    var body: some View {
        GeometryReader { proxy in
            let canvas = proxy.size.width
            let height = proxy.size.height
            let state = ui.changes(for: tab)
            let changesMode = state == nil ? nil : ChangesPresentation.inTab(ui.changesShown[tab.id], canvas: canvas)
            // A file on the right (T5.4) takes the changes pane's place when no changes show.
            let doc = changesMode == nil ? ui.fileShown[tab.id] : nil
            // A Part on the right (P2.6) takes the same place when neither shows.
            let part = changesMode == nil && doc == nil ? ui.partShown[tab.id] : nil
            // A project's environment variables (EV1) the same.
            let env = changesMode == nil && doc == nil && part == nil ? ui.envShown[tab.id] : nil
            // SQL from a reply (SQ2) the same.
            let sql = changesMode == nil && doc == nil && part == nil && env == nil ? ui.sqlShown[tab.id] : nil
            // Saved commands (SC2) the same.
            let commands = changesMode == nil && doc == nil && part == nil && env == nil && sql == nil
                ? ui.commandsShown[tab.id] : nil
            // The running app (T5.21) the same; Focus (S2) gives it the canvas.
            let preview = changesMode == nil && doc == nil && part == nil && env == nil && sql == nil && commands == nil
                ? ui.previewShown[tab.id] : nil
            let focused = preview != nil && ui.previewFocused.contains(tab.id)
            let mode = changesMode ?? (doc != nil || part != nil || env != nil || sql != nil || commands != nil || preview != nil
                ? (ChangesSplitMath.fits(canvas: canvas) && !focused ? .pane : .full) : nil)
            // S1: the header over the chat's column, the preview full height beside it.
            let top: CGFloat = preview != nil && header != nil ? MainPane.headerRowHeight + MainPane.headerPadding * 2 : 0
            let chat = drag?.chat ?? ChangesSplitMath.chatWidth(canvas: canvas, paneWidth: ui.paneWidth)
            let collapsing = drag?.collapsing ?? false
            ZStack(alignment: .topLeading) {
                content
                    .frame(width: mode == nil ? canvas : chat, height: max(0, height - top))
                    .offset(y: top)
                    .opacity(mode == .full ? 0 : collapsing ? 0.4 : 1)
                    .animation(Motion.hover, value: collapsing)
                    .offset(x: mode == .full && !reduceMotion ? -chat * 0.2 : 0)
                    .allowsHitTesting(mode != .full)
                    .accessibilityHidden(mode == .full)
                if top > 0, mode == .pane, let header {
                    header
                        .frame(width: chat, height: top, alignment: .leading)
                        .clipped()
                        .transition(.opacity)
                }
                if let mode {
                    let x = mode == .full ? Self.strip : chat + ChangesSplitMath.divider
                    Group {
                        if let state, changesMode != nil {
                            ChangesPane(state: state, tab: tab, onClose: { ui.closeChanges(for: tab) },
                                        onPopOut: { ui.popOutChanges(for: tab) })
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                    ui.changesPaneFrame = $0
                                }
                        } else if let doc {
                            FilePane(doc: doc, onClose: { ui.closeFile(for: tab) },
                                     toast: { ui.showToast(Toast(text: $0)) },
                                     tell: tab.kind == .claudeCode || tab.kind == .codex
                                        ? { ui.tellAgent?($0, tab.id) } : nil,
                                     showEnv: FileEdits.isEnvFile(doc.path) && ui.openEnv != nil
                                        ? { ui.openEnv?(tab) } : nil)
                                .id(doc.path)
                        } else if let env {
                            EnvPane(model: env, onClose: { ui.closeEnv(for: tab) },
                                    toast: { ui.showToast(Toast(text: $0)) },
                                    tell: tab.kind == .claudeCode || tab.kind == .codex
                                        ? { ui.tellAgent?($0, tab.id) } : nil,
                                    edit: { path, line in ui.editEnvLine(path, line: line, for: tab) })
                                .id(env.root)
                        } else if let sql {
                            let typed = tab.kind == .claudeCode || tab.kind == .codex
                            SQLPane(model: sql, actions: SQLPaneActions(
                                close: { ui.closeSQL(for: tab) },
                                toast: { ui.showToast(Toast(text: $0)) },
                                tell: typed ? { ui.tellAgent?($0, tab.id) } : nil,
                                draft: typed ? { ui.draftAgent?($0, tab.id) } : nil,
                                terminal: { ui.typeInTerminal?($0, tab.id) }))
                                .id(ObjectIdentifier(sql))
                        } else if let commands {
                            CommandsPane(model: commands, actions: ui.commandsActions?(tab) ?? .inert)
                                .id(ObjectIdentifier(commands))
                        } else if let preview {
                            PreviewPane(model: preview, servers: servers,
                                        // A turn that ended with a shell or subagent still running is at rest here.
                                        status: tab.isAgent ? (tab.status == .working && tab.background != nil ? .done : tab.status) : nil,
                                        focused: focused, toggleFocus: { ui.togglePreviewFocus(for: tab) },
                                        onClose: { ui.closePreview(for: tab) },
                                        agentName: tab.isAgent ? PreviewPolicy.agentWord(tab.agentName) : nil,
                                        // Nil from the window means it went: never coalesce it into a problem.
                                        send: { marks, url in
                                            guard let send = ui.sendPreviewMarks else { return "Couldn't send" }
                                            return send(tab, marks, url)
                                        },
                                        sendClip: tab.isAgent ? { clip, text, done in
                                            guard let send = ui.sendPreviewClip else { return "Couldn't send" }
                                            return send(tab, clip, text, done)
                                        } : nil,
                                        drawerActions: PreviewDrawerActions(
                                            copy: { ui.previewLogOut?(tab, $0, false) },
                                            send: tab.isAgent ? { ui.previewLogOut?(tab, $0, true) } : nil,
                                            agentName: tab.isAgent ? PreviewPolicy.agentWord(tab.agentName) : nil))
                                .id(ObjectIdentifier(preview))
                        } else if let part {
                            PartPane(id: part, data: partData, tab: tab, ui: ui, onClose: { ui.closePart(for: tab) })
                                .id(part)
                        }
                    }
                    .frame(width: max(0, canvas - x), height: height)
                    .offset(x: x)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    if mode == .pane {
                        divider(chat: chat, canvas: canvas, height: height, collapsing: collapsing)
                            .transition(.opacity)
                    } else {
                        chatStrip(canvas: canvas, height: height)
                            .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                    }
                }
            }
            .frame(width: canvas, height: height, alignment: .topLeading)
            .clipped()
        }
        .onDisappear { setCursor(false) }
    }

    // MARK: Divider

    /// A 1 pt line in an 8 pt hit area. Hover shows the grip and the resize cursor; dragging turns the grip
    /// coral and moves the line live, `ChangesSplitMath.drag` deciding where. Double-click: the default width.
    private func divider(chat: CGFloat, canvas: CGFloat, height: CGFloat, collapsing: Bool) -> some View {
        let dragging = drag != nil
        return ZStack {
            Rectangle().fill(Theme.canvasHairline).frame(width: ChangesSplitMath.divider)
            if hoveringDivider || dragging {
                Capsule()
                    .fill(dragging ? Theme.coral : Theme.hairline(0.28))
                    .frame(width: 5, height: 44)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: Self.hitWidth, height: height)
        .contentShape(.rect)
        .onHover { over in
            withAnimation(Motion.hover) { hoveringDivider = over }
            setCursor(over || drag != nil)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? ChangesSplitMath.chatWidth(canvas: canvas, paneWidth: ui.paneWidth)
                    dragStart = start
                    let next = ChangesSplitMath.drag(startChat: start, dx: value.translation.width, canvas: canvas)
                    if next.collapsing, drag?.collapsing != true {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    }
                    if drag == nil {
                        withAnimation(Motion.hover) { drag = next }
                    } else {
                        drag = next
                    }
                    setCursor(true)
                }
                .onEnded { _ in endDrag(canvas: canvas) }
        )
        .onTapGesture(count: 2) { ui.forgetPaneWidth() }
        .overlay(alignment: .leading) {
            if collapsing {
                Text("Let go for full width")
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.onToast)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.toast, in: .rect(cornerRadius: 8))
                    .shadow(color: Theme.toastShadow, radius: 10, y: 4)
                    .fixedSize()
                    .offset(x: Self.hitWidth + 6)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(x: reduceMotion ? 0 : -6)))
            }
        }
        .offset(x: chat + ChangesSplitMath.divider / 2 - Self.hitWidth / 2)
        .tip("Drag to resize · double-click for the default width")
    }

    /// Let go: past the breakpoint Changes takes the canvas (the remembered width stays what it was);
    /// otherwise the pane keeps the width it was left at.
    private func endDrag(canvas: CGFloat) {
        guard let end = drag else { return }
        dragStart = nil
        withAnimation(ChangesState.motion) {
            drag = nil
            if end.collapsing, ui.fileShown[tab.id] == nil, ui.partShown[tab.id] == nil, ui.envShown[tab.id] == nil,
               ui.sqlShown[tab.id] == nil, ui.commandsShown[tab.id] == nil, ui.previewShown[tab.id] == nil {
                ui.setChanges(.full, for: tab)
            } else {
                ui.setPaneWidth(ChangesSplitMath.paneWidth(canvas: canvas, chat: end.chat))
            }
        }
        setCursor(hoveringDivider)
    }

    private func setCursor(_ on: Bool) {
        guard on != cursorPushed else { return }
        if on { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        cursorPushed = on
    }

    // MARK: Chat strip (B)

    /// "Chat" up the left edge. A click, or a drag right past 40 pt, brings the chat back beside the pane;
    /// on a canvas too narrow for both, it closes Changes.
    private func chatStrip(canvas: CGFloat, height: CGFloat) -> some View {
        ChatStrip {
            if ui.fileShown[tab.id] != nil {
                // A file on the right is full width only on a canvas too narrow for both: back to the chat closes it.
                ui.closeFile(for: tab)
            } else if ui.partShown[tab.id] != nil {
                // The same for a Part (changes on the canvas would have closed it).
                ui.closePart(for: tab)
            } else if ui.envShown[tab.id] != nil {
                ui.closeEnv(for: tab)
            } else if ui.sqlShown[tab.id] != nil {
                ui.closeSQL(for: tab)
            } else if ui.commandsShown[tab.id] != nil {
                ui.closeCommands(for: tab)
            } else if ui.previewShown[tab.id] != nil {
                // Focus (S2) goes back beside the chat; on a canvas too narrow for both, the preview closes.
                if ui.previewFocused.contains(tab.id), ChangesSplitMath.fits(canvas: canvas) {
                    ui.togglePreviewFocus(for: tab)
                } else {
                    ui.closePreview(for: tab)
                }
            } else if ChangesSplitMath.fits(canvas: canvas) {
                ui.setChanges(.pane, for: tab)
            } else {
                ui.closeChanges(for: tab)
            }
        }
        .frame(width: Self.strip, height: height)
    }
}

private struct ChatStrip: View {
    let back: () -> Void

    @State private var hovering = false

    var body: some View {
        Text("Chat")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
            .fixedSize()
            .rotationEffect(.degrees(90))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(hovering ? Theme.overlay(0.05) : Theme.paneSide)
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.canvasHairline).frame(width: 1) }
            .contentShape(.rect)
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .onTapGesture(perform: back)
            .gesture(DragGesture(minimumDistance: 4).onEnded { value in
                if value.translation.width > 40 { back() }
            })
            .tip("Back to the chat", keys: "esc")
            .accessibilityElement()
            .accessibilityLabel("Back to the chat")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { back() }
    }
}
